# frozen_string_literal: true

module ActionAgent
  # Per-agent scorecard stats for the dashboard's agent cards, computed with
  # grouped queries (no per-agent N+1) over two sources:
  #
  # * agent_runs — executions the platform itself ran, and
  # * active_agent_telemetry_traces — executions reported by an SDK in the
  #   customer's own app, attributed to an Agent by AgentRegistrar.
  #
  # Agents discovered by observation (status: :observed) only ever have the
  # second kind, so a runs-only scorecard reported 0 for every tile while the
  # Traces view showed real traffic.
  #
  # A platform run writes BOTH an AgentRun and a trace sharing a trace_id, so
  # traces are counted only when no AgentRun claims the same trace_id —
  # otherwise every platform execution would count twice.
  class AgentScorecard
    WINDOW = 30.days

    # @param agents [Enumerable<Agent>]
    # @return [Hash{Integer => Hash}] agent_id => stats
    def self.for_agents(agents, traces: ActionAgent.trace_model.all)
      ids = agents.map(&:id)
      return {} if ids.empty?

      window_start = WINDOW.ago
      windowed = AgentRun.where(agent_id: ids, created_at: window_start..)

      run_counts = windowed.group(:agent_id).count
      outcomes = windowed.where(status: %i[complete failed]).group(:agent_id, :status).count
      durations = windowed.group(:agent_id).pluck(:agent_id, Arel.sql("SUM(duration_ms)"), Arel.sql("COUNT(duration_ms)"))
        .to_h { |id, sum, count| [ id, [ sum.to_f, count ] ] }
      token_sums = windowed.group(:agent_id).sum("COALESCE(total_tokens, 0)")
      last_runs = AgentRun.where(agent_id: ids).group(:agent_id).maximum(:created_at)
      evals = evaluation_tiles(ids)

      unclaimed = AgentExecutions.unclaimed_traces(ids).merge(traces)
      windowed_traces = unclaimed.where(timestamp: window_start..)
      trace_stats = telemetry_stats(windowed_traces)
      trace_last = unclaimed.group(:agent_id).maximum(:timestamp)
      costs = estimated_costs(ids, windowed, windowed_traces)

      ids.index_with do |id|
        runs = run_counts[id].to_i
        stats = trace_stats[id] || {}
        traced = stats[:count].to_i
        total = runs + traced
        completed = outcomes.fetch([ id, "complete" ], 0)
        failed = outcomes.fetch([ id, "failed" ], 0)
        succeeded = completed + stats[:ok].to_i
        duration_sum, duration_count = durations.fetch(id, [ 0, 0 ])
        measured = duration_count + stats[:duration_count].to_i
        eval_tile = evals[id] || {}

        {
          window_days: (WINDOW / 1.day).to_i,
          runs: total,
          # Which sources contributed, so the UI can say where numbers came from.
          run_sources: run_sources(runs, traced),
          success_rate: total.positive? ? (succeeded * 100.0 / total).round(1) : nil,
          run_errors: failed + stats[:errors].to_i,
          settled_runs: completed + failed + traced,
          avg_duration_ms: measured.positive? ? ((duration_sum + stats[:duration_sum].to_f) / measured).round : nil,
          tokens: token_sums[id].to_i + stats[:tokens].to_i,
          cost: costs[id],
          # The evaluation tile: the pass rate pooled over the headline runs
          # of the agent's evaluations that stand against its current version.
          eval_score: eval_tile[:score],
          eval_samples_passed: eval_tile[:passed],
          eval_samples_evaluated: eval_tile[:evaluated],
          eval_runs: eval_tile[:runs],
          eval_not_counted: eval_tile[:not_counted],
          eval_last_run_at: eval_tile[:latest_at]&.iso8601,
          eval_not_counted_last_run_at: eval_tile[:not_counted_latest_at]&.iso8601,
          last_run_at: [ last_runs[id], trace_last[id] ].compact.max&.iso8601
        }
      end
    end

    # Count, success, latency and tokens for SDK-reported executions, in one
    # grouped query. The success count uses SUM(CASE ...) rather than the
    # tidier COUNT(*) FILTER so the same statement runs on SQLite and MySQL.
    def self.telemetry_stats(windowed_traces)
      traces = ActionAgent.trace_model.table_name

      rows = windowed_traces
        .group("#{traces}.agent_id")
        .pluck(
          Arel.sql("#{traces}.agent_id"),
          Arel.sql("COUNT(*)"),
          Arel.sql("SUM(CASE WHEN #{traces}.status <> 'ERROR' THEN 1 ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN #{traces}.status = 'ERROR' THEN 1 ELSE 0 END)"),
          Arel.sql("SUM(#{traces}.total_duration_ms)"),
          Arel.sql("COUNT(#{traces}.total_duration_ms)"),
          Arel.sql(
            "SUM(COALESCE(total_input_tokens, 0) + COALESCE(total_output_tokens, 0) + " \
            "COALESCE(total_thinking_tokens, 0))"
          )
        )

      rows.to_h do |agent_id, count, ok, errors, duration_sum, duration_count, tokens|
        [ agent_id, { count: count, ok: ok.to_i, errors: errors, duration_sum: duration_sum, duration_count: duration_count, tokens: tokens } ]
      end
    end
    private_class_method :telemetry_stats

    # Estimated USD spend per agent over the window, across both sources.
    # Rates are per model (ModelPricing), so the token columns are plucked
    # alongside the model rather than summed in SQL — two queries, no payload
    # loading: the trace's model lives in the spans jsonb and is extracted
    # there, the run's in output_metadata.
    def self.estimated_costs(agent_ids, windowed_runs, windowed_traces)
      costs = Hash.new(0.0)
      priced = Set.new

      run_models(windowed_runs).each do |agent_id, model, provider, input, output|
        cost = ModelPricing.estimate(model: model, provider: provider, input_tokens: input, output_tokens: output)
        next unless cost

        costs[agent_id] += cost
        priced << agent_id
      end

      trace_models(windowed_traces).each do |agent_id, model, provider, input, output|
        cost = ModelPricing.estimate(model: model, provider: provider, input_tokens: input, output_tokens: output)
        next unless cost

        costs[agent_id] += cost
        priced << agent_id
      end

      # nil, not 0.0, for agents with nothing to price — the card shows "—"
      # rather than claiming a real $0.00 spend.
      agent_ids.index_with { |id| priced.include?(id) ? costs[id].round(4) : nil }
    end
    private_class_method :estimated_costs

    # [agent_id, model, provider, input_tokens, output_tokens] per run. The
    # model and the provider live in the output_metadata JSON, which only
    # PostgreSQL can reach from SQL; elsewhere the column is read back in
    # Ruby.
    def self.run_models(runs)
      if AgentRun.postgres?
        runs.pluck(:agent_id, Arel.sql("output_metadata ->> 'model'"), Arel.sql("output_metadata ->> 'provider'"),
                   :input_tokens, :output_tokens)
      else
        runs.pluck(:agent_id, :output_metadata, :input_tokens, :output_tokens).map do |agent_id, metadata, input, output|
          metadata = {} unless metadata.is_a?(Hash)
          [ agent_id, metadata["model"], metadata["provider"], input, output ]
        end
      end
    end
    private_class_method :run_models

    # The same, for reported traces: the model and provider are on the
    # first llm span.
    def self.trace_models(traces)
      table = ActionAgent.trace_model.table_name

      ActionAgent.trace_model.pluck_with_llm_model_and_provider(
        traces, Arel.sql("#{table}.agent_id"), :total_input_tokens, :total_output_tokens
      ).map { |model, provider, agent_id, input, output| [ agent_id, model, provider, input, output ] }
    end
    private_class_method :trace_models

    def self.run_sources(runs, traced)
      sources = []
      sources << "platform" if runs.positive?
      sources << "telemetry" if traced.positive?
      sources
    end
    private_class_method :run_sources

    # The evaluation tile per agent: passes pooled over the headline runs
    # (newest complete run) of its evaluations that are current against the
    # agent's version or unrecorded, as the Evaluations page pools them —
    # never a stale suite last run against older code, nor an archived one
    # — so the tile is the pass rate of the agent as it is now, not a mean
    # of criterion scores over whatever ran last.
    #
    #   { agent_id => { score:, passed:, evaluated:, runs:, not_counted:,
    #                   latest_at:, not_counted_latest_at: } }
    #
    # `score` is the pooled pass rate 0..1 (nil with nothing to count),
    # `runs` the headline runs pooled and `not_counted` the evaluations
    # left out as stale or archived. The run per evaluation is the one
    # Evaluation#headline_run picks: the latest created_at, then the highest
    # id. The highest id alone is not enough, since an imported report keeps
    # its finish time as created_at and can arrive after a newer run. The
    # latest time is found first and the runs at that time fetched by it,
    # which runs the same on every database.
    def self.evaluation_tiles(agent_ids)
      evaluations = Evaluation.where(agent_id: agent_ids).includes(:agent).to_a
      return {} if evaluations.empty?

      complete = EvaluationRun.complete.where(evaluation_id: evaluations.map(&:id))
      latest = complete.group(:evaluation_id).maximum(:created_at)
      runs = complete.where(created_at: latest.values.uniq).includes(:agent_version).to_a
        .select { |run| run.created_at == latest[run.evaluation_id] }
        .group_by(&:evaluation_id).transform_values { |tied| tied.max_by(&:id) }
      EvaluationStanding.preload(evaluations)

      evaluations.group_by(&:agent_id).to_h do |agent_id, mine|
        tile = { score: nil, passed: 0, evaluated: 0, runs: 0, not_counted: 0 }
        mine.each do |evaluation|
          run = runs[evaluation.id]
          next unless run

          unless evaluation.standing_info.with_headline(run).counted?
            tile[:not_counted] += 1
            # A result left out of the pass rate still happened: the card
            # says when, instead of reading as an agent never evaluated.
            tile[:not_counted_latest_at] = [ tile[:not_counted_latest_at], run.completed_at || run.created_at ].compact.max
            next
          end

          tile[:runs] += 1
          tile[:latest_at] = [ tile[:latest_at], run.completed_at || run.created_at ].compact.max
          tile[:passed] += run.samples_passed.to_i
          tile[:evaluated] += run.samples_evaluated.to_i
        end
        tile[:score] = (tile[:passed].to_f / tile[:evaluated]).round(3) if tile[:evaluated].positive?
        [ agent_id, tile ]
      end
    end
    private_class_method :evaluation_tiles
  end
end
