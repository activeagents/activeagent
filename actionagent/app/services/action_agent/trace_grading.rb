# frozen_string_literal: true

require "digest"
require "json"

module ActionAgent
  # Grading a saved telemetry trace with an evaluation: the limits every part
  # of it shares, and the two identities a grade is stored under.
  #
  # A grade reads what the trace stored and runs nothing again. It names the
  # version of the evaluation that scored it (#digest, of #snapshot) and the
  # spans it scored (#fingerprint), so a result can be told from one made
  # after the evaluation's criteria changed, or after the trace grew.
  module TraceGrading
    # Part of an evaluation's version: raised when the way a criterion is
    # scored from a trace changes, so results scored the earlier way are not
    # read as the same version's.
    SCORER_VERSION = 1

    # The most judge calls one result makes in its lifetime, retries included.
    MAX_JUDGE_CALLS_PER_RESULT = 12
    # How many times a result is claimed for grading before it is completed
    # with what it has; a retry starts the count again.
    MAX_ATTEMPTS = 3
    # How long a claim holds a result before another delivery may take it.
    LEASE = 5.minutes
    # Seconds one judge call may take.
    JUDGE_TIMEOUT = 60

    # A trace that arrived over OpenTelemetry's protocol grows over several
    # requests; it counts as whole once its row has not changed for this long.
    OTLP_SETTLE = 2.minutes
    # A trace whose own timestamp is this much older than its arrival is
    # history being imported, not traffic to grade as it arrives.
    BACKDATED_AFTER = 24.hours
    # The adapter attribute family (llm.completion, llm.prompt, tool.result
    # and the like) cuts a value at this many characters and leaves no marker.
    ADAPTER_CONTENT_LIMIT = 4_000

    # The reasons an unscorable criterion is decided again on a retry: what
    # stopped the judge from being asked may have been put right since.
    RETRYABLE_REASONS = %w[judge_unavailable quota_denied].freeze
    # How many of a policy's stalled results one automatic grade picks up.
    SWEEP_LIMIT = 5
    # The kind a judge call is reported under to ActionAgent.usage_recorder,
    # and asked about of ActionAgent.quota_checker.
    USAGE_KIND = :trace_evaluation
    # The denial #quota_denial answers with when the host's checker raised.
    QUOTA_CHECK_FAILED = "The quota check failed"

    # The criterion types one trace can answer. The telemetry types aggregate
    # over a window of traces and do not apply to a single one.
    SINGLE_TRACE_TYPES = (Evaluation::RULE_CRITERION_TYPES + Evaluation::TRACE_CRITERION_TYPES + %w[llm_judge]).freeze

    # Why a grade an operator asked for, or a retry, was not started. #code
    # names the reason: one of Compatibility.refusal's codes, different_agent,
    # one of Eligibility.manual_refusal's, or a retry's (see #retry!).
    class Refused < StandardError
      attr_reader :code

      def initialize(code)
        @code = code.to_s
        super(@code)
      end
    end

    class << self
      # Whether the tables a grade is stored in exist. The answer comes from
      # the schema cache, which keeps a negative one: a process that was
      # running before the migration answers false until it restarts.
      #
      # @return [Boolean]
      def available?
        [ TraceEvaluationPolicy, TraceEvaluationResult, TraceEvaluationCriterionResult ].all?(&:table_exists?)
      end

      # What a grade of +evaluation+ is scored by: its criteria, its judge
      # and the pass bar. The judge model is the one pinned on the
      # evaluation, nil when none is, so the snapshot does not move when an
      # unpinned judge resolves to another provider or model.
      #
      # @return [Hash] JSON-safe, with string keys
      def snapshot(evaluation)
        {
          "criteria" => evaluation.criteria.as_json,
          "judge_kind" => evaluation.judge_kind,
          "judge_model" => evaluation.judge_model.presence,
          "pass_threshold" => EvaluationRunnerService::PASS_THRESHOLD,
          "scorer" => SCORER_VERSION
        }
      end

      # The version of +evaluation+: the lowercase SHA-256 hex digest of its
      # snapshot as JSON with the keys sorted at every level, so two
      # snapshots that differ only in key order are one version.
      #
      # @return [String] 64 hex characters
      def digest(evaluation)
        Digest::SHA256.hexdigest(JSON.generate(canonical(snapshot(evaluation))))
      end

      # Identifies the spans of +trace+ as they are now: a trace that gained
      # a later segment, or later-arriving spans, has another fingerprint.
      #
      # Every object's keys are sorted first, as for #digest: a jsonb column
      # returns an object's keys in its own order, not the one the record
      # that wrote them holds in memory, and the two must not read as
      # different spans. The order of the spans themselves is kept.
      #
      # @return [String] 64 hex characters
      def fingerprint(trace)
        Digest::SHA256.hexdigest(JSON.generate(canonical(trace.spans)))
      end

      # The trace with record id +trace_record_id+ if it is one of the
      # traces of +evaluation+'s agent (Agent#telemetry_traces), read inside
      # the tenant of the agent's owner; nil otherwise.
      #
      # @return [TelemetryTrace, nil]
      def trace_for(evaluation, trace_record_id)
        agent = evaluation&.agent
        return nil if agent.nil?

        traces = ActionAgent.trace_model.for_account(ActionAgent.tenant_for(agent.owner))
        agent.telemetry_traces(traces).find_by(id: trace_record_id)
      end

      # Whether the installed activeagent lets a generation run untraced. A
      # trace's judge must not be traced itself, or each judge call would
      # store a trace of its own; without the opt-out the judge is not asked.
      #
      # activeagent does not autoload its providers: the base provider is
      # loaded with ActiveAgent::Base or a provider file, which a process
      # that has graded nothing yet may not have touched. It is loaded here.
      def untraced_judge_supported?
        require "active_agent/providers/_base_provider"
        ActiveAgent::Providers::BaseProvider.method_defined?(:instrumentation_enabled)
      end

      # What the host's quota checker says about +owner+ asking the judge
      # about a trace (ActionAgent.quota_checker, kind USAGE_KIND): nil when
      # allowed, else the denial. A checker that raises denies: the error is
      # logged and the answer is QUOTA_CHECK_FAILED.
      #
      # @return [String, Hash, nil]
      def quota_denial(owner)
        ActionAgent.quota_denial(owner, USAGE_KIND)
      rescue StandardError => e
        Rails.logger.error("[ActionAgent] trace grading quota check failed: #{e.class}: #{e.message}")
        QUOTA_CHECK_FAILED
      end

      # Asks for +trace+ to be graded with +evaluation+ as it is now: the
      # manual result for that trace, evaluation and version. A new result
      # is enqueued for grading. An existing one is returned as it is, and
      # enqueued again only when it is stalled (#requeue_stalled), so a
      # client that waits by asking again neither piles up jobs nor starts
      # the next try of a grade that raised before its wait is over.
      #
      # Refused, in this order, when the evaluation cannot grade traces
      # (Compatibility.refusal), the trace may not be graded by hand
      # (Eligibility.manual_refusal), or the trace is not one of the
      # evaluation's agent's traces (different_agent).
      #
      # @param requested_by [Object, nil] the user asking
      # @return [Array(TraceEvaluationResult, Boolean)] the result and
      #   whether this call created it
      # @raise [Refused]
      # @raise [ActiveRecord::RecordNotFound] the trace or the evaluation
      #   went away while the result was being created
      def request(evaluation:, trace:, requested_by: nil)
        code = Compatibility.refusal(evaluation) || Eligibility.manual_refusal(trace)
        code ||= "different_agent" if trace_for(evaluation, trace.id).nil?
        raise Refused, code if code

        result, created = TraceEvaluationResult.claim!(trace: trace, evaluation: evaluation, source: "manual", requested_by: requested_by)
        raise ActiveRecord::RecordNotFound, "The trace or the evaluation no longer exists" if result.nil?

        created ? TraceEvaluationJob.perform_later(result.id) : requeue_stalled(result)
        [ result, created ]
      end

      # Enqueues +result+ for grading again when it is stalled
      # (TraceEvaluationResult.stalled): it never completed, no live lease
      # holds it and it has not changed for LEASE, so its job was lost. The
      # same conditional statement touches the result, so callers asking at
      # once enqueue it once, and the next time is a lease's length later.
      # A result that is not stalled as loaded is left without a statement,
      # so a client asking about a finished or running grade writes nothing.
      # A queue that cannot take the job makes perform_later answer false
      # (ActiveJob rescues the queue's EnqueueError); the result then stays
      # touched and is stalled again a lease's length later.
      #
      # @return [Boolean] whether it was enqueued
      def requeue_stalled(result)
        now = Time.current
        return false if result.complete? || result.lease_live?(now) || result.updated_at > now - LEASE
        return false if TraceEvaluationResult.stalled(now).where(id: result.id).update_all(updated_at: now).zero?

        TraceEvaluationJob.perform_later(result.id) != false
      end

      # Grades +result+ again where that can change it, and enqueues it.
      # Refused with the first code that applies:
      #
      #   evaluation_changed  the evaluation's version moved on; grading the
      #                       trace again gives a result for the new version
      #   not_retryable       nothing a new grade could change
      #                       (TraceEvaluationResult#retryable?), or a grading
      #                       job holds the result
      #   policy_not_active   an automatic result whose policy is gone or not
      #                       active
      #   judge_call_cap_zero an automatic result with judge criteria to
      #                       decide again, whose policy's judge call cap is
      #                       0, so its judge may not be asked at all
      #   budget_exhausted    an automatic result with judge criteria to
      #                       decide again, whose policy's budget is spent
      #
      # Otherwise one conditional statement puts the result back to pending
      # with its attempts at zero, provided it is complete or no live lease
      # holds it. Its judge_calls are kept, so retries never take a result
      # past MAX_JUDGE_CALLS_PER_RESULT. A manual result whose trace changed
      # also loses its criterion rows and what it read, so the whole trace
      # is graded again; otherwise the grader decides again only the rows
      # that may now come out differently.
      #
      # @param trace [TelemetryTrace] the result's trace
      # @return [TraceEvaluationResult] reloaded
      # @raise [Refused]
      def retry!(result, trace:)
        evaluation = Evaluation.find(result.evaluation_id)
        raise Refused, "evaluation_changed" if digest(evaluation) != result.evaluation_digest
        raise Refused, "not_retryable" unless result.retryable?(trace: trace)

        if result.source == "auto"
          policy = result.policy_id && TraceEvaluationPolicy.find_by(id: result.policy_id)
          raise Refused, "policy_not_active" if policy.nil? || policy.state != "active"
          if judge_criteria_to_decide?(result)
            raise Refused, "judge_call_cap_zero" if policy.judge_call_cap.zero?
            raise Refused, "budget_exhausted" if Budget.exhausted(policy)
          end
        end

        reset!(result, regrade: result.source == "manual" && result.trace_changed?(trace))
        TraceEvaluationJob.perform_later(result.id)
        result.reload
      end

      private

      # The reset #retry! makes, in one transaction. Raises Refused
      # (not_retryable) when the conditional statement changed no row: a
      # grading job claimed the result in the meantime.
      def reset!(result, regrade:)
        now = Time.current
        TraceEvaluationResult.transaction do
          changed = TraceEvaluationResult.where(id: result.id)
            .where("status = 'complete' OR lease_expires_at IS NULL OR lease_expires_at < ?", now)
            .update_all(status: "pending", attempts: 0, outcome: nil, score: nil, completed_at: nil,
                        lease_token: nil, lease_expires_at: nil, updated_at: now)
          raise Refused, "not_retryable" if changed.zero?

          if regrade
            TraceEvaluationCriterionResult.where(trace_evaluation_result_id: result.id).delete_all
            TraceEvaluationResult.where(id: result.id).update_all(inputs: nil, trace_fingerprint: nil)
          end
        end
      end

      # Whether grading +result+ again would ask the judge: a complete
      # result holds a judge criterion that may be decided again (only a
      # judge criterion fails or goes unasked that way), and one that never
      # completed has judge criteria in its snapshot.
      def judge_criteria_to_decide?(result)
        if result.complete?
          rows = TraceEvaluationCriterionResult.where(trace_evaluation_result_id: result.id)
          return rows.where(state: "judge_error").or(rows.where(state: "unscorable", reason: RETRYABLE_REASONS)).exists?
        end

        snapshot = result.evaluation_snapshot
        Array(snapshot.is_a?(Hash) ? snapshot["criteria"] : nil).any? { |criterion| criterion.is_a?(Hash) && criterion["type"] == "llm_judge" }
      end

      # +value+ with every Hash's keys as sorted strings. Array order is
      # kept: the order of an evaluation's criteria is part of its version.
      def canonical(value)
        case value
        when Hash then value.map { |key, entry| [ key.to_s, canonical(entry) ] }.sort_by(&:first).to_h
        when Array then value.map { |entry| canonical(entry) }
        else value
        end
      end
    end
  end
end
