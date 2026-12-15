# frozen_string_literal: true

module ActionAgent
  # The grades of saved traces over a range of UTC days, by where they came
  # from, how they came out, criterion by criterion, what the judge cost,
  # and how much of each policy's traffic was graded.
  #
  # Three sources are counted apart:
  #
  #   manual           results an operator asked for
  #   auto             results a policy created
  #   scenario_replay  the scenario results of suite runs executed here
  #                    (an imported run's results are left out)
  #
  # A result belongs to the range by the time its trace arrived
  # (`trace_received_at`), not by when it was graded. A scenario result
  # belongs to it by when it was created. `not_included` counts the runs the
  # three sources leave out: generation-sampling runs and imported runs.
  #
  # Coverage is per policy, over the latest activation only: the policy
  # agent's traces that arrived in the range while the policy was enabled,
  # with status OK and not run by the dashboard (the candidates), against
  # its complete automatic results for traces that arrived then. It is
  # computed for at most COVERAGE_POLICIES policies; the rest are listed as
  # skipped.
  #
  # Every count is one grouped statement, so the number of statements does
  # not grow with the number of results, and no statement reads a trace's
  # spans.
  class TraceEvaluationReport
    # The longest range, in days between its first and last day.
    MAX_DAYS = 92
    # Rows per page.
    PER_PAGE = 50
    # The highest page number read; a larger one reads as this, so the
    # offset stays within what the database accepts. It is past any real
    # row count, so its page is empty.
    MAX_PAGE = 1_000_000
    # How many policies coverage is computed for.
    COVERAGE_POLICIES = 20

    SOURCES = TraceEvaluationResult::SOURCES
    OUTCOMES = TraceEvaluationResult::OUTCOMES
    # What a row filter on outcome accepts: an outcome, or pending for a
    # result not yet complete.
    ROW_OUTCOMES = (OUTCOMES + %w[pending]).freeze
    # A scenario result's status, as the report counts it.
    SCENARIO_OUTCOMES = { "passed" => "passed", "failed" => "failed", "errored" => "error", "pending" => "pending" }.freeze
    DAY = /\A\d{4}-\d{2}-\d{2}\z/

    # The range is missing, is not two dates, ends before it starts, or is
    # longer than MAX_DAYS.
    class InvalidRange < StandardError; end

    # @param results [ActiveRecord::Relation] the TraceEvaluationResults the
    #   caller may read
    # @param evaluations [ActiveRecord::Relation] the Evaluations the caller
    #   may read, narrowed to the ones asked about
    # @param traces [ActiveRecord::Relation] the traces the caller may read
    # @param from [String, Date] the first day, YYYY-MM-DD, UTC
    # @param to [String, Date] the last day, included
    # @param source [String, nil] narrows the rows to one source
    # @param outcome [String, nil] narrows the rows to one outcome, or to
    #   pending
    # @param page [Integer] the page of rows, from 1 to MAX_PAGE
    # @param focus [ActiveRecord::Relation, nil] the policies to compute
    #   coverage for; without it, those of +evaluations+
    # @raise [InvalidRange]
    def initialize(results:, evaluations:, traces:, from:, to:, source: nil, outcome: nil, page: 1, focus: nil)
      @from = day(from, "from")
      @to = day(to, "to")
      raise InvalidRange, "The range ends before it starts." if @to < @from
      raise InvalidRange, "The range is longer than #{MAX_DAYS} days." if (@to - @from).to_i > MAX_DAYS

      @results, @evaluations, @traces, @focus = results, evaluations, traces, focus
      @source = source.to_s.presence_in(SOURCES)
      @outcome = outcome.to_s.presence_in(ROW_OUTCOMES)
      @page = page.to_i.clamp(1, MAX_PAGE)
      @start = Time.utc(@from.year, @from.month, @from.day)
      @stop = Time.utc(@to.year, @to.month, @to.day) + 1.day
    end

    # @return [Hash] JSON-safe, with string keys
    def as_json(*)
      rows = listed
      by_criterion, by_policy, by_version = with_evaluation_names(criteria, coverage, versions)

      {
        from: @from.iso8601, to: @to.iso8601,
        history_starts_at: @traces.minimum(:created_at)&.utc&.iso8601,
        sources: sources,
        not_included: not_included,
        criteria: by_criterion,
        judge: judge,
        coverage: by_policy,
        versions: by_version,
        rows: page_rows(rows),
        page: @page, per_page: PER_PAGE, total_rows: rows.count
      }.as_json
    end

    private

    def day(value, name)
      return value if value.is_a?(Date)
      raise InvalidRange, "Give #{name} as a date, YYYY-MM-DD." unless value.to_s.match?(DAY)

      Date.iso8601(value.to_s)
    rescue ArgumentError
      raise InvalidRange, "Give #{name} as a date, YYYY-MM-DD."
    end

    # The results whose trace arrived in the range.
    def in_range
      @results.where(trace_received_at: @start...@stop)
    end

    def tally
      { "total" => 0, "passed" => 0, "failed" => 0, "unscorable" => 0, "error" => 0, "pending" => 0 }
    end

    # +lists+ of entries naming an evaluation by `evaluation_id`, each entry
    # with `evaluation_name` after it, so a client need not have loaded the
    # evaluation (an archived one, say) to name it. The names are read in
    # one statement for every entry of every list.
    def with_evaluation_names(*lists)
      ids = lists.flatten.filter_map { |entry| entry[:evaluation_id] || entry["evaluation_id"] }.uniq
      names = ids.empty? ? {} : Evaluation.where(id: ids).pluck(:id, :name).to_h
      lists.map do |list|
        list.map do |entry|
          entry.flat_map do |key, value|
            next [ [ key, value ] ] unless key.to_s == "evaluation_id"

            [ [ key, value ], [ key.is_a?(Symbol) ? :evaluation_name : "evaluation_name", names[value] ] ]
          end.to_h
        end
      end
    end

    def sources
      counts = SOURCES.index_with { tally }
      in_range.group(:source, :outcome, :status).count.each do |(source, outcome, status), count|
        next unless counts.key?(source)

        bucket = status == "complete" && OUTCOMES.include?(outcome) ? outcome : "pending"
        counts[source]["total"] += count
        counts[source][bucket] += count
      end

      replay = tally
      EvaluationScenarioResult.where(evaluation_run_id: runs.where(external_run_id: [ nil, "" ]).select(:id), created_at: @start...@stop)
        .group(:status).count.each do |status, count|
          status = EvaluationScenarioResult.statuses.key(status) if status.is_a?(Integer)
          bucket = SCENARIO_OUTCOMES.fetch(status.to_s, "pending")
          replay["total"] += count
          replay[bucket] += count
        end
      counts.merge("scenario_replay" => replay)
    end

    def runs
      EvaluationRun.where(evaluation_id: @evaluations.select(:id))
    end

    def not_included
      in_range_runs = runs.where(created_at: @start...@stop)
      {
        generation_sampling_runs: in_range_runs.where(external_run_id: [ nil, "" ])
          .where.not(evaluation_id: EvaluationScenario.select(:evaluation_id)).count,
        imported_runs: in_range_runs.where.not(external_run_id: [ nil, "" ]).count
      }
    end

    # One entry per evaluation, criterion and source, in the order of the
    # evaluation's criteria: how many rows ended in each state, and how many
    # carry each reason.
    def criteria
      rows = TraceEvaluationCriterionResult.quoted_table_name
      results = TraceEvaluationResult.quoted_table_name
      keys = [ "#{results}.evaluation_id", "#{rows}.criterion_key", "#{rows}.criterion_type", "#{results}.source" ].map { |sql| Arel.sql(sql) }
      joined = TraceEvaluationCriterionResult.joins(:result).where(trace_evaluation_result_id: in_range.select(:id))

      entries = {}
      joined.group(*keys, Arel.sql("#{rows}.state"))
        .pluck(*keys, Arel.sql("#{rows}.state"), Arel.sql("COUNT(*)"), Arel.sql("MIN(#{rows}.position)"))
        .each do |evaluation_id, key, type, source, state, count, position|
          entry = entries[[ evaluation_id, key, type, source ]] ||= {
            "evaluation_id" => evaluation_id, "key" => key, "type" => type, "source" => source,
            **TraceEvaluationCriterionResult::STATES.index_with(0), "reasons" => {}, "position" => position
          }
          entry[state] = entry.fetch(state, 0) + count
          entry["position"] = [ entry["position"], position ].min
        end
      joined.where.not(reason: nil).group(*keys, Arel.sql("#{rows}.reason"))
        .pluck(*keys, Arel.sql("#{rows}.reason"), Arel.sql("COUNT(*)"))
        .each do |evaluation_id, key, type, source, reason, count|
          entries[[ evaluation_id, key, type, source ]]&.fetch("reasons")&.store(reason, count)
        end

      entries.values
        .sort_by { |entry| [ entry["evaluation_id"], entry["position"], entry["key"], SOURCES.index(entry["source"]) || SOURCES.size ] }
        .map { |entry| entry.except("position") }
    end

    def judge
      sums = in_range.pick(
        Arel.sql("SUM(judge_calls)"), Arel.sql("SUM(judge_unpriced_calls)"), Arel.sql("SUM(judge_input_tokens)"),
        Arel.sql("SUM(judge_output_tokens)"), Arel.sql("SUM(judge_cost_usd)")
      ) || []
      calls, unpriced, input, output, cost = sums
      {
        calls: calls.to_i, unpriced_calls: unpriced.to_i, input_tokens: input.to_i, output_tokens: output.to_i,
        cost_usd: (cost || 0).to_d.to_s
      }
    end

    # Each version the range's results were graded under, with how many
    # results it has, whether it is the evaluation's version now, and the
    # judge models that answered for it.
    def versions
      counts = in_range.group(:evaluation_id, :evaluation_digest, :judge_model).count
      evaluations = Evaluation.where(id: counts.keys.map(&:first).uniq).index_by(&:id)
      counts.group_by { |(evaluation_id, digest, _model), _count| [ evaluation_id, digest ] }.map do |(evaluation_id, digest), entries|
        evaluation = evaluations[evaluation_id]
        {
          evaluation_id: evaluation_id, version: digest, results: entries.sum(&:last),
          current: evaluation.present? && TraceGrading.digest(evaluation) == digest,
          judge_models: entries.filter_map { |(_id, _digest, model), _count| model.presence }.uniq.sort
        }
      end.sort_by { |entry| [ entry[:evaluation_id], entry[:current] ? 0 : 1, entry[:version] ] }
    end

    # The results the row filters leave.
    def listed
      rows = in_range
      rows = rows.where(source: @source) if @source
      case @outcome
      when nil then rows
      when "pending" then rows.where.not(status: "complete")
      else rows.where(status: "complete", outcome: @outcome)
      end
    end

    # The page's results as summaries, newest trace first. What the
    # summaries name besides the result and its evaluation is read once for
    # the page.
    def page_rows(rows)
      page = rows.includes(:evaluation).order(trace_received_at: :desc, id: :desc).offset((@page - 1) * PER_PAGE).limit(PER_PAGE).to_a
      return [] if page.empty?

      known = {
        trace_ids: @traces.where(id: page.map(&:telemetry_trace_id).uniq).pluck(:id, :trace_id).to_h,
        agents: Agent.where(id: page.filter_map(&:agent_id).uniq).pluck(:id, :name).to_h,
        versions: AgentVersion.where(id: page.filter_map(&:agent_version_id).uniq).pluck(:id, :version_number).to_h,
        policy_states: TraceEvaluationPolicy.where(id: page.filter_map(&:policy_id).uniq).pluck(:id, :state).to_h,
        redecidable: TraceEvaluationResult.redecidable_ids(page.map(&:id))
      }
      page.map { |result| TraceEvaluationSerializer.summary(result, known: known) }
    end

    # --- coverage --------------------------------------------------------------

    def coverage
      policies = (@focus || TraceEvaluationPolicy.where(evaluation_id: @evaluations.select(:id)))
        .includes(:agent).order(updated_at: :desc, id: :desc).to_a
      now = Time.current
      policies.each_with_index.map do |policy, index|
        index < COVERAGE_POLICIES ? policy_coverage(policy, now) : skipped_coverage(policy)
      end
    end

    def coverage_entry(policy)
      {
        policy_id: policy.id, evaluation_id: policy.evaluation_id, state: policy.state, grade_fraction: policy.grade_fraction,
        skipped: false, candidates: nil, graded: nil, pending: nil, ratio: nil, excluded: nil, window: nil
      }
    end

    def skipped_coverage(policy)
      coverage_entry(policy).merge(
        skipped: true,
        denominator: "Not computed: coverage is computed for #{COVERAGE_POLICIES} policies at a time. " \
                     "Narrow the report to this policy's evaluation to see it."
      )
    end

    # The range cut to the policy's latest activation: from its start to
    # the end of the range, its deactivation or now, whichever is first.
    # Counts the candidates, the traces left out beside them, and the
    # graded results in that window; the numbers are nil when the policy
    # was never enabled or the window is empty.
    def policy_coverage(policy, now)
      entry = coverage_entry(policy).merge(denominator: denominator(policy))
      return entry if policy.activated_at.nil? || policy.agent.nil?

      lower = [ @start, policy.activated_at ].max
      cap = policy.deactivated_at || now
      return entry if lower >= @stop || lower > cap

      traces = policy.agent.telemetry_traces(@traces).where(created_at: lower...@stop).where(created_at: ..cap)
      traces = traces.where(agent_action: policy.agent_action) if policy.agent_action.present?
      by_status = traces.group(:status, dashboard_case(traces)).count
      candidates = by_status.sum { |(status, dashboard), count| dashboard.to_i.zero? && status == TelemetryTrace::STATUS_OK ? count : 0 }
      not_ok = by_status.sum { |(status, dashboard), count| dashboard.to_i.zero? && status != TelemetryTrace::STATUS_OK ? count : 0 }
      dashboard = by_status.sum { |(_status, from_dashboard), count| from_dashboard.to_i.zero? ? 0 : count }

      graded = @results.where(policy_id: policy.id, source: "auto", trace_received_at: lower...@stop).where(trace_received_at: ..cap)
        .group(:status).count
      complete = graded.fetch("complete", 0)

      entry.merge(
        candidates: candidates, graded: complete, pending: graded.values.sum - complete,
        ratio: candidates.positive? ? (complete.to_f / candidates).round(3) : nil,
        excluded: { not_ok: not_ok, dashboard_service: dashboard },
        window: { from: lower.utc.iso8601, to: [ @stop - 1.second, cap ].min.utc.iso8601 }
      )
    end

    # 1 for a trace stored under the dashboard's own service name, else 0.
    # A trace with no service name is not the dashboard's.
    def dashboard_case(traces)
      column = "#{traces.klass.quoted_table_name}.service_name"
      Arel.sql(ActiveRecord::Base.sanitize_sql_array([ "CASE WHEN #{column} = ? THEN 1 ELSE 0 END", AgentExecutionService::SERVICE_NAME ]))
    end

    # What the policy's candidates are, in a sentence naming its latest
    # activation.
    def denominator(policy)
      return "This policy has never been enabled, so none of its agent's traces are counted." if policy.activated_at.nil?

      subject = policy.agent ? agent_label(policy, policy.agent) : "the policy's agent"
      ended = policy.deactivated_at ? " and before it was disabled at #{stamp(policy.deactivated_at)}" : ""
      "Traces of #{subject} received since this policy was last enabled at #{stamp(policy.activated_at)}#{ended}, " \
        "with status OK, not run by the dashboard."
    end

    def agent_label(policy, agent)
      name = agent.reported_agent_class
      action = policy.agent_action.presence || (agent.observed? ? agent.action_name.presence : nil)
      action ? "#{name}.#{action}" : "#{name} (every action)"
    end

    def stamp(time)
      time.utc.strftime("%Y-%m-%d %H:%M:%S UTC")
    end
  end
end
