# frozen_string_literal: true

require "test_helper"

class EvaluationScenarioHistoryTest < ActionDispatch::IntegrationTest
  setup do
    agent = ActionAgent::Agent.create!(name: "Historian", provider: "mock", model: "alpha")
    @evaluation = agent.evaluations.new(name: "Reference", judge_kind: "rules", criteria: [])
    @a = @evaluation.scenarios.build(key: "first", prompt: "First question?")
    @b = @evaluation.scenarios.build(key: "second", prompt: "Second question?")
    @evaluation.save!
    @date = Time.current
  end

  test "report compares each scenario with its own last completed run and pairs model and trial" do
    oldest = create_run
    prior_a = replay(oldest, @a, :failed, score: 0.25)
    replay(oldest, @a, :passed, trial: 2)
    replay(oldest, @a, :passed, provider: "other")
    next_run = create_run
    prior_b = replay(next_run, @b, :passed, score: 1.0)
    unfinished = create_run(:running)
    replay(unfinished, @a, :passed)
    current = create_run
    improved = replay(current, @a, :passed, score: 1.0)
    steady = replay(current, @a, :passed, trial: 2)
    worse = replay(current, @b, :failed, score: 0.5)
    new_model = replay(current, @a, :failed, model: "beta")
    error = replay(current, @a, :errored, provider: "other")
    replay(create_run, @a, :passed)

    get "/activeagents/api/evaluations/#{@evaluation.id}/runs/#{current.id}", as: :json

    assert_response :success
    payload = response.parsed_body.fetch("run")
    trials = payload.fetch("results").to_h { |row| [ row.fetch("id"), row.fetch("trial") ] }
    assert_equal [ 1, 2 ], trials.values_at(improved.id, steady.id)
    comparison = payload.fetch("comparison")
    assert_equal({ "total" => 5, "matched" => 3, "improved" => 1, "regressed" => 1, "previous_passed" => 2, "current_passed" => 2,
      "baselines" => [ { "run_id" => next_run.id, "number" => 2, "replays" => 1 }, { "run_id" => oldest.id, "number" => 1, "replays" => 2 } ] }, comparison.fetch("summary"))
    rows = comparison.fetch("results")
    assert_equal [ "improved", 1, prior_a.id, 0.75 ], rows.fetch(improved.id.to_s).values_at("kind", "baseline_number", "baseline_result_id", "score_change")
    assert_equal [ "regressed", 2, prior_b.id, -0.5 ], rows.fetch(worse.id.to_s).values_at("kind", "baseline_number", "baseline_result_id", "score_change")
    assert_equal "unchanged", rows.fetch(steady.id.to_s)["kind"]
    assert_equal "no_matching_replay", rows.fetch(new_model.id.to_s)["kind"]
    assert_equal "unscored", rows.fetch(error.id.to_s)["kind"]
  end

  test "changed checks, ambiguous trials, and previously unseen scenarios have no measured gain" do
    previous = create_run
    replay(previous, @a, :failed, prompt: "Old question?")
    2.times { replay(previous, @a, :failed, trial: 2) }
    current = create_run
    changed = replay(current, @a, :passed, prompt: "Revised question?")
    duplicate = replay(current, @a, :passed, trial: 2)
    new_scenario = replay(current, @b, :passed)

    comparison = ActionAgent::EvaluationScenarioHistory.new(current, current.scenario_results).to_h
    assert_equal 0, comparison[:summary][:matched]
    assert_equal %w[checks_changed ambiguous_replay first_seen], [ changed, duplicate, new_scenario ].map { |row| comparison[:results][row.id][:kind] }
  end

  test "change in judge usage is comparable while change in judge model or pass threshold is not" do
    previous = create_run
    previous.update!(scores: { "_judge" => { "model" => "judge", "answered" => { "judge" => 2 } }, "_pass_thresholds" => { "threshold" => 0.5 } })
    replay(previous, @a, :failed)
    current = create_run
    result = replay(current, @a, :passed)
    judged = ->(model, threshold) do
      current.update!(scores: { "_judge" => { "model" => model, "answered" => { model => 3 } }, "_pass_thresholds" => { "threshold" => threshold } })
      ActionAgent::EvaluationScenarioHistory.new(current, [ result ]).to_h[:results][result.id][:kind]
    end
    assert_equal "improved", judged.call("judge", 0.5)
    assert_equal "checks_changed", judged.call("new judge", 0.5)
    assert_equal "checks_changed", judged.call("judge", 0.9)
  end

  test "a run that verified a fix in a sandbox is not the baseline of a later run" do
    failing = create_run
    replay(failing, @a, :failed)
    verification = create_run
    replay(verification, @a, :passed)
    sandbox = ActionAgent::SandboxSession.create!(sandbox_type: "playwright_mcp")
    ActionAgent::CodeSession.create!(sandbox_session: sandbox, prompt: "Fix it", evaluation_run: failing, verification_run: verification)
    current = create_run
    result = replay(current, @a, :failed)

    comparison = ActionAgent::EvaluationScenarioHistory.new(current, [ result ]).to_h[:results][result.id]

    assert_equal [ "unchanged", failing.id ], comparison.values_at(:kind, :baseline_run_id), "the unmerged fix's pass read as a regression"
  end

  test "a pinned judge is the same judge whatever name answered, and an unfinished run measures no change" do
    previous = create_run
    previous.update!(scores: { "_judge" => { "model" => "judge", "answered" => { "judge-2026-01" => 2 } }, "_judge_label" => "judge" })
    replay(previous, @a, :failed)
    current = create_run
    current.update!(scores: { "_judge" => { "model" => "judge", "answered" => { "judge-2026-06" => 2 } }, "_judge_label" => "judge" })
    result = replay(current, @a, :passed)
    kind = -> { ActionAgent::EvaluationScenarioHistory.new(current.reload, [ result ]).to_h[:results][result.id][:kind] }

    assert_equal "improved", kind.call
    current.update!(status: :running, scores: nil)
    assert_equal "unscored", kind.call
  end

  test "a change of criteria or an unrecorded scenario definition measures no change" do
    previous = create_run
    previous.update!(scores: { "_criteria" => [ { "key" => "answer_present" } ] })
    replay(previous, @a, :failed)
    replay(previous, @b, :failed, prompt: false)
    current = create_run
    result = replay(current, @a, :passed)
    unrecorded = replay(current, @b, :passed)
    kind = ->(row) { ActionAgent::EvaluationScenarioHistory.new(current, [ row ]).to_h[:results][row.id][:kind] }

    # A run that recorded no criteria is not known to have changed them.
    assert_equal "improved", kind.call(result)
    current.update!(scores: { "_criteria" => [ { "key" => "answer_present" } ] })
    assert_equal "improved", kind.call(result)
    current.update!(scores: { "_criteria" => [ { "key" => "answer_present" }, { "key" => "expected_tools" } ] })
    assert_equal "checks_changed", kind.call(result)
    assert_equal "checks_unrecorded", kind.call(unrecorded)
  end

  test "the summary names each run the matched replays were measured against" do
    full = create_run
    replay(full, @a, :passed)
    replay(full, @b, :failed)
    @date += 1.minute
    partial = create_run
    replay(partial, @b, :passed)
    @date += 1.minute
    current = create_run
    replay(current, @a, :passed)
    replay(current, @b, :failed)

    summary = ActionAgent::EvaluationScenarioHistory.new(current, current.scenario_results).to_h[:summary]
    assert_equal [ 2, 2, 1 ], summary.values_at(:matched, :previous_passed, :current_passed)
    assert_equal [ { run_id: partial.id, number: 2, replays: 1 }, { run_id: full.id, number: 1, replays: 1 } ], summary[:baselines]
    assert_includes current.to_report.to_markdown,
      "100% → 50% passed on 2 of 2 replays matched to their scenario’s last completed run (runs #2 and #1)."
  end

  private

  def create_run(status = :complete)
    @evaluation.evaluation_runs.create!(status: status, created_at: @date)
  end

  def replay(run, scenario, status, trial: 1, provider: "mock", model: "alpha", score: nil, prompt: nil)
    diagnosis = { "_trial" => trial }
    # Every writer snapshots the scenario it asked; +prompt+ false leaves it
    # out, as a replay stored before snapshots existed has none.
    diagnosis["_scenario_snapshot"] = { "prompt" => prompt || scenario.prompt } unless prompt == false
    run.scenario_results.create!(scenario: scenario, provider: provider, model: model, status: status, diagnosis: diagnosis, score: score)
  end
end
