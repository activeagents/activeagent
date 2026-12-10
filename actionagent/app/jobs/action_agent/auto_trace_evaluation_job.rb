# frozen_string_literal: true

module ActionAgent
  # Grades one stored trace for one trace grading policy, as the trigger
  # asked when the trace was stored (TraceGrading::Trigger).
  #
  # Time passes between the enqueue and the run, so everything the trigger
  # checked is checked again, and the job stops, writing nothing, when the
  # policy is gone or no longer active, the trace is gone or no longer its
  # agent's, or the trace is not eligible. A policy that can no longer grade
  # at all (its evaluation was archived, its judge lost its credentials), or
  # whose judge may no longer be asked on the terms it was enabled on
  # (TraceEvaluationPolicy#judge_refusal), is paused with the reason, so it
  # stops costing a job per trace.
  #
  # Otherwise the job takes one result of the period from the policy's
  # budget (unless the trace already has its automatic result), creates or
  # finds the result, and grades it (TraceGrader). Last, it enqueues a few
  # of the policy's results that stalled, so a result whose job was lost
  # still completes.
  #
  # A result that went with its trace or its evaluation is not graded. Any
  # other error is logged, and the result this job claimed, if any, is
  # handed to a TraceEvaluationJob. ApplicationJob retries nothing by
  # itself.
  class AutoTraceEvaluationJob < ApplicationJob
    queue_as :agents

    # How long the job waits before it looks again for a trace that may not
    # have been committed yet, and before a claimed result whose grading
    # raised is tried again.
    RETRY_WAIT = 30.seconds

    # @param trace_id [Integer] the trace's record id
    # @param policy_id [Integer]
    # @param second_try [Boolean] whether this is the look again for a trace
    #   that was not found the first time
    def perform(trace_id, policy_id, second_try = false)
      @claimed_id = nil
      return unless TraceGrading.available?

      policy = TraceEvaluationPolicy.find_by(id: policy_id)
      return if policy.nil? || policy.state != "active"

      evaluation = Evaluation.find(policy.evaluation_id)
      return unless can_grade?(policy, evaluation)

      policy.refresh_match!

      trace = TraceGrading.trace_for(evaluation, trace_id)
      if trace.nil?
        # The caller that stored the trace may not have committed it yet.
        look_again(trace_id, policy_id) if !second_try && !ActionAgent.trace_model.unscoped.exists?(id: trace_id)
        return
      end
      return if TraceGrading::Eligibility.reason(trace, agent: evaluation.agent) || !policy.covers?(trace)

      # A trace has one automatic result per evaluation; one that has it
      # already takes nothing more from the budget.
      graded = TraceEvaluationResult.exists?(telemetry_trace_id: trace.id, evaluation_id: evaluation.id, identity_key: "auto")
      return if !graded && TraceGrading::Budget.reserve_result(policy) != :reserved

      result, = TraceEvaluationResult.claim!(trace: trace, evaluation: evaluation, source: "auto", policy: policy)
      return if result.nil?

      @claimed_id = result.id
      TraceGrader.call(result)
      sweep(policy, except: result.id)
    rescue ActiveRecord::InvalidForeignKey, ActiveRecord::RecordNotFound
      nil
    rescue StandardError => e
      Rails.logger.error("[ActionAgent] automatic trace evaluation of trace #{trace_id} for policy #{policy_id} failed: #{e.class}: #{e.message}")
      hand_over(@claimed_id) if @claimed_id
    end

    private

    # Whether the policy's evaluation can still grade traces, and its judge
    # may still be asked when it needs one. Pauses the policy with the
    # reason when not.
    def can_grade?(policy, evaluation)
      if TraceGrading::Compatibility.refusal(evaluation)
        policy.pause_for!("evaluation_incompatible")
        return false
      end
      if (reason = policy.judge_refusal)
        policy.pause_for!(reason)
        return false
      end

      true
    end

    def look_again(trace_id, policy_id)
      self.class.set(wait: RETRY_WAIT).perform_later(trace_id, policy_id, true)
    end

    # Enqueues grading for up to TraceGrading::SWEEP_LIMIT of the policy's
    # results that never completed, hold no live lease and have not changed
    # for a lease's length: their job was lost or stopped.
    def sweep(policy, except:)
      now = Time.current
      TraceEvaluationResult.where(policy_id: policy.id, status: %w[pending running]).where.not(id: except)
        .where("lease_expires_at IS NULL OR lease_expires_at < ?", now)
        .where(updated_at: ...(now - TraceGrading::LEASE))
        .order(:updated_at).limit(TraceGrading::SWEEP_LIMIT).pluck(:id)
        .each { |id| TraceEvaluationJob.perform_later(id) }
    end

    # Hands the result this job claimed to a TraceEvaluationJob, unless it
    # completed after all (the error came later, from the sweep).
    def hand_over(result_id)
      return unless TraceEvaluationResult.where(id: result_id).where.not(status: "complete").exists?

      TraceEvaluationJob.set(wait: RETRY_WAIT).perform_later(result_id)
    end
  end
end
