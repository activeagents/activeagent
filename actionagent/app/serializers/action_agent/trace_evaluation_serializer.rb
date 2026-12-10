# frozen_string_literal: true

module ActionAgent
  # The JSON of a grade of a saved trace (TraceEvaluationResult), as the
  # dashboard's trace evaluation API returns it, and the sentence for each
  # reason a grade or a retry is refused.
  #
  # A summary is one line of a listing; it reads no trace's spans, so its
  # `retryable` leaves out whether the trace changed since it was graded.
  # The detail adds the criteria and what the grade read, and decides
  # `retryable` with the trace.
  module TraceEvaluationSerializer
    # What a refused grade or retry answers with, by its code.
    REFUSALS = {
      "evaluation_archived" => "The evaluation is archived. Restore it to grade traces with it.",
      "scenario_suite" => "The evaluation is a scenario suite: it replays its own scenarios and does not grade saved traces.",
      "criteria_not_defined" => "The evaluation has no criteria yet. A judge-defined evaluation writes them on its first run.",
      "no_single_trace_criteria" => "Every criterion of the evaluation is measured over many traces, so none applies to one trace.",
      "judge_agent" => "The evaluation belongs to the judge's own agent, whose traces are not graded.",
      "different_agent" => "The trace is not one of the evaluation's agent's traces.",
      "judge_trace" => "The trace is one of the judge's own calls, which are not graded.",
      "awaiting_input" => "The run is waiting for input. Grade it once it has finished.",
      "still_arriving" => "The trace is still arriving over OpenTelemetry. Grade it once it has not changed for " \
                          "#{TraceGrading::OTLP_SETTLE.inspect}.",
      "evaluation_changed" => "The evaluation changed after this grade. Grade the trace again to get a result for the new version.",
      "not_retryable" => "Grading this result again cannot change it, or a grading job is working on it now.",
      "policy_not_active" => "The policy that graded this trace is gone or not active.",
      "budget_exhausted" => "The policy's judge budget for this period is spent.",
      "unavailable" => "Trace evaluation tables are missing. Run the dashboard's install generator and migrate, " \
                       "then restart the web and job processes."
    }.freeze

    module_function

    # The sentence for refusal +code+; the code itself when it has none.
    def refusal(code)
      REFUSALS.fetch(code.to_s, code.to_s)
    end

    # The lines of a listing of +trace+'s results. The trace's fingerprint
    # and the agents, agent versions and policies the results name are read
    # once for the whole list, not once a line.
    #
    # @return [Array<Hash>]
    def summaries(results, trace:)
      results = results.to_a
      known = {
        fingerprint: TraceGrading.fingerprint(trace),
        agents: Agent.where(id: results.filter_map(&:agent_id).uniq).pluck(:id, :name).to_h,
        versions: AgentVersion.where(id: results.filter_map(&:agent_version_id).uniq).pluck(:id, :version_number).to_h,
        policy_states: TraceEvaluationPolicy.where(id: results.filter_map(&:policy_id).uniq).pluck(:id, :state).to_h
      }
      results.map { |result| summary(result, trace: trace, known: known) }
    end

    # One line of a listing. With +trace+ (the result's trace, loaded),
    # `trace.changed` says whether its spans changed since the grade;
    # without it, that is nil. +known+ holds what #summaries read once for
    # many lines; without it each value is read here.
    #
    # @return [Hash]
    def summary(result, trace: nil, known: nil)
      evaluation = result.evaluation
      agent = known ? known_pair(known[:agents], result.agent_id) : result.agent_id && Agent.where(id: result.agent_id).pick(:id, :name)
      version = if known
        known_pair(known[:versions], result.agent_version_id)
      else
        result.agent_version_id && AgentVersion.where(id: result.agent_version_id).pick(:id, :version_number)
      end
      policy_state = if known
        known[:policy_states][result.policy_id]
      else
        result.policy_id && TraceEvaluationPolicy.where(id: result.policy_id).pick(:state)
      end
      changed = if trace.nil?
        nil
      elsif known
        result.trace_fingerprint.present? && result.trace_fingerprint != known[:fingerprint]
      else
        result.trace_changed?(trace)
      end

      {
        id: result.id,
        source: result.source,
        status: result.status,
        outcome: result.outcome,
        score: result.score&.to_f,
        evaluation: {
          id: evaluation.id, name: evaluation.name, version: result.evaluation_digest,
          current: TraceGrading.digest(evaluation) == result.evaluation_digest
        },
        trace: {
          id: result.telemetry_trace_id,
          trace_id: trace ? trace.trace_id : TelemetryTrace.where(id: result.telemetry_trace_id).pick(:trace_id),
          agent_action: result.agent_action,
          received_at: result.trace_received_at&.iso8601,
          changed: changed
        },
        agent: agent && { id: agent[0], name: agent[1] },
        agent_version: version && { id: version[0], number: version[1] },
        policy_id: result.policy_id,
        policy_state: policy_state,
        # The policy as it was when it graded, kept after the policy is gone.
        policy: result.source == "auto" ? result.policy_snapshot : nil,
        judge: {
          provider: result.judge_provider, model: result.judge_model, calls: result.judge_calls,
          unpriced_calls: result.judge_unpriced_calls, input_tokens: result.judge_input_tokens,
          output_tokens: result.judge_output_tokens, cost_usd: result.judge_cost_usd&.to_f
        },
        requested_by_id: result.requested_by_id,
        attempts: result.attempts,
        retryable: result.retryable?,
        created_at: result.created_at&.iso8601,
        completed_at: result.completed_at&.iso8601
      }
    end

    # The whole result: the summary, each criterion's state and what the
    # grade read of the trace. `retryable` counts a manual result whose
    # +trace+ changed since it was graded.
    #
    # @return [Hash]
    def detail(result, trace:)
      summary(result, trace: trace).merge(
        criteria: result.criterion_results.map { |row| criterion(row) },
        inputs: result.inputs,
        retryable: result.retryable?(trace: trace)
      )
    end

    # [id, value] for +id+ in +values+ (id => value); nil when +id+ is nil
    # or its record is gone.
    def known_pair(values, id)
      id && values.key?(id) ? [ id, values[id] ] : nil
    end

    def criterion(row)
      {
        position: row.position, key: row.criterion_key, type: row.criterion_type, state: row.state,
        score: row.score&.to_f, reason: row.reason, detail: row.detail, evidence: row.evidence
      }
    end
  end
end
