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
    assert_equal({ "total" => 5, "matched" => 3, "improved" => 1, "regressed" => 1, "previous_passed" => 2, "current_passed" => 2 }, comparison.fetch("summary"))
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

  private

  def create_run(status = :complete)
    @evaluation.evaluation_runs.create!(status: status, created_at: @date)
  end

  def replay(run, scenario, status, trial: 1, provider: "mock", model: "alpha", score: nil, prompt: nil)
    diagnosis = { "_trial" => trial }
    diagnosis["_scenario_snapshot"] = { "prompt" => prompt } if prompt
    run.scenario_results.create!(scenario: scenario, provider: provider, model: model, status: status, diagnosis: diagnosis, score: score)
  end
end
