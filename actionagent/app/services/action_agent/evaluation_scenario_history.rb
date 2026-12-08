# frozen_string_literal: true

module ActionAgent
  # Compare each replay with the same model and trial in the last completed
  # run that included its scenario. A targeted rerun may skip many scenarios.
  # A run that verified a fix is never the baseline: it replayed against a
  # sandbox holding a change the application may not have.
  class EvaluationScenarioHistory
    def initialize(run, results)
      @run = run
      @results = results.to_a
    end

    def to_h
      history = previous_results
      previous = history.index_by(&:evaluation_scenario_id)
      previous_trials = history.group_by { |row| replay_key(row) }
      current = @results.group_by { |result| replay_key(result) }
      comparisons = @results.to_h do |result|
        key = replay_key(result)
        [ result.id, comparison(result, previous[result.evaluation_scenario_id], previous_trials.fetch(key, []), current.fetch(key).size) ]
      end
      matched = comparisons.values.select { |row| row.key?(:previous_status) }
      {
        results: comparisons,
        summary: {
          total: @results.size, matched: matched.size,
          improved: matched.count { |row| row[:kind] == "improved" },
          regressed: matched.count { |row| row[:kind] == "regressed" },
          previous_passed: matched.count { |row| row[:previous_status] == "passed" },
          current_passed: matched.count { |row| row[:current_status] == "passed" },
          # Which runs the matched replays were measured against. A targeted
          # rerun leaves the scenarios it skipped with an older baseline, so
          # the run before this one is not always the run it is compared with.
          baselines: matched.group_by { |row| row[:baseline_run_id] }
            .map { |id, rows| { run_id: id, number: rows.first[:baseline_number], replays: rows.size } }
            .sort_by { |baseline| -baseline[:number] }
        }
      }
    end

    private

    # Rank run IDs without loading historical transcripts or every trial.
    # A shared rank retains all models and trials from the same prior run.
    def previous_results
      return [] if @results.empty?

      runs = EvaluationRun.arel_table
      earlier = runs[:created_at].lt(@run.created_at).or(runs[:created_at].eq(@run.created_at).and(runs[:id].lt(@run.id)))
      run_table = EvaluationRun.quoted_table_name
      result_table = EvaluationScenarioResult.quoted_table_name
      rank = "DENSE_RANK() OVER (PARTITION BY #{result_table}.evaluation_scenario_id ORDER BY #{run_table}.created_at DESC, #{run_table}.id DESC)"
      verifications = CodeSession.where.not(verification_run_id: nil).select(:verification_run_id)
      candidates = @run.evaluation.evaluation_runs.complete.where(earlier).where.not(id: verifications)
      ranked = EvaluationScenarioResult.joins(:evaluation_run).merge(candidates)
        .where(evaluation_scenario_id: @results.map(&:evaluation_scenario_id).uniq)
        .select("#{result_table}.id, #{rank} AS recency")
      ids = EvaluationScenarioResult.from(ranked, :prior_results).where("prior_results.recency = 1").select("prior_results.id")
      EvaluationScenarioResult.where(id: ids).select(:id, :evaluation_run_id, :evaluation_scenario_id, :provider, :model, :diagnosis, :status, :score)
        .includes(:evaluation_run)
    end

    def replay_key(result)
      [ result.evaluation_scenario_id, result.provider, result.model, result.trial ]
    end

    def comparison(result, baseline, matches, current_count)
      return { kind: "first_seen" } unless baseline

      prior_run = baseline.evaluation_run
      info = { baseline_run_id: prior_run.id, baseline_number: run_numbers.fetch(prior_run.id) }
      return info.merge(kind: "no_matching_replay") if matches.empty?
      return info.merge(kind: "ambiguous_replay") unless matches.one? && current_count == 1

      prior = matches.first
      info[:baseline_result_id] = prior.id
      # A replay stored without its scenario definition cannot be shown to
      # have been asked and scored the same way, so it measures no change.
      return info.merge(kind: "checks_unrecorded") unless [ prior, result ].all? { |row| snapshot(row) }
      # A run records how it scored only when it completes.
      return info.merge(kind: "unscored") unless @run.complete?
      return info.merge(kind: "checks_changed") if checks(prior, prior_run) != checks(result, @run) || criteria_changed?(prior_run)
      return info.merge(kind: "unscored") unless [ prior, result ].all? { |row| row.passed? || row.failed? }

      kind = if prior.status == result.status
        "unchanged"
      elsif result.passed?
        "improved"
      else
        "regressed"
      end
      change = (result.score - prior.score).round(4) if result.score && prior.score
      info.merge(kind: kind, current_status: result.status, previous_status: prior.status, previous_score: prior.score, score_change: change)
    end

    def snapshot(result)
      recorded = result.diagnosis.to_h["_scenario_snapshot"]
      recorded if recorded.is_a?(Hash)
    end

    # Runs record the criteria they scored with (scores["_criteria"]). A run
    # from before that, or an imported one, recorded none: nothing is known
    # to have changed, so only two recorded lists are compared.
    def criteria_changed?(prior_run)
      before, after = [ prior_run, @run ].map { |run| run.scores["_criteria"] if run.scores.is_a?(Hash) }
      !before.nil? && !after.nil? && before != after
    end

    def checks(result, run)
      scores = run.scores.is_a?(Hash) ? run.scores : {}
      fields = snapshot(result)&.values_at("prompt", "expectations", "notes")
      judge = scores["_judge"].is_a?(Hash) ? scores["_judge"] : {}
      # A judge pinned to a model is that model, whatever name the provider
      # answered under. Only an unpinned judge is known by who answered.
      unpinned = judge["model"].blank?
      models = judge["answered"].keys.sort if unpinned && judge["answered"].is_a?(Hash)
      threshold = scores["_pass_thresholds"]["threshold"] if scores["_pass_thresholds"].is_a?(Hash)
      # The judge's call counts and suite-level pass-rate gates can change
      # with sample size without changing how an individual replay is scored.
      [ fields, (scores["_judge_label"] if unpinned), judge.values_at("agent", "provider", "model"), models.presence, threshold ]
    end

    def run_numbers
      @run_numbers ||= @run.evaluation.evaluation_runs.reorder(:created_at, :id).pluck(:id).each_with_index.to_h { |id, i| [ id, i + 1 ] }
    end
  end
end
