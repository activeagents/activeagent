# frozen_string_literal: true

module ActionAgent
  module Api
    # Grading one saved trace with one evaluation, by hand, without running
    # the agent again: which evaluations fit the trace and what it captured,
    # the grade itself, its result, and a retry where one can change it.
    #
    # Traces are looked up by record id among the caller's traces, and
    # evaluations among those of the caller's agents (TraceEvaluationScope).
    # An install that has not created the trace evaluation tables answers
    # `{ available: false }` to a read and 503 to a write.
    class TraceEvaluationsController < BaseController
      include TraceEvaluationScope

      before_action :require_owner!
      before_action :require_trace_grading!

      rescue_from TraceGrading::Refused do |error|
        render json: { error: TraceEvaluationSerializer.refusal(error.code), code: error.code },
          status: action_name == "retry" ? :conflict : :unprocessable_entity
      end

      rescue_from TraceEvaluationReport::InvalidRange do |error|
        render json: { error: error.message, code: "invalid_range" }, status: :bad_request
      end

      # GET /api/traces/:trace_id/evaluations
      #
      # What the trace captured, the evaluations that can grade it with what
      # each would do with every criterion, the evaluations of the same
      # agents that cannot (with why), the trace's results, and where else
      # it was judged.
      def index
        trace = find_owned_trace!(params[:trace_id])
        inputs = TraceGrading::Inputs.new(trace)
        lists = TraceGrading::Compatibility.for_trace(trace, agents: owner_agents, traces: owned_traces)

        render json: {
          available: true,
          trace: {
            id: trace.id, trace_id: trace.trace_id, agent_action: trace.agent_action,
            completed: TraceGrading::Eligibility.completed?(trace),
            manual_refusal: TraceGrading::Eligibility.manual_refusal(trace)
          },
          inputs: inputs.report,
          evaluations: lists[:compatible].map { |evaluation| compatible_json(evaluation, inputs) },
          incompatible: lists[:incompatible].map { |evaluation, code| { id: evaluation.id, name: evaluation.name, refusal: code } },
          results: TraceEvaluationSerializer.summaries(
            trace_evaluation_results.where(telemetry_trace_id: trace.id).includes(:evaluation).order(created_at: :desc, id: :desc),
            trace: trace
          ),
          related: {
            scenario_results: inputs.dashboard_run? ? scenario_results_json(trace) : [],
            calibration_disagreements: calibration_disagreements_json(trace, lists)
          },
          permissions: { evaluate_trace: ActionAgent.permitted?(current_user, :evaluate_trace, trace) }
        }
      end

      # POST /api/traces/:trace_id/evaluations
      #
      # Params:
      #   evaluation_id  the evaluation to grade the trace with (required)
      #
      # 202 with a new result, enqueued for grading; 200 with the result
      # this trace already has for the evaluation as it is now, which is
      # not graded again (see #retry).
      def create
        trace = find_owned_trace!(params[:trace_id])
        return unless authorize_action!(:evaluate_trace, trace)
        return if quota_denied?

        evaluation = find_visible_evaluation!(params.require(:evaluation_id))
        result, created = TraceGrading.request(evaluation: evaluation, trace: trace, requested_by: current_user)
        render json: { result: TraceEvaluationSerializer.detail(result, trace: trace) }, status: created ? :accepted : :ok
      end

      # GET /api/trace_evaluations
      #
      # The grades of the caller's traces over a range of days, by source,
      # outcome and criterion, with the judge's cost, each policy's coverage
      # and a page of results (TraceEvaluationReport).
      #
      # Params:
      #   from, to       the first and last UTC day, YYYY-MM-DD (required;
      #                  at most TraceEvaluationReport::MAX_DAYS apart)
      #   agent_id       only the evaluations of this agent
      #   evaluation_id  only this evaluation
      #   project_id     only the evaluations of this project's target agent
      #   source, outcome, page
      #                  narrow the rows, and only the rows
      #
      # 400 invalid_range for a bad range; 404 for an agent, evaluation or
      # project that is not the caller's.
      def report
        evaluations = visible_evaluations
        named = false
        if params[:agent_id].present?
          raise ActiveRecord::RecordNotFound, "Couldn't find the agent" unless record_id?(params[:agent_id])

          evaluations = evaluations.where(agent_id: owner_agents.find(params[:agent_id]).id)
          named = true
        end
        if params[:evaluation_id].present?
          evaluations = evaluations.where(id: find_visible_evaluation!(params[:evaluation_id]).id)
          named = true
        end
        if params[:project_id].present?
          raise ActiveRecord::RecordNotFound, "Couldn't find the project" unless record_id?(params[:project_id])

          evaluations = evaluations.where(agent_id: owned(Project).find(params[:project_id]).target_agent_id)
          named = true
        end

        report = TraceEvaluationReport.new(
          results: TraceEvaluationResult.where(telemetry_trace_id: owned_traces.select(:id)).where(evaluation_id: evaluations.select(:id)),
          evaluations: evaluations, traces: owned_traces, from: params[:from], to: params[:to],
          source: params[:source], outcome: params[:outcome], page: params[:page].to_s,
          focus: named ? TraceEvaluationPolicy.where(evaluation_id: evaluations.select(:id)) : nil
        )
        render json: { "available" => true }.merge(report.as_json).merge("open_ingest" => TraceEvaluationPolicy.open_ingest?)
      end

      # GET /api/trace_evaluations/:id
      def show
        result = trace_evaluation_results.find(params[:id])
        trace = find_owned_trace!(result.telemetry_trace_id)
        render json: { result: TraceEvaluationSerializer.detail(result, trace: trace) }
      end

      # POST /api/trace_evaluations/:id/retry
      #
      # Grades the result again where that can change it
      # (TraceGrading.retry!); 409 with the reason otherwise.
      def retry
        result = trace_evaluation_results.find(params[:id])
        trace = find_owned_trace!(result.telemetry_trace_id)
        return unless authorize_action!(:evaluate_trace, trace)

        result = TraceGrading.retry!(result, trace: trace)
        render json: { result: TraceEvaluationSerializer.detail(result, trace: trace) }, status: :accepted
      end

      private

      # Renders the 402 enforce_quota! renders, and answers true, when the
      # host's quota checker denies a trace evaluation or raises.
      def quota_denied?
        denial = TraceGrading.quota_denial(current_owner)
        return false if denial.blank?

        body = { error: "Plan limit reached", upgrade_required: true }
        body = denial.is_a?(Hash) ? body.merge(denial) : body.merge(message: denial)
        render json: body, status: :payment_required
        true
      end

      def compatible_json(evaluation, inputs)
        status = TraceGrader.judge_status(evaluation)
        judge = status.slice(:needed, :ready, :provider, :model, :credentials, :reason)

        {
          id: evaluation.id,
          name: evaluation.name,
          version: TraceGrading.digest(evaluation),
          judge: judge,
          judge_calls: TraceGrading::Compatibility.judge_calls(evaluation, inputs, judge: judge),
          criteria: TraceGrading::Compatibility.criteria(evaluation, inputs, judge: judge)
        }
      end

      # The scenario results whose replay ran as +trace+: the caller's agent
      # runs with this external trace id, and the results of the caller's
      # evaluations that point at them.
      def scenario_results_json(trace)
        runs = AgentRun.where(agent: owner_agents, trace_id: trace.trace_id).select(:id)
        EvaluationScenarioResult
          .where(agent_run_id: runs, evaluation_run_id: EvaluationRun.where(evaluation_id: visible_evaluations.select(:id)).select(:id))
          .includes(:scenario, evaluation_run: :evaluation).order(:id).map do |row|
            evaluation = row.evaluation_run.evaluation
            {
              id: row.id, evaluation_id: evaluation.id, evaluation_name: evaluation.name, run_id: row.evaluation_run_id,
              scenario_key: row.scenario.key, status: row.status
            }
          end
      end

      # The candidate evaluations whose stored judge calibration names
      # +trace+ among the traces where the judge disagreed with people.
      def calibration_disagreements_json(trace, lists)
        candidates = lists[:compatible] + lists[:incompatible].map(&:first)
        candidates.filter_map do |evaluation|
          calibration = evaluation.config.is_a?(Hash) ? evaluation.config[JudgeCalibration::CONFIG_KEY] : nil
          rows = calibration.is_a?(Hash) ? Array(calibration["disagreements"]) : []
          next unless rows.any? { |row| row.is_a?(Hash) && row["id"].to_s == trace.id.to_s }

          { evaluation_id: evaluation.id, evaluation_name: evaluation.name }
        end
      end
    end
  end
end
