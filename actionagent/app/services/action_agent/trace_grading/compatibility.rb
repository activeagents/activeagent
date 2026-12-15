# frozen_string_literal: true

module ActionAgent
  module TraceGrading
    # Which evaluations can grade a stored trace, and what a grade would do
    # with each criterion before any judge is asked.
    #
    # An evaluation grades a trace when it is in use, scores from criteria it
    # defines rather than from its own scenarios, has at least one criterion
    # a single trace can answer, does not evaluate the judge itself, and
    # belongs to the agent whose trace it is (Agent#telemetry_traces).
    module Compatibility
      # The most agents #for_trace considers for one trace.
      CANDIDATE_LIMIT = 200

      # The criterion types that read the answer.
      ANSWER_TYPES = %w[response_present min_length contains not_contains llm_judge].freeze

      class << self
        # Why +evaluation+ cannot grade a trace of any agent, or nil:
        #
        #   evaluation_archived       it is archived
        #   scenario_suite            it replays its own scenarios
        #   criteria_not_defined      it has no criteria yet (a judge-defined
        #                             evaluation before its first run)
        #   no_single_trace_criteria  every criterion aggregates over many
        #                             traces
        #   judge_agent               its agent is the judge's own
        #
        # @return [String, nil]
        def refusal(evaluation)
          criteria = Array(evaluation.criteria)
          return "evaluation_archived" if evaluation.archived?
          return "scenario_suite" if evaluation.scenario_suite?
          return "criteria_not_defined" if criteria.empty?
          return "no_single_trace_criteria" if criteria.none? { |criterion| SINGLE_TRACE_TYPES.include?(type_of(criterion)) }
          return "judge_agent" if evaluation.agent&.reported_agent_class == EvaluationRunnerService::JUDGE_AGENT_NAME

          nil
        end

        # What grading the trace +inputs+ reads would do with each criterion
        # of +evaluation+, before any judge call: score it, find it
        # unscorable (with the reason), or find it does not apply to one
        # trace. What only the grade itself can find out (a quota, a budget,
        # the judge's reply) is not foreseen.
        #
        # @param inputs [Inputs]
        # @param judge [Hash] :needed and :ready, as the grader reports its
        #   judge
        # @return [Array<Hash>] { key:, type:, expected:, reason: }, where
        #   expected is "scorable", "unscorable" or "not_applicable"
        def criteria(evaluation, inputs, judge:)
          judged = 0
          Array(evaluation.criteria).map do |criterion|
            entry = criterion.is_a?(Hash) ? criterion.stringify_keys : {}
            expected, reason = expectation(entry, inputs, judge)
            # One result makes at most MAX_JUDGE_CALLS_PER_RESULT judge
            # calls; the judge criteria after that many are not asked.
            if entry["type"] == "llm_judge" && expected == "scorable"
              judged += 1
              expected, reason = "unscorable", "per_result_limit" if judged > MAX_JUDGE_CALLS_PER_RESULT
            end
            { key: entry["key"], type: entry["type"], expected: expected, reason: reason }
          end
        end

        # How many judge calls a grade of the trace +inputs+ reads would
        # make: one per judge criterion that would be scored, never more
        # than one result may make.
        #
        # @return [Integer]
        def judge_calls(evaluation, inputs, judge:)
          criteria(evaluation, inputs, judge: judge).count do |entry|
            entry[:type] == "llm_judge" && entry[:expected] == "scorable"
          end
        end

        # The evaluations that can grade +trace+, and those of the same
        # agents that cannot, with why.
        #
        # The candidate agents come from one query over +agents+: the agent
        # the trace was attributed to, those whose class name is the
        # trace's class with or without its "Agent" suffix, and authored
        # agents with no class name, whose class is derived from their own
        # name. The first two sort ahead of the last, so CANDIDATE_LIMIT
        # never cuts them. Each candidate is kept only when the trace is one
        # of its traces. Another agent's evaluations are in neither list.
        #
        # @param agents [ActiveRecord::Relation] the agents the caller may read
        # @param traces [ActiveRecord::Relation] the traces the caller may read
        # @return [Hash] compatible: [Evaluation], incompatible: [[Evaluation, code]]
        def for_trace(trace, agents:, traces:)
          lists = { compatible: [], incompatible: [] }
          return lists unless traces.where(id: trace.id).exists?

          owners = candidate_agents(trace, agents).select { |agent| owns?(agent, trace, traces) }
          return lists if owners.empty?

          by_id = owners.index_by(&:id)
          Evaluation.where(agent_id: by_id.keys).includes(:scenarios).order(:id).each do |evaluation|
            evaluation.association(:agent).target = by_id[evaluation.agent_id]
            code = refusal(evaluation)
            code ? lists[:incompatible] << [ evaluation, code ] : lists[:compatible] << evaluation
          end
          lists
        end

        private

        def type_of(criterion)
          criterion.is_a?(Hash) ? criterion.stringify_keys["type"] : nil
        end

        def candidate_agents(trace, agents)
          class_name = trace.agent_class.to_s
          names = [ class_name, class_name.delete_suffix("Agent") ].reject(&:blank?).uniq
          table = agents.arel_table
          named = Arel::Nodes::Case.new
            .when(table[:id].eq(trace.agent_id).or(table[:agent_class_name].in(names))).then(0)
            .else(1)

          agents.where(id: trace.agent_id)
            .or(agents.where(agent_class_name: names))
            .or(agents.where.not(status: :observed).where(agent_class_name: [ nil, "" ]))
            .reorder(named, :id).limit(CANDIDATE_LIMIT).to_a
        end

        # Whether +trace+, already known to be among +traces+, is one of
        # +agent+'s traces (Agent#telemetry_traces). Any agent but an
        # observed one owns exactly the traces of its class, so that needs
        # no query.
        def owns?(agent, trace, traces)
          return agent.telemetry_traces(traces).where(id: trace.id).exists? if agent.observed?

          agent.reported_agent_class == trace.agent_class
        end

        # [expected, reason] for one criterion.
        def expectation(criterion, inputs, judge)
          type = criterion["type"]
          return [ "not_applicable", "window_aggregate" ] if Evaluation::TELEMETRY_CRITERION_TYPES.include?(type)
          return [ "not_applicable", "unsupported_type" ] unless SINGLE_TRACE_TYPES.include?(type)

          reason = case type
          when "max_latency_ms" then "metric_missing" if inputs.duration_ms.nil?
          when "token_budget" then "metric_missing" if inputs.output_tokens.nil?
          when "tool_called" then "invalid_config" if invalid_call_bound?(criterion)
          when *ANSWER_TYPES then answer_reason(criterion, inputs.answer, judge)
          end
          reason ? [ "unscorable", reason ] : [ "scorable", nil ]
        end

        # Why a criterion that reads the answer cannot be scored, or nil.
        def answer_reason(criterion, answer, judge)
          case answer.state
          when "absent" then return "content_not_captured"
          when "redacted" then return "content_redacted"
          end

          case criterion["type"]
          when "llm_judge"
            return "answer_empty" if answer.state == "empty"

            "judge_unavailable" unless judge[:ready]
          when "min_length"
            "content_truncated" if answer.state == "truncated" && answer.chars.nil? && answer.text.to_s.length < min_chars(criterion)
          when "contains", "not_contains"
            "content_truncated" if answer.state == "truncated" && !matches?(answer.text, criterion)
          end
        end

        # Whether a tool_called criterion holds a bound that is not a whole
        # number, or a max_calls below its min_calls (1 when not set), which
        # the grader leaves undecided.
        def invalid_call_bound?(criterion)
          config = config_of(criterion)
          min_calls, max_calls = %w[min_calls max_calls].map { |name| Evaluation.tool_call_bound(config[name]) }
          return true if [ min_calls, max_calls ].include?(:invalid)

          !max_calls.nil? && max_calls < (min_calls || 1)
        end

        # The minimum the sampling runner measures a min_length criterion by.
        def min_chars(criterion)
          [ config_of(criterion).fetch("chars", 40).to_i, 1 ].max
        end

        def matches?(text, criterion)
          ActiveAgent::Evals::Scorer.matches_pattern?(text, config_of(criterion)["pattern"])
        end

        def config_of(criterion)
          config = criterion["config"]
          config.is_a?(Hash) ? config.stringify_keys : {}
        end
      end
    end
  end
end
