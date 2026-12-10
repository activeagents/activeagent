# frozen_string_literal: true

module ActionAgent
  module Api
    # An evaluation's trace grading policy (TraceEvaluationPolicy): whether
    # its agent's incoming traces are graded automatically, which of them,
    # and how much a period may spend, with what stands in the way of
    # grading now.
    #
    # The evaluation is looked up among those of the caller's agents
    # (TraceEvaluationScope). Reading needs nothing more; a change needs the
    # :manage_evaluation_policies permission, asked about the policy (an
    # unsaved one for the evaluation when it has none yet). An install that
    # has not created the trace evaluation tables answers
    # `{ available: false }` to a read and 503 to a write.
    class TraceEvaluationPoliciesController < BaseController
      include TraceEvaluationScope

      # The policy params PUT reads.
      PERMITTED = (TraceEvaluationPolicy::SETTINGS + %w[state acknowledge_provider_processing acknowledge_open_ingest]).freeze
      # The most unfinished results one resume or disable enqueues.
      UNFINISHED_LIMIT = 500

      before_action :require_owner!
      before_action :require_trace_grading!

      rescue_from TraceEvaluationPolicy::Refused do |error|
        message = error.code == "incompatible" ? TraceEvaluationSerializer.refusal(error.detail) : TraceEvaluationSerializer.refusal(error.code)
        render json: { error: message, code: error.code, detail: error.detail }, status: :unprocessable_entity
      end

      rescue_from ActiveRecord::RecordInvalid do |error|
        messages = error.record.errors.full_messages
        render json: { error: messages.to_sentence, code: "invalid", errors: messages }, status: :unprocessable_entity
      end

      # GET /api/evaluations/:evaluation_id/trace_policy
      #
      # The policy (null until the first PUT), the evaluation's readiness
      # for automatic grading, its version, its project and whether the
      # caller may change the policy.
      def show
        evaluation = find_visible_evaluation!(params[:evaluation_id])
        render json: body(evaluation, TraceEvaluationPolicy.find_by(evaluation_id: evaluation.id))
      end

      # PUT /api/evaluations/:evaluation_id/trace_policy
      #
      # Params, all optional, under `policy`:
      #   state                            disabled, active or paused
      #   grade_fraction                   the fraction of traces graded, 0 to 1
      #   judge_call_cap                   judge calls per period
      #   cost_cap_usd                     recorded judge cost per period; blank for none
      #   result_cap                       results per period
      #   cap_period                       day or month
      #   agent_action                     the one action graded; blank for every action
      #   acknowledge_provider_processing  sampled answers may be sent to the judge's provider
      #   acknowledge_open_ingest          the ingest endpoint is open
      #
      # The first PUT creates the policy, disabled unless it also asks for
      # active. Settings change in any state and apply at once. A refused
      # change leaves everything as it was. Resuming from paused, or
      # disabling, enqueues the policy's unfinished results, oldest first,
      # so they finish: resumed, or without asking the judge.
      def update
        evaluation = find_visible_evaluation!(params[:evaluation_id])
        requested = policy_params
        target = requested["state"].to_s
        attempts = 0
        begin
          policy = TraceEvaluationPolicy.find_by(evaluation_id: evaluation.id) ||
            TraceEvaluationPolicy.new(evaluation: evaluation, agent: evaluation.agent)
          return unless authorize_action!(:manage_evaluation_policies, policy)

          creating = policy.new_record?
          previous = nil
          TraceEvaluationPolicy.transaction do
            policy.lock! unless creating
            previous = policy.state
            policy.update_settings!(requested.slice(*TraceEvaluationPolicy::SETTINGS), by: current_user)
            if target.present? && target != policy.state
              policy.transition!(target, acknowledged: flag(requested["acknowledge_provider_processing"]),
                                         open_ingest_acknowledged: flag(requested["acknowledge_open_ingest"]), by: current_user)
            end
          end
        rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => error
          # Another request created the evaluation's policy between the
          # lookup and the insert. Looking again finds that row, and this
          # request's change applies to it, as a later PUT would.
          raise unless creating && (attempts += 1) == 1 && lost_creation_race?(error)

          retry
        end
        enqueue_unfinished(policy) if finishes_unfinished?(previous, policy.state)

        render json: body(evaluation, policy)
      end

      private

      def body(evaluation, policy)
        project = policy ? policy.project : Project.for_evaluation(evaluation)
        subject = policy || TraceEvaluationPolicy.new(evaluation: evaluation, agent: evaluation.agent)

        {
          available: true,
          policy: TraceEvaluationSerializer.policy(policy),
          readiness: TraceEvaluationSerializer.readiness(evaluation, policy),
          version: TraceGrading.digest(evaluation),
          project: project && { id: project.id, name: project.name },
          permissions: { manage_evaluation_policies: ActionAgent.permitted?(current_user, :manage_evaluation_policies, subject) }
        }
      end

      def policy_params
        raw = params[:policy]
        raw.is_a?(ActionController::Parameters) ? raw.permit(*PERMITTED).to_h : {}
      end

      # Whether saving a new policy failed because the evaluation has one
      # now: the unique index refused the insert, or the uniqueness check
      # saw the other request's row once it was committed.
      def lost_creation_race?(error)
        error.is_a?(ActiveRecord::RecordNotUnique) || error.record.errors.of_kind?(:evaluation_id, :taken)
      end

      def flag(value)
        ActiveModel::Type::Boolean.new.cast(value) == true
      end

      # A resumed policy finishes the results a pause gave back; a disabled
      # one completes them without the judge.
      def finishes_unfinished?(previous, state)
        return false if previous == state

        (previous == "paused" && state == "active") || state == "disabled"
      end

      def enqueue_unfinished(policy)
        TraceEvaluationResult.where(policy_id: policy.id, status: %w[pending running])
          .order(:id).limit(UNFINISHED_LIMIT).pluck(:id)
          .each { |result_id| TraceEvaluationJob.perform_later(result_id) }
      end
    end
  end
end
