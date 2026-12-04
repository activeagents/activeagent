# frozen_string_literal: true

module ActiveAgent
  module Evals
    # The outcome of one evaluation run: every scenario × model Result, a summary
    # per model, criterion statistics, the faults grouped with the fix each
    # calls for, and the model that did best. Renders as a hash, JSON,
    # Markdown, or a self-contained HTML page (ReportHtml).
    class Report
      include ReportOverview
      include ReportHtml
      include ReportMarkdown

      # The judge a verdict names when the framework ranked the models by
      # pass rate itself, no judge having been available to rule on them.
      PASS_RATE_JUDGE = "pass rate"

      attr_reader :results, :models, :judge, :judge_label, :instructions, :metadata, :agent_name, :links, :tool_resolver,
                  :pass_thresholds

      # One group's (or the whole report's, with group nil and name "All")
      # pass rate under one model against the bar the suite set for it.
      # `pass_rate` and `min_pass_rate` are 0..1 fractions, so they compare
      # directly and render with Format.percent; an ungated row is always met.
      Gate = Struct.new(:group, :name, :label, :passed, :total, :pass_rate, :min_pass_rate, :gated, keyword_init: true) do
        def met?
          !gated || pass_rate >= min_pass_rate
        end

        def to_h
          super.transform_keys(&:to_s).merge("met" => met?)
        end

        # "Order support · gpt-5-mini: 1/2 (50%) passed, below 100%" — one
        # sentence a failing assertion can print.
        def to_s
          bar =
            if !gated then "not gated"
            elsif met? then "at or above #{Format.percent(min_pass_rate)}"
            else "below #{Format.percent(min_pass_rate)}"
            end
          "#{name} · #{label}: #{Format.passes(passed, total, style: :markdown)} passed, #{bar}"
        end
      end

      # @param tool_resolver [#call, nil] maps a tool name to the MCP server
      #   that provides it — `{ "key", "name", "status" }` with status
      #   "enabled", "available" or "unknown" — or nil; enriches +fix_items+
      # @param agent_name [String, nil] how fix items name the agent
      # @param links [Hash] route templates for fix item actions:
      #   `"mcp"` (`"/mcp/%{key}"`), `"tools"`, `"instructions"`. An action
      #   whose route is absent carries `"path" => nil`.
      # @param verdict [Hash, nil] a verdict already recorded for these
      #   results — `{ "winner", "rationale", "judge" }`. A report rebuilt
      #   from a persisted run renders the pick that run recorded instead of
      #   ranking the results again (and re-asking the judge), so the page
      #   and the dashboard never name two different best models.
      # @param judge_label [String, nil] how to name the judge when no Judge
      #   instance is at hand — a rebuilt run knows only its label.
      # @param judge_usage [Hash, nil] what the judge spent on calls no result
      #   owns — the verdict, authoring criteria — as `{ "calls",
      #   "input_tokens", "output_tokens", "cost", "model", "by_kind",
      #   "source" }`. Each result's own judge calls travel in its replay
      #   metadata (Result#judge_usage); #judge_usage sums the two.
      # @param release [Hash, nil] the release of the agent under evaluation,
      #   `{ "digest", "revision", "label" }`, so the report names the code
      #   it scored: in `to_h["release"]` and as a header chip.
      # @param comparison [Hash, nil] a comparison already recorded for these
      #   results (Comparison#to_h). A report rebuilt from a persisted run
      #   renders the intervals that run recorded instead of resampling them.
      # @param threshold [Float, nil] the score an answer must reach to pass
      #   a criterion; an explicit value wins over the `pass_thresholds` bar,
      #   and without either it is PASS_THRESHOLD
      # @param pass_thresholds [PassThresholds, nil] the bars the suite
      #   declared: its threshold applies when none is given here, #gates
      #   and #passed? read them, and `to_h` carries them with the per-group
      #   summary and the gates.
      # @param scenario_history [Proc, nil] optional lookup used only when
      #   rendering reports with previous runs. Returns a summary and a
      #   comparison keyed by the corresponding Result for each replay.
      def initialize(results:, models:, judge: nil, instructions: nil, threshold: nil, metadata: {},
                     tool_resolver: nil, agent_name: nil, links: {}, verdict: nil, judge_label: nil,
                     judge_usage: nil, release: nil, comparison: nil, pass_thresholds: nil, scenario_history: nil)
        @scenario_history_lookup = scenario_history
        @results = results
        @models = models
        @judge = judge
        @judge_label = judge_label.presence
        @instructions = instructions
        @threshold = threshold || pass_thresholds&.threshold || PASS_THRESHOLD
        @metadata = metadata
        @tool_resolver = tool_resolver
        @agent_name = agent_name.presence || "the agent"
        @links = (links || {}).to_h.stringify_keys
        @recorded_verdict = verdict.is_a?(Hash) ? verdict.to_h.stringify_keys.presence : nil
        @run_judge_usage = judge_usage.is_a?(Hash) ? judge_usage.to_h.stringify_keys.presence : nil
        @release = release.is_a?(Hash) ? release.to_h.stringify_keys.compact.presence : nil
        @recorded_comparison = comparison.is_a?(Hash) ? comparison.to_h.deep_stringify_keys.presence : nil
        @pass_thresholds = pass_thresholds
      end

      # The release of the agent this report scored, `{ "digest",
      # "revision", "label" }`, when the caller named it.
      attr_reader :release

      def comparing?
        @models.size > 1
      end

      # How many times each scenario was replayed under each model: the
      # highest trial number any result carries, 1 for a run with none.
      def trials
        @results.map(&:trial).max || 1
      end

      # Per model, keyed by label: replay count ("scenarios", every trial of
      # every scenario), distinct scenarios ("unique_scenarios"), passes,
      # errors, pass rate over every replay, mean score, latency (mean, and
      # the P50 and P95 by nearest rank, Statistics.percentile), tokens,
      # cost and fault counts. "cost" sums the replays that carried a cost
      # — "priced" of the "scenarios", of which "reported" came from the
      # caller and "estimated" from tokens × a model rate
      # (Result#cost_source) — and is nil when none did.
      # "judge_cost" and "judge_calls" sum what the judge spent on the
      # cohort's results (Result#judge_usage); the judge's cost never joins
      # the agent's.
      def summary_by_model
        @summary_by_model ||= @models.to_h do |spec|
          cohort = @results.select { |result| result.label == spec.label }
          scored = cohort.filter_map(&:score)
          task_scores = cohort.filter_map { |result| result.scores["task_completion"] }
          durations = cohort.filter_map { |result| result.replay.duration_ms }
          costs = cohort.filter_map { |result| result.replay.cost }
          judge_costs = cohort.filter_map { |result| result.judge_usage&.dig("cost") }

          [ spec.label, {
            "provider" => spec.provider,
            "model" => spec.model,
            "scenarios" => cohort.size,
            "unique_scenarios" => cohort.map { |result| result.scenario.key }.uniq.size,
            "passed" => cohort.count(&:passed?),
            "errored" => cohort.count(&:errored?),
            "pass_rate" => cohort.any? ? (cohort.count(&:passed?) * 100.0 / cohort.size).round(1) : 0.0,
            "avg_score" => scored.any? ? (scored.sum / scored.size).round(3) : nil,
            "avg_task_completion" => task_scores.any? ? (task_scores.sum / task_scores.size).round(3) : nil,
            "avg_duration_ms" => durations.any? ? (durations.sum.to_f / durations.size).round : nil,
            "p50_duration_ms" => Statistics.percentile(durations, 50)&.round,
            "p95_duration_ms" => Statistics.percentile(durations, 95)&.round,
            "input_tokens" => cohort.sum { |result| result.replay.input_tokens.to_i },
            "output_tokens" => cohort.sum { |result| result.replay.output_tokens.to_i },
            "cost" => costs.any? ? costs.sum.to_f.round(6) : nil,
            "priced" => costs.size,
            "reported" => cohort.count { |result| result.cost_source == "reported" },
            "estimated" => cohort.count(&:estimated_cost?),
            "judge_cost" => judge_costs.any? ? judge_costs.sum.to_f.round(6) : nil,
            "judge_calls" => cohort.sum { |result| result.judge_usage&.dig("calls").to_i },
            "faults" => cohort.filter_map(&:fault).tally
          } ]
        end
      end

      # Per group key, in run order, then per model under "models" (keyed by
      # label, only the models with a result in the group): scenario count,
      # passes, errors, pass rate as a percent, mean score and fault counts,
      # counted as summary_by_model counts them. "name" is the group's
      # display name, or its key. Scenarios with no group are left out.
      def summary_by_group
        @summary_by_group ||= begin
          grouped = @results.select { |result| result.scenario.group.present? }.group_by { |result| result.scenario.group }
          grouped.to_h do |group, cohort|
            models = @models.filter_map do |spec|
              rows = cohort.select { |result| result.label == spec.label }
              [ spec.label, cohort_summary(rows) ] if rows.any?
            end
            [ group, { "name" => group_name(cohort.first.scenario), "models" => models.to_h } ]
          end
        end
      end

      # One Gate per group and model with results there, in summary_by_group
      # order, then one per model for the whole report (group nil, name
      # "All") over every gated result of that model, ungrouped results
      # included; a model with no gated result has no "All" row. Each row
      # carries the bar `thresholds` sets for its group.
      def gates(thresholds = pass_thresholds || PassThresholds.default)
        rows = summary_by_group.flat_map do |group, summary|
          summary["models"].map do |label, stats|
            gate(group, summary["name"], label, stats["passed"], stats["scenarios"],
                 thresholds.min_pass_rate(group), thresholds.gated?(group))
          end
        end
        gated = @results.select { |result| thresholds.gated?(result.scenario.group) }
        rows + @models.filter_map do |spec|
          cohort = gated.select { |result| result.label == spec.label }
          gate(nil, "All", spec.label, cohort.count(&:passed?), cohort.size, thresholds.min_pass_rate(nil), true) if cohort.any?
        end
      end

      # Whether every gate is met. A report with no gate, because no result
      # reached it (a selection that matched nothing, every scenario left
      # out as production_only), has shown nothing and does not pass.
      def passed?(thresholds = pass_thresholds || PassThresholds.default)
        rows = gates(thresholds)
        rows.any? && rows.all?(&:met?)
      end

      # The results that did not pass — failed and errored — in run order,
      # narrowed to one group when given.
      def failures(group: nil)
        failed = @results.reject(&:passed?)
        group.nil? ? failed : failed.select { |result| result.scenario.group.to_s == group.to_s }
      end

      # Per scenario key, in run order: what every model's answer cost
      # together — the agent's cost summed over the models, the judge's, and
      # the two as "total" — plus the same per model under "models", keyed
      # by label, with each result's "cost_source". "estimated" is true when
      # any part was estimated or any model went unpriced (the sum is then a
      # lower bound), which is what a "~" on the figure means. Derived from
      # the results for a matrix column and a cell line; not part of #to_h.
      def scenario_costs
        @scenario_costs ||= @results.group_by { |result| result.scenario.key }.to_h do |key, cohort|
          costs = cohort.filter_map { |result| result.replay.cost }
          judge_costs = cohort.filter_map { |result| result.judge_usage&.dig("cost") }
          cost = costs.any? ? costs.sum.to_f.round(6) : nil
          judge_cost = judge_costs.any? ? judge_costs.sum.to_f.round(6) : nil
          [ key, {
            "cost" => cost,
            "judge_cost" => judge_cost,
            "total" => cost.nil? && judge_cost.nil? ? nil : (cost.to_f + judge_cost.to_f).round(6),
            "estimated" => cohort.any? { |result| result.estimated_cost? || (result.replay.cost.nil? && costs.any?) } ||
                           cohort.any? { |result| estimated_usage?(result.judge_usage) },
            "models" => cohort.to_h do |result|
              [ result.label, { "cost" => result.replay.cost&.to_f, "judge_cost" => result.judge_usage&.dig("cost")&.to_f,
                                "cost_source" => result.cost_source } ]
            end
          } ]
        end
      end

      # What the judge spent on the whole run: every result's own calls
      # (Result#judge_usage) plus the run-level calls handed to `judge_usage:`
      # — `{ "calls", "input_tokens", "output_tokens", "cost", "model",
      # "by_kind", "estimated", "run" => { "calls", "cost", "by_kind" } }`,
      # where "run" is that run-level part alone and "estimated" says a cost
      # in the sum was worked out from tokens rather than reported. nil when
      # no judge was asked anything.
      def judge_usage
        return @judge_usage if defined?(@judge_usage)

        parts = @results.filter_map(&:judge_usage)
        parts << @run_judge_usage if @run_judge_usage
        return @judge_usage = nil if parts.empty?

        costs = parts.filter_map { |usage| usage["cost"] }
        @unpriced_judge_usage = costs.size < parts.size
        run_detail = if @run_judge_usage&.dig("estimate_cost") == false
          @run_judge_usage.slice("estimate_cost", "input_tokens", "output_tokens", "model")
        else
          {}
        end
        @judge_usage = {
          "calls" => parts.sum { |usage| usage["calls"].to_i },
          "input_tokens" => parts.sum { |usage| usage["input_tokens"].to_i },
          "output_tokens" => parts.sum { |usage| usage["output_tokens"].to_i },
          "cost" => costs.any? ? costs.sum.to_f.round(6) : nil,
          "model" => parts.filter_map { |usage| usage["model"].presence }.first,
          "by_kind" => usage_by_kind(parts),
          "estimated" => parts.any? { |usage| estimated_usage?(usage) },
          "run" => @run_judge_usage && {
            "calls" => @run_judge_usage["calls"].to_i,
            "cost" => @run_judge_usage["cost"]&.to_f,
            "by_kind" => usage_by_kind([ @run_judge_usage ])
          }.merge(run_detail)
        }.compact
      end

      # The run's spend: the agent's cost over every result (nil when none
      # was priced), the judge's (nil without a judge), their "total", and
      # whether any of it is an estimate — the "~" of the cost tile and the
      # footer. "priced" and "unpriced" count the results either way.
      def run_costs
        @run_costs ||= begin
          costs = @results.filter_map { |result| result.replay.cost }
          agent = costs.any? ? costs.sum.to_f.round(6) : nil
          judge = judge_usage&.dig("cost")
          {
            "cost" => agent,
            "judge_cost" => judge,
            "total" => agent.nil? && judge.nil? ? nil : (agent.to_f + judge.to_f).round(6),
            "estimated" => @results.any?(&:estimated_cost?) || (costs.any? && costs.size < @results.size) ||
                           judge_usage&.dig("estimated") == true,
            "priced" => costs.size,
            "unpriced" => @results.size - costs.size
          }
        end
      end

      # Per criterion key: `{ "score", "min", "max", "passed", "total" }` over
      # every result, or a map of model label => those stats when comparing
      # models. A criterion nothing could score is `{ "skipped" => true }`.
      def criterion_scores
        @criterion_scores ||= criterion_keys.to_h do |key|
          stats =
            if comparing?
              @models.to_h do |spec|
                [ spec.label, stats_for(@results.select { |result| result.label == spec.label }.map { |result| result.scores[key] }) ]
              end
            else
              stats_for(@results.map { |result| result.scores[key] })
            end
          [ key, stats ]
        end
      end

      # Faults across scenarios and models, most frequent first, each with the
      # scenarios it hit and the fix it calls for.
      def recommendations
        @recommendations ||= @results.select(&:fault).group_by(&:fault).map do |fault, faulted|
          {
            "fault" => fault,
            "count" => faulted.size,
            "scenario_keys" => faulted.map { |result| result.scenario.key }.uniq,
            "models" => faulted.map(&:label).uniq,
            "recommendation" => faulted.filter_map(&:recommendation).tally.max_by(&:last)&.first,
            "suggested_tools" => faulted.filter_map(&:suggested_tool).uniq
          }
        end.sort_by { |entry| -entry["count"] }
      end

      # What to fix: one item per fault, in +recommendations+ order, plus one
      # per distinct instruction change the judge proposed. Each item names
      # the tools involved — the missing tools a scenario expected, the tools
      # that errored, or the tools the judge suggested — the MCP server that
      # provides them when +tool_resolver+ knows it, and the dashboard action
      # that addresses it when +links+ carry the route:
      #
      #   { "kind" => "fault" | "instruction", "fault" => "expected_tool_not_called", "count" => 3,
      #     "scenario_keys" => [...], "models" => [...], "recommendation" => "...", "quote" => nil,
      #     "tools_label" => "missing tools", "tools" => [ { "name", "note", "server" } ],
      #     "server" => { "key", "name", "status" } | nil, "note" => "..." | nil,
      #     "action" => { "label", "hint", "path" } | nil }
      def fix_items
        @fix_items ||= fault_fix_items + instruction_fix_items
      end

      # The best model when comparing: the verdict the run recorded when one
      # was handed in, else highest pass rate, then mean score, then lowest
      # cost per priced scenario (a model with no cost estimate ranks after
      # one with), with the judge's rationale when one is available. The
      # judge's own spend is no part of the ranking: it measures the
      # evaluation, not the model. `{ "winner", "rationale", "judge" }`, or
      # nil for a single model.
      def verdict
        return @recorded_verdict if @recorded_verdict
        return nil unless comparing?

        @verdict ||= begin
          ranked = summary_by_model.sort_by do |_label, stats|
            [ -stats["pass_rate"].to_f, -stats["avg_score"].to_f, cost_per_priced(stats) || Float::INFINITY ]
          end
          winner, stats = ranked.first
          if stats["cost"]
            cost = " at #{Format.money(stats['cost'], estimated: estimated_cost?(stats))}"
            cost += " (estimated)" if estimated_cost?(stats)
          end
          rationale = "Passed #{stats['passed']} of #{counted_scenarios(stats)}" \
            " (#{Format.percent(stats['scenarios'].to_i.positive? ? stats['passed'].to_f / stats['scenarios'] : nil)})" \
            "#{" with a mean score of #{Format.score(stats['avg_score'])}" if stats['avg_score']}#{cost}."
          judged = @judge&.verdict(summary_by_model, instructions: @instructions)

          {
            "winner" => judged&.dig("winner").presence || winner,
            "rationale" => judged&.dig("rationale").presence || rationale,
            "judge" => judged ? @judge.label : PASS_RATE_JUDGE
          }
        end
      end

      def winner
        verdict&.dig("winner")
      end

      # Whether the gap between the models is real (Comparison#to_h): each
      # model's pass rate with its interval, every pair's difference with
      # its interval and whether it is decisive, and the conclusion. The
      # comparison recorded for these results when one was handed in. nil
      # for a single model.
      def comparison
        return nil unless comparing?

        @comparison ||= @recorded_comparison || Comparison.new(results: @results, models: @models).to_h
      end

      # Adds "judge_usage" and "release" only when there is one to add,
      # "comparison" only when comparing models, "trials" only when a scenario
      # was replayed more than once, and "pass_thresholds" with the per-group
      # summary ("groups") and the "gates" only when the suite declared its
      # bars, so a single-model, single-trial report built the way it always
      # was serializes exactly as before.
      def to_h
        {
          "models" => summary_by_model,
          "trials" => (trials if trials > 1),
          "criteria" => criterion_scores,
          "recommendations" => recommendations,
          "verdict" => verdict,
          "comparison" => comparison,
          "pass_thresholds" => pass_thresholds&.to_h&.merge("threshold" => @threshold),
          "groups" => (summary_by_group if pass_thresholds),
          "gates" => (gates.map(&:to_h) if pass_thresholds),
          "judge" => @judge_label || @judge&.label,
          "judge_usage" => judge_usage,
          "release" => release,
          "metadata" => @metadata.presence,
          "results" => serialized_results
        }.compact
      end

      def to_json(*args)
        JSON.pretty_generate(to_h, *args)
      end

      private

      # Each result's hash; a single-trial report leaves out every "trial",
      # so it is the JSON an earlier gem wrote and a re-delivery of it under
      # the same run_id matches the stored digest.
      def serialized_results
        hashes = @results.map(&:to_h)
        trials > 1 ? hashes : hashes.map { |hash| hash.except("trial") }
      end

      def unpriced_judge_usage?
        judge_usage && @unpriced_judge_usage
      end

      def incomplete_run_cost?
        run_costs["unpriced"].positive? || unpriced_judge_usage?
      end

      # Whether a model summary's cost is an estimate — any replay priced
      # from tokens, or some replay unpriced, which leaves the sum a lower
      # bound — and so reads with a "~".
      def estimated_cost?(stats)
        stats["estimated"].to_i.positive? || (stats["cost"] && stats["priced"].to_i < stats["scenarios"].to_i)
      end

      # A judge usage whose cost was worked out rather than reported: metered
      # or priced from traces by the caller. One with no source is the
      # caller's own figure.
      def estimated_usage?(usage)
        return false unless usage.is_a?(Hash)

        return false if usage["estimate_cost"] == false
        return usage["estimated"] if usage.key?("estimated")
        return usage[:estimated] if usage.key?(:estimated)

        source = (usage["source"] || usage[:source]).to_s
        source.present? && source != "reported"
      end

      def usage_by_kind(parts)
        parts.each_with_object({}) do |usage, tally|
          (usage["by_kind"] || {}).each { |kind, count| tally[kind.to_s] = tally.fetch(kind.to_s, 0) + count.to_i }
        end
      end

      # A model's cost per priced replay, nil when none was priced.
      def cost_per_priced(stats)
        priced = stats["priced"].to_i
        stats["cost"].to_f / priced if stats["cost"] && priced.positive?
      end

      # The denominator a verdict names: "6 scenarios", or "18 replays of 6
      # scenarios" when the model replayed each more than once.
      def counted_scenarios(stats)
        replays = stats["scenarios"].to_i
        unique = stats["unique_scenarios"].to_i
        replays > unique ? "#{replays} replays of #{unique} scenarios" : "#{replays} scenarios"
      end

      def criterion_keys
        @results.flat_map { |result| result.scores.keys }.uniq
      end

      # One model's counts over the results of a group, the way
      # summary_by_model counts a model's whole cohort.
      def cohort_summary(cohort)
        scored = cohort.filter_map(&:score)
        {
          "scenarios" => cohort.size,
          "passed" => cohort.count(&:passed?),
          "errored" => cohort.count(&:errored?),
          "pass_rate" => cohort.any? ? (cohort.count(&:passed?) * 100.0 / cohort.size).round(1) : 0.0,
          "avg_score" => scored.any? ? (scored.sum / scored.size).round(3) : nil,
          "faults" => cohort.filter_map(&:fault).tally
        }
      end

      def gate(group, name, label, passed, total, min_pass_rate, gated)
        Gate.new(group: group, name: name, label: label, passed: passed, total: total,
                 pass_rate: passed.to_f / total, min_pass_rate: min_pass_rate, gated: gated)
      end

      def stats_for(values)
        scored = values.compact
        return { "skipped" => true, "reason" => "No scorable answers" } if scored.empty?

        {
          "score" => (scored.sum / scored.size).round(3),
          "min" => scored.min.round(3),
          "max" => scored.max.round(3),
          "passed" => scored.count { |value| value >= @threshold },
          "total" => scored.size
        }
      end

      # --- fix items ---------------------------------------------------------

      def fault_fix_items
        by_fault = @results.select(&:fault).group_by(&:fault)
        recommendations.map do |entry|
          faulted = by_fault[entry["fault"]]
          tools_label, tools = fix_tools(entry["fault"], faulted)
          server = tools_label == "missing tools" ? shared_server(tools) : nil

          {
            "kind" => "fault",
            "fault" => entry["fault"],
            "count" => entry["count"],
            "scenario_keys" => entry["scenario_keys"],
            "models" => entry["models"],
            "recommendation" => fix_recommendation(entry, faulted, tools),
            "quote" => nil,
            "tools_label" => tools.any? ? tools_label : nil,
            "tools" => tools,
            "server" => server,
            "note" => fix_note(entry["fault"], faulted, tools),
            "action" => fix_action(tools_label, tools, server)
          }
        end
      end

      def instruction_fix_items
        @results.select { |result| result.diagnosis&.dig("judge", "instruction_change").present? }
                .group_by { |result| result.diagnosis.dig("judge", "instruction_change").to_s.strip }
                .map do |sentence, cohort|
          {
            "kind" => "instruction",
            "fault" => "instruction change",
            "count" => cohort.size,
            "scenario_keys" => cohort.map { |result| result.scenario.key }.uniq,
            "models" => cohort.map(&:label).uniq,
            # The judge writes one recommendation per result and Runner#refine!
            # puts it on the diagnosis, so it is already the text of the fault
            # card built from the same result: the quote is what this card adds.
            "recommendation" => nil,
            "quote" => sentence,
            "tools_label" => nil,
            "tools" => [],
            "server" => nil,
            "note" => nil,
            "action" => fix_action_for("Add to instructions", "Agent -> Instructions", link("instructions"))
          }
        end
      end

      # The fix the card asks for: the fault's most frequent recommendation,
      # except on an `expected_tool_not_called` card that names missing tools.
      # That card speaks for the scenarios whose tool was unavailable, so its
      # text comes from those alone — the most frequent recommendation may be
      # a scenario whose tool was there all along (a tie is won by whichever
      # was seen first), whose wording contradicts the card's own tools,
      # server and "Enable …" button. That exception keeps its say in +note+.
      def fix_recommendation(entry, faulted, tools)
        return entry["recommendation"] unless entry["fault"] == "expected_tool_not_called" && tools.any?

        blocked = faulted.select { |result| unavailable_tools(result).any? }
        blocked.filter_map(&:recommendation).tally.max_by(&:last)&.first || entry["recommendation"]
      end

      # [label, tools] for a fault: the tools the scenarios expected but the
      # agent could not call, the tools that errored, or the tools the judge
      # suggested — deduplicated by name.
      def fix_tools(fault, faulted)
        case fault
        when "expected_tool_not_called"
          [ "missing tools", faulted.flat_map { |result| unavailable_tools(result) }.uniq.map { |name| tool_entry(name) } ]
        when "missing_capability"
          names = suggested_tool_names(faulted) + faulted.flat_map { |result| unavailable_tools(result) }
          [ "suggested tools", names.uniq.map { |name| tool_entry(name) } ]
        when "tool_error"
          failed = faulted.flat_map { |result| result.replay.failed_tool_calls }.uniq { |call| call["name"].to_s }
          [ "failing tools", failed.map { |call| tool_entry(call["name"], note: call["detail"].to_s.truncate(60).presence) } ]
        else
          [ "suggested tools", suggested_tool_names(faulted).uniq.map { |name| tool_entry(name) } ]
        end
      end

      def suggested_tool_names(faulted)
        faulted.filter_map { |result| result.suggested_tool&.dig("name").presence }
      end

      # Tools the scenario expects that the agent could not call: what the
      # diagnosis recorded as unavailable or, for a diagnosis without that
      # evidence, the expected tools outside its toolset (or, failing that,
      # the ones it did not call).
      def unavailable_tools(result)
        evidence = result.diagnosis&.dig("evidence") || {}
        return Array(evidence["unavailable"]).map(&:to_s) if evidence.key?("unavailable")
        return result.scenario.expected_tools - Array(evidence["tools_available"]).map(&:to_s) if evidence.key?("tools_available")

        result.scenario.expected_tools - result.replay.tool_names
      end

      def tool_entry(name, note: nil)
        server = resolve_tool(name.to_s)
        { "name" => name.to_s, "note" => note || server&.dig("name"), "server" => server }
      end

      def resolve_tool(name)
        return nil unless @tool_resolver

        @resolved_tools ||= {}
        return @resolved_tools[name] if @resolved_tools.key?(name)

        resolved = @tool_resolver.call(name)
        @resolved_tools[name] =
          if resolved
            server = resolved.to_h.stringify_keys
            { "key" => server["key"].to_s, "name" => server["name"].presence || server["key"].to_s,
              "status" => server["status"].presence || "unknown" }
          end
      end

      # The one server every tool resolves to, or nil when they differ or any
      # is unknown.
      def shared_server(tools)
        servers = tools.map { |tool| tool["server"] }
        return nil if servers.empty? || servers.any?(&:nil?)

        servers.uniq { |server| server["key"] }.size == 1 ? servers.first : nil
      end

      # For missing tools, the scenarios whose expected tool was available
      # but went uncalled — the fix for those is instructions, not enabling
      # a server.
      def fix_note(fault, faulted, tools)
        return nil unless fault == "expected_tool_not_called" && tools.any?

        exceptions = faulted.select { |result| unavailable_tools(result).empty? }
        return nil if exceptions.empty?

        exceptions.map { |result| "#{result.scenario.key} is the exception: #{result.summary} #{result.recommendation}".strip }.uniq.join(" ")
      end

      def fix_action(tools_label, tools, server)
        return nil if tools.empty?

        case tools_label
        when "missing tools"
          if server && server["status"] != "enabled"
            fix_action_for("Enable #{server['name']} for #{@agent_name}", "MCP Services ->", link("mcp", key: server["key"]))
          else
            fix_action_for("Open tools", "Tools ->", link("tools"))
          end
        when "failing tools"
          fix_action_for("Open failing tools", "Tools ->", link("tools"))
        else
          fix_action_for("Open suggested tools", "Tools ->", link("tools"))
        end
      end

      def fix_action_for(label, hint, path)
        { "label" => label, "hint" => hint, "path" => path }
      end

      # The route template for `name` with `%{key}`-style values filled in,
      # or nil when the caller gave none.
      def link(name, **values)
        template = @links[name].to_s.presence
        return template if template.nil? || values.empty?

        format(template, **values)
      rescue KeyError, ArgumentError
        template
      end

      # --- Markdown ----------------------------------------------------------

      # The per-model table. Cost / 1,000 puts every model on one
      # denominator however many of its scenarios ran. A Judge column joins
      # it when a judge spent anything, so the agent's cost and the
      # evaluation's stay two numbers.
      def summary_table
        judged = judge_usage.present?
        columns = [ "Model", "Passed", "Mean score", "Mean latency", "Median / P95", "Tokens in/out", "Cost", "Cost / 1,000", ("Judge" if judged), "Faults" ].compact
        header = [ "| #{columns.join(' | ')} |", "|#{columns.map { '---' }.join('|')}|" ]
        rows = summary_by_model.map do |label, stats|
          faults = stats["faults"].map { |fault, count| "#{fault.tr('_', ' ')} ×#{count}" }.join(", ")
          latency = stats["avg_duration_ms"] ? "#{stats['avg_duration_ms']} ms" : "—"
          percentiles = stats["p50_duration_ms"] ? "#{stats['p50_duration_ms']} / #{stats['p95_duration_ms']} ms" : "—"
          cells = [
            cell("`#{label}`"),
            Format.passes(stats["passed"], stats["scenarios"], style: :markdown),
            Format.score(stats["avg_score"]),
            latency,
            percentiles,
            "#{stats['input_tokens']}/#{stats['output_tokens']}",
            Format.money(stats["cost"], estimated: estimated_cost?(stats)),
            per_thousand_cell(stats),
            (judge_cell(stats) if judged),
            cell(faults.presence || "—")
          ].compact
          "| #{cells.join(' | ')} |"
        end
        header + rows
      end

      # "$3.6300": what 1,000 scenario runs cost at the model's mean cost
      # per priced replay, marked "~" when that mean is estimated or covers
      # only some of the replays. "—" when none was priced.
      def per_thousand_cell(stats)
        per = cost_per_priced(stats)
        per ? Format.money(per * 1_000, estimated: estimated_cost?(stats)) : "—"
      end

      # "~$0.0030 (3 calls)" for a model's judge spend, "—" when the judge
      # was not asked about its results.
      def judge_cell(stats)
        return "—" if stats["judge_cost"].nil? && stats["judge_calls"].to_i.zero?

        money = Format.money(stats["judge_cost"], estimated: judge_usage&.dig("estimated") == true)
        "#{money} (#{stats['judge_calls'].to_i} call#{'s' unless stats['judge_calls'].to_i == 1})"
      end

      # "**Total: ~$0.0412** (agent ~$0.0397 · judge ~$0.0015)" under the
      # table, with the legend for "~" when any figure carries it. Nothing
      # for a run with no cost on either side.
      def total_lines
        costs = run_costs
        return [] if costs["total"].nil?

        parts = [ "agent #{Format.money(costs['cost'], estimated: costs['estimated'])}" ]
        parts << "judge #{Format.money(costs['judge_cost'], estimated: judge_usage&.dig('estimated') == true)}" if judge_usage
        label = incomplete_run_cost? ? "Known total" : "Total"
        lines = [ "**#{label}: #{Format.money(costs['total'], estimated: costs['estimated'])}** (#{parts.join(' · ')})" ]
        lines << "_#{Format::LEGEND}_" if costs["estimated"]
        lines << ""
      end

      # Each model's pass rate with its interval, best first, then every
      # pair's difference with its interval, the conclusion, and how the
      # intervals were computed. Nothing for a single model.
      def comparison_lines
        return [] unless comparison

        method = comparison["method"]
        confidence = "#{(method['confidence'].to_f * 100).round}% CI"
        lines = [ "## Comparison", "", "| Model | Pass rate | #{confidence} | Scenarios |", "|---|---|---|---|" ]
        comparison["ranking"].each do |label|
          stats = comparison["models"][label]
          lines << "| #{cell("`#{label}`")} | #{rate_text(stats['pass_rate'])} | #{interval_text(stats['interval'])} | #{stats['scenarios']} |"
        end
        lines += [ "", "| Pair | Difference | #{confidence} | Shared scenarios | Decisive |", "|---|---|---|---|---|" ]
        comparison["pairs"].each do |pair|
          a, b = pair["models"]
          difference = pair["difference"] ? format("%+.1f points", pair["difference"]) : "—"
          lines << "| #{cell("`#{a}` vs `#{b}`")} | #{difference} | #{interval_text(pair['interval'])} | #{pair['scenarios']} | #{pair['decisive'] ? 'yes' : 'no'} |"
        end
        lines += [ "", comparison["conclusion"].to_s, "",
                   "_#{confidence} from #{Format.delimited(method['resamples'])} resamples of whole scenarios (seed #{method['seed']})._", "" ]
      end

      def rate_text(rate)
        rate ? "#{rate}%" : "—"
      end

      # "73.8 to 95.2", or "—" when there were too few scenarios.
      def interval_text(interval)
        interval ? "#{interval.first} to #{interval.last}" : "—"
      end

      # The scenario matrix, with a trailing Cost column: what the scenario
      # cost across every model, and in brackets what the judge spent on it.
      def matrix_table
        labels = @models.map(&:label)
        header = [ "| Scenario | #{labels.map { |label| cell("`#{label}`") }.join(' | ')} | Cost |", "|---|#{labels.map { '---' }.join('|')}|---|" ]
        rows = @results.group_by { |result| result.scenario.key }.map do |key, cohort|
          cells = labels.map do |label|
            mine = cohort.select { |candidate| candidate.label == label }.sort_by(&:trial)
            mine.empty? ? "—" : cell(matrix_cell_text(mine))
          end
          "| #{cell("`#{key}` #{cohort.first.scenario.prompt.truncate(70)}")} | #{cells.join(' | ')} | #{scenario_cost_cell(key)} |"
        end
        header + rows
      end

      # "✅ 100%" or "❌ 50% missing capability" for one result; for a
      # scenario replayed more than once, every trial's mark run together
      # ("✅✅❌"), the mean of the trials' scores, and the fault seen most
      # often among them (a tie goes to the first seen).
      def matrix_cell_text(results)
        marks = results.map { |result| status_mark(result) }.join
        scored = results.filter_map(&:score)
        fault = results.filter_map(&:fault).tally.max_by(&:last)&.first
        [ marks, (Format.score(scored.sum.fdiv(scored.size)) if scored.any?), fault&.tr("_", " ") ].compact.join(" ")
      end

      # "~$0.0243 (judge ~$0.0015)" for a scenario's total across models.
      def scenario_cost_cell(key)
        costs = scenario_costs[key] || {}
        text = Format.money(costs["cost"], estimated: costs["estimated"])
        text += " (judge #{Format.money(costs['judge_cost'], estimated: costs['estimated'])})" if costs["judge_cost"]
        text
      end

      # A prompt may contain " | " (ScenarioParser keeps it), and an answer
      # or a label a line break, either of which would otherwise break the
      # table row.
      def cell(text)
        text.to_s.gsub(/\s*\r?\n\s*/, " ").gsub("|") { "\\|" }
      end

      # "~$0.0243 · judge ~$0.0015": what one answer cost, and what judging
      # it cost.
      def answer_cost(result)
        text = result.replay.cost.nil? ? "Unpriced" : Format.money(result.replay.cost, estimated: result.estimated_cost?)
        if (usage = result.judge_usage)
          judge = usage["cost"].nil? ? "unpriced" : Format.money(usage["cost"], estimated: estimated_usage?(usage))
          text = "#{text} · judge #{judge}"
        end
        text
      end
    end
  end
end
