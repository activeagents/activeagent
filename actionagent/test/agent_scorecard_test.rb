# frozen_string_literal: true

require "test_helper"

# The agent card's evaluation tile: the pass rate pooled over the headline
# runs of the agent's evaluations that stand against its current version.
class ActionAgentAgentScorecardTest < ActiveSupport::TestCase
  setup do
    ActionAgent::EvaluationRun.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
  end

  def evaluation(agent, name)
    agent.evaluations.create!(name: name, judge_kind: "rules", criteria: [ { "key" => "present", "type" => "response_present", "config" => {} } ])
  end

  def complete_run(evaluation, passed:, total:, created_at: Time.current, **attributes)
    evaluation.evaluation_runs.create!({ status: :complete, completed_at: created_at, created_at: created_at,
                                         samples_evaluated: total, samples_passed: passed,
                                         scores: { "present" => { "score" => 0.5, "passed" => passed, "total" => total } } }.merge(attributes))
  end

  test "estimated spend prices a run under the provider it recorded" do
    agent = ActionAgent::Agent.create!(name: "Cloud", provider: "ollama", model: "gpt-oss:120b", instructions: "Help.")
    agent.agent_runs.create!(trace_id: SecureRandom.uuid, status: :complete, input_tokens: 1_000_000, output_tokens: 0,
                             output_metadata: { "model" => "gpt-oss:120b", "provider" => "ollama" })

    stats = ActionAgent::AgentScorecard.for_agents([ agent ])[agent.id]

    assert_in_delta 0.15, stats[:cost], 0.0001, "Ollama Cloud's rate for the model, not the default guess"
  end

  test "the tile pools current and unrecorded headline runs and leaves out stale and archived evaluations" do
    agent = ActionAgent::Agent.create!(name: "Support", provider: "openai", model: "gpt-4o-mini", instructions: "Help.")
    stale = evaluation(agent, "Old suite")
    complete_run(stale, passed: 0, total: 10, created_at: 3.minutes.ago)
    agent.update!(instructions: "Help, politely.")

    current = evaluation(agent, "Orders")
    complete_run(current, passed: 2, total: 6, created_at: 2.minutes.ago)
    complete_run(current, passed: 5, total: 6, created_at: 1.minute.ago)
    current.evaluation_runs.create!(status: :pending)

    unrecorded = evaluation(agent, "Published")
    latest = complete_run(unrecorded, passed: 3, total: 4, external_tenant: "", external_run_id: "r1", external_report_digest: "d")

    archived = evaluation(agent, "Retired")
    retired = complete_run(archived, passed: 4, total: 4)
    archived.archive!

    stats = ActionAgent::AgentScorecard.for_agents([ agent ])[agent.id]
    assert_equal 8, stats[:eval_samples_passed]
    assert_equal 10, stats[:eval_samples_evaluated]
    assert_in_delta 0.8, stats[:eval_score], 1e-9, "the pooled pass rate, not a mean criterion score"
    assert_equal latest.completed_at.iso8601, stats[:eval_last_run_at]
    assert_equal 2, stats[:eval_runs]
    assert_equal 2, stats[:eval_not_counted]
    assert_operator Time.iso8601(stats[:eval_not_counted_last_run_at]), :>=, retired.completed_at.change(usec: 0),
      "a result left out of the pass rate still reports when it was run"
  end

  test "runtime error and latency denominators count the finished and the measured runs respectively" do
    agent = ActionAgent::Agent.create!(name: "Library hours", provider: "mock", model: "mock")
    agent.agent_runs.create!(status: :complete, duration_ms: 80)
    agent.agent_runs.create!(status: :failed)
    agent.agent_runs.create!(status: :running)
    agent.agent_runs.create!(status: :cancelled)
    agent.agent_runs.create!(status: :failed, created_at: 31.days.ago, duration_ms: 5000)
    ActionAgent::TelemetryTrace.create!(agent_id: agent.id, trace_id: "library-error", timestamp: Time.current,
      status: "ERROR", total_duration_ms: 120)

    stats = ActionAgent::AgentScorecard.for_agents([ agent ]).fetch(agent.id)
    assert_equal 5, stats[:runs]
    assert_equal 3, stats[:settled_runs]
    assert_equal 2, stats[:run_errors]
    assert_equal 100, stats[:avg_duration_ms]
    local_only = ActionAgent::AgentScorecard.for_agents([ agent ], traces: ActionAgent::TelemetryTrace.none).fetch(agent.id)
    assert_equal 4, local_only[:runs]
    assert_equal 1, local_only[:run_errors]
    assert_equal 80, local_only[:avg_duration_ms]
    assert_nil stats[:eval_last_run_at]
  end

  test "an agent with nothing to count has no evaluation score" do
    agent = ActionAgent::Agent.create!(name: "Quiet", provider: "openai", model: "gpt-4o-mini")
    evaluation(agent, "Empty").evaluation_runs.create!(status: :failed, completed_at: Time.current)

    stats = ActionAgent::AgentScorecard.for_agents([ agent ])[agent.id]
    assert_nil stats[:eval_score]
    assert_equal 0, stats[:eval_samples_evaluated]
  end

  # An imported report keeps its own finish time as created_at, so an older
  # run can be inserted after a newer one.
  test "the tile reads each evaluation's headline run, not the run inserted last" do
    agent = ActionAgent::Agent.create!(name: "Fixture", provider: "mock", model: "fixture")
    suite = evaluation(agent, "Example")
    now = Time.current
    complete_run(suite, passed: 1, total: 3, created_at: now)
    latest = complete_run(suite, passed: 3, total: 3, created_at: now)
    complete_run(suite, passed: 0, total: 3, created_at: 1.day.ago)

    assert_equal latest.id, suite.headline_run.id
    assert_equal 3, ActionAgent::AgentScorecard.for_agents([ agent ])[agent.id][:eval_samples_passed]
  end

  test "one evaluation's headline time does not pick another evaluation's older run" do
    agent = ActionAgent::Agent.create!(name: "Fixture", provider: "mock", model: "fixture")
    earlier = 1.day.ago
    complete_run(evaluation(agent, "First"), passed: 2, total: 3, created_at: earlier)
    second = evaluation(agent, "Second")
    complete_run(second, passed: 3, total: 3, created_at: Time.current)
    complete_run(second, passed: 0, total: 3, created_at: earlier)

    assert_equal 5, ActionAgent::AgentScorecard.for_agents([ agent ])[agent.id][:eval_samples_passed]
  end
end
