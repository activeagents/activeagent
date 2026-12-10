# frozen_string_literal: true

module ActionAgent
  # The JSON of a grade of a saved trace (TraceEvaluationResult), as the
  # dashboard's trace evaluation API returns it, the JSON of an evaluation's
  # trace grading policy (TraceEvaluationPolicy) and its readiness, and the
  # sentence for each reason a grade, a retry or a policy change is refused.
  #
  # A summary is one line of a listing; it reads no trace's spans, so its
  # `retryable` leaves out whether the trace changed since it was graded.
  # The detail adds the criteria and what the grade read, and decides
  # `retryable` with the trace.
  module TraceEvaluationSerializer
    # What a refused grade, retry or policy change answers with, by its code.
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
                       "then restart the web and job processes.",
      # A policy's change of state or settings.
      "invalid_transition" => "The policy cannot move from its current state to that one.",
      "cap_period_in_use" => "The cap period cannot change while the current period has counted judge calls or results. " \
                             "Change it once the period is over.",
      "incompatible" => "The evaluation cannot grade traces.",
      "agent_class_mismatch" => "The agent's class name does not end in \"Agent\", so its traces are looked up under another " \
                                "name than the one its application reports, and none would ever match.",
      "judge_unavailable" => "The evaluation asks the judge, and the judge cannot be asked.",
      "judge_call_cap_zero" => "The evaluation asks the judge, so the judge call cap must be above 0.",
      "judge_on_host_credentials" => "The judge would run on the host's own provider credentials. Add a provider API key " \
                                     "for the judge's provider, or ask the host to allow this.",
      "cost_cap_unpriced" => "The judge's model has no known price, so a cost cap could not hold. Pin a priced judge model " \
                             "or remove the cost cap.",
      "acknowledgement_required" => "Sampled answers are sent to the judge's provider. Acknowledge this to enable grading.",
      "open_ingest_acknowledgement_required" => "The trace ingest endpoint accepts traces without a key, so anyone who can " \
                                                "reach it can make the policy grade and spend. Set ActionAgent.ingest_api_key, " \
                                                "or acknowledge this to enable grading.",
      "inline_queue_adapter" => "Jobs run inline, so grading would run inside trace ingest. Configure a background queue adapter."
    }.freeze

    # How many of an agent's newest traces #readiness reads.
    RECENT_TRACES = 500
    # How many actions #readiness lists.
    RECENT_ACTIONS = 20

    module_function

    # The sentence for refusal +code+; the code itself when it has none.
    def refusal(code)
      REFUSALS.fetch(code.to_s, code.to_s)
    end

    # The lines of a listing of +trace+'s results. The trace's fingerprint,
    # the agents, agent versions and policies the results name, and which
    # results hold a criterion the judge may be asked about again are read
    # once for the whole list, not once a line.
    #
    # @return [Array<Hash>]
    def summaries(results, trace:)
      results = results.to_a
      known = {
        fingerprint: TraceGrading.fingerprint(trace),
        agents: Agent.where(id: results.filter_map(&:agent_id).uniq).pluck(:id, :name).to_h,
        versions: AgentVersion.where(id: results.filter_map(&:agent_version_id).uniq).pluck(:id, :version_number).to_h,
        policy_states: TraceEvaluationPolicy.where(id: results.filter_map(&:policy_id).uniq).pluck(:id, :state).to_h,
        redecidable: TraceEvaluationResult.redecidable_ids(results.map(&:id))
      }
      results.map { |result| summary(result, trace: trace, known: known) }
    end

    # One line of a listing. With +trace+ (the result's trace, loaded),
    # `trace.changed` says whether its spans changed since the grade;
    # without it, that is nil. +known+ holds what #summaries read once for
    # many lines; without it each value is read here. A listing of many
    # traces' results can add `trace_ids` (record id => external id) and
    # `redecidable` (TraceEvaluationResult.redecidable_ids) to it.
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
          trace_id: trace_id_of(result, trace, known),
          agent_action: result.agent_action,
          received_at: result.trace_received_at&.utc&.iso8601,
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
        retryable: result.retryable?(redecidable: known&.key?(:redecidable) ? known[:redecidable].include?(result.id) : nil),
        created_at: result.created_at&.utc&.iso8601,
        completed_at: result.completed_at&.utc&.iso8601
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

    # A policy's settings, state and what its current period has counted;
    # nil without a policy.
    #
    # `period` is the period now running. Counters stored for a period that
    # is over read as zero, as the next reservation will set them.
    # `pending_results` counts the policy's results not yet complete.
    #
    # @return [Hash, nil]
    def policy(policy, now = Time.current)
      return nil if policy.nil?

      {
        id: policy.id, evaluation_id: policy.evaluation_id, agent_id: policy.agent_id, agent_action: policy.agent_action,
        state: policy.state, pause_reason: policy.pause_reason,
        grade_fraction: policy.grade_fraction, judge_call_cap: policy.judge_call_cap, cost_cap_usd: policy.cost_cap_usd,
        result_cap: policy.result_cap, cap_period: policy.cap_period,
        period: policy_period(policy, now),
        activated_at: policy.activated_at&.utc&.iso8601, deactivated_at: policy.deactivated_at&.utc&.iso8601,
        provider_ack_at: policy.provider_ack_at&.utc&.iso8601, open_ingest_ack_at: policy.open_ingest_ack_at&.utc&.iso8601,
        pending_results: TraceEvaluationResult.where(policy_id: policy.id, status: %w[pending running]).count,
        updated_by_id: policy.updated_by_id, updated_at: policy.updated_at&.utc&.iso8601
      }.as_json
    end

    # Whether +evaluation+'s traces could be graded automatically now, and
    # what stands in the way: what activating +policy+ (or, with none, a
    # new policy with the default settings) would be refused with, the
    # judge, the actions and how many application-reported traces the
    # agent's latest traces show, and the install's queue and ingest.
    #
    # `actions` and `recent_reported` come from one read of the agent's
    # RECENT_TRACES newest traces, by id: their distinct actions (at most
    # RECENT_ACTIONS), and how many of them an application reported (not
    # the dashboard's own runs) with status OK. `trigger_installed` says
    # whether the install's trace model inherits from TelemetryTrace: only
    # its traces are offered to automatic grading as they are stored.
    #
    # @return [Hash]
    def readiness(evaluation, policy)
      judge = TraceGrader.judge_status(evaluation)
      candidate = policy || TraceEvaluationPolicy.new(evaluation: evaluation, agent: evaluation.agent)
      rows = recent_traces(evaluation.agent)

      {
        refusal: candidate.activation_refusal(acknowledged: false, open_ingest_acknowledged: false, judge: judge),
        evaluation_archived: evaluation.archived?,
        judge_calls_per_trace: [ evaluation.llm_criteria.size, TraceGrading::MAX_JUDGE_CALLS_PER_RESULT ].min,
        judge: judge,
        actions: rows.map(&:first).compact_blank.uniq.first(RECENT_ACTIONS),
        recent_reported: rows.count { |_action, service, status| status == "OK" && service != AgentExecutionService::SERVICE_NAME },
        inline_queue: TraceEvaluationPolicy.inline_queue?,
        open_ingest: TraceEvaluationPolicy.open_ingest?,
        trigger_installed: (ActionAgent.trace_model <= ActionAgent::TelemetryTrace) || false,
        match_stale: policy ? policy.match_stale? : false
      }
    end

    # [agent_action, service_name, status] of +agent+'s newest traces, read
    # inside the tenant of the agent's owner.
    def recent_traces(agent)
      return [] if agent.nil?

      traces = ActionAgent.trace_model.for_account(ActionAgent.tenant_for(agent.owner))
      agent.telemetry_traces(traces).order(id: :desc).limit(RECENT_TRACES).pluck(:agent_action, :service_name, :status)
    end

    def policy_period(policy, now)
      start = TraceGrading::Budget.period_start(policy, now)
      current = policy.period_started_at.present? && policy.period_started_at >= start

      {
        started_at: start.utc.iso8601,
        ends_at: (policy.cap_period == "month" ? start.next_month : start.tomorrow).utc.iso8601,
        judge_calls: current ? policy.period_judge_calls : 0,
        unpriced_calls: current ? policy.period_unpriced_calls : 0,
        cost_usd: current ? policy.period_cost_usd : BigDecimal("0"),
        results: current ? policy.period_results : 0,
        exhausted: TraceGrading::Budget.exhausted(policy, now)
      }
    end

    # The external id of +result+'s trace: +trace+'s, else the one +known+
    # holds, else read.
    def trace_id_of(result, trace, known)
      return trace.trace_id if trace
      return known[:trace_ids][result.telemetry_trace_id] if known&.key?(:trace_ids)

      TelemetryTrace.where(id: result.telemetry_trace_id).pick(:trace_id)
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
