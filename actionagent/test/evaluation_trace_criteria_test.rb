# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# The tool_called criterion type: whether a saved trace called a tool. It is
# scored from a trace's tool spans, so an evaluation may carry it, a scenario
# suite may not, and a run over recorded generations has nothing to score it
# with.
class EvaluationTraceCriteriaTest < ActiveSupport::TestCase
  include TraceEvaluationHelpers

  Evaluation = ActionAgent::Evaluation
  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  CALLS_LOOKUP = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order" } }.freeze
  SUITE_MESSAGE = "tool_called is scored on saved traces and cannot be part of a scenario suite"

  setup do
    ActionAgent::AgentContext.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
    @agent = mirrored_support_agent
  end

  def record_generation(content)
    context = ActionAgent::AgentContext.create!(contextable: @agent, agent_name: "SupportAgent", action_name: "reply")
    context.generations.create!(
      content: content, model: "gpt-4o-mini", provider: "openai", input_tokens: 20, output_tokens: 25,
      duration_seconds: 0.5, finish_reason: "stop"
    )
  end

  test "tool_called is a criterion type" do
    assert_includes Evaluation::CRITERION_TYPES, "tool_called"
    assert_equal %w[tool_called], Evaluation::TRACE_CRITERION_TYPES
    assert_not_includes Evaluation::RULE_CRITERION_TYPES, "tool_called"
    assert_not_includes Evaluation::TELEMETRY_CRITERION_TYPES, "tool_called"
  end

  test "a tool_called criterion names its tool" do
    build = ->(criterion) { @agent.evaluations.build(name: "Looks the order up", judge_kind: "rules", criteria: [ criterion ]) }

    [ CALLS_LOOKUP.except("config"), CALLS_LOOKUP.merge("config" => {}), CALLS_LOOKUP.merge("config" => { "tool" => " " }) ].each do |criterion|
      unnamed = build.call(criterion)
      assert_not unnamed.valid?, criterion.inspect
      assert_includes unnamed.errors[:criteria], "tool_called needs the tool's name"
    end

    # A call is matched by its name, a string: anything else in its place
    # would be stored and never match.
    [ 42, true, [ "lookup_order" ], { "name" => "lookup_order" } ].each do |tool|
      misnamed = build.call(CALLS_LOOKUP.merge("config" => { "tool" => tool }))
      assert_not misnamed.valid?, tool.inspect
      assert_equal [ "tool_called needs the tool's name" ], misnamed.errors[:criteria], tool.inspect
    end

    [ " lookup_order", "lookup_order ", "lookup_order\n" ].each do |tool|
      padded = build.call(CALLS_LOOKUP.merge("config" => { "tool" => tool }))
      assert_not padded.valid?, tool.inspect
      assert_equal [ "tool_called's tool name cannot begin or end with whitespace" ], padded.errors[:criteria], tool.inspect
    end

    qualified = build.call(CALLS_LOOKUP.merge("config" => { "tool" => "mcp__orders__lookup_order" }))
    assert qualified.valid?, qualified.errors.full_messages.inspect

    named = build.call(CALLS_LOOKUP)
    assert named.valid?, named.errors.full_messages.inspect
    assert named.save
  end

  test "a tool_called criterion's call bounds are whole numbers that leave room for a call count" do
    build = lambda do |bounds|
      @agent.evaluations.build(name: "Looks the order up", judge_kind: "rules",
                               criteria: [ CALLS_LOOKUP.merge("config" => { "tool" => "lookup_order" }.merge(bounds)) ])
    end

    # Left out, null or blank, as a form with empty fields sends them, a
    # bound is not set; a whole number may come as an Integer, as a Float
    # with no fraction, as some JSON encoders write one, or as digits.
    [ {}, { "min_calls" => nil, "max_calls" => "" }, { "min_calls" => 0, "max_calls" => 0 }, { "min_calls" => "2", "max_calls" => " 3 " },
      { "max_calls" => 1 }, { "min_calls" => 2.0, "max_calls" => 3.0 } ].each do |bounds|
      assert build.call(bounds).valid?, bounds.inspect
    end

    [ true, false, [ 1 ], { "n" => 1 }, -1, "-1", 1.5, -2.0, "two", "1e3", "2.0" ].each do |value|
      %w[min_calls max_calls].each do |bound|
        invalid = build.call(bound => value)
        assert_not invalid.valid?, "#{bound} #{value.inspect}"
        assert_includes invalid.errors[:criteria], "tool_called's #{bound} must be a whole number of 0 or more", "#{bound} #{value.inspect}"
      end
    end

    [ { "min_calls" => 3, "max_calls" => 1 }, { "max_calls" => 0 } ].each do |bounds|
      crossed = build.call(bounds)
      assert_not crossed.valid?, bounds.inspect
      assert_equal [ "tool_called's max_calls cannot be less than its min_calls (1 when not set)" ], crossed.errors[:criteria], bounds.inspect
    end
  end

  test "a call bound stored past validation does not stop the evaluation from being saved until its criterion changes" do
    evaluation = @agent.evaluations.create!(name: "Looks the order up", judge_kind: "rules", criteria: [ CALLS_LOOKUP ])
    [ { "min_calls" => true }, { "min_calls" => 3, "max_calls" => 1 } ].each do |bounds|
      stored = [ CALLS_LOOKUP.merge("config" => { "tool" => "lookup_order" }.merge(bounds)) ]
      evaluation.update_columns(criteria: stored)
      evaluation.reload

      evaluation.archive!
      evaluation.unarchive!
      assert evaluation.update(criteria: stored + [ ANSWERS ]), evaluation.errors.full_messages.inspect

      edited = stored.map { |criterion| criterion.merge("config" => criterion["config"].merge("require_success" => false)) }
      assert_not evaluation.update(criteria: edited + [ ANSWERS ]), bounds.inspect
    end
  end

  test "a scenario suite cannot carry a tool_called criterion" do
    suite = @agent.evaluations.build(name: "Order questions", judge_kind: "rules", criteria: [ ANSWERS, CALLS_LOOKUP ])
    suite.scenarios.build(key: "late-order", prompt: "Where is my order?")

    assert_not suite.valid?
    assert_equal [ SUITE_MESSAGE ], suite.errors[:criteria]

    suite.criteria = [ ANSWERS ]
    assert suite.valid?, "the same suite without the criterion: #{suite.errors.full_messages.inspect}"

    suite.criteria = [ CALLS_LOOKUP, CALLS_LOOKUP.merge("key" => "calls_it_once", "config" => { "tool" => "lookup_order", "max_calls" => 1 }) ]
    assert_not suite.valid?
    assert_equal [ SUITE_MESSAGE ], suite.errors[:criteria], "said once, however many of its criteria are tool_called"
  end

  test "a saved suite cannot be given a tool_called criterion" do
    suite = @agent.evaluations.build(name: "Order questions", judge_kind: "rules", criteria: [ ANSWERS ])
    suite.scenarios.build(key: "late-order", prompt: "Where is my order?")
    suite.save!
    suite = Evaluation.find(suite.id)

    assert_not suite.update(criteria: [ ANSWERS, CALLS_LOOKUP ])
    assert_equal [ SUITE_MESSAGE ], suite.errors[:criteria]
    assert_equal [ ANSWERS ], Evaluation.find(suite.id).criteria
  end

  # Scenarios are added to a saved evaluation without saving the evaluation
  # itself, so the rule cannot stop this; what it must not do is refuse every
  # later save of the evaluation.
  test "an evaluation given scenarios after its tool_called criterion can still be saved" do
    evaluation = support_evaluation(@agent, [ ANSWERS, CALLS_LOOKUP ])
    evaluation.replace_scenarios!([ { "key" => "late-order", "prompt" => "Where is my order?" } ])
    evaluation.merge_scenarios!([ { "key" => "damaged-order", "prompt" => "My order arrived broken." } ])
    evaluation = Evaluation.find(evaluation.id)
    assert evaluation.scenario_suite?
    assert_equal 2, evaluation.scenarios.count

    assert evaluation.valid?, evaluation.errors.full_messages.inspect
    evaluation.archive!
    assert Evaluation.find(evaluation.id).archived?

    # Creating a run brings an archived evaluation back, which saves it.
    evaluation.evaluation_runs.create!(status: :pending)
    assert_not Evaluation.find(evaluation.id).archived?

    evaluation = Evaluation.find(evaluation.id)
    evaluation.archive!
    evaluation.unarchive!
    evaluation.update!(judge_model: "anthropic/claude-haiku-4-5")
    # Its criteria rewritten with the tool_called one kept, as a revised
    # judge prompt or a judge-authored criterion rewrites them.
    brief = { "key" => "brief", "type" => "min_length", "config" => { "chars" => 10 } }
    evaluation.update!(criteria: evaluation.criteria + [ brief ])

    stored = Evaluation.find(evaluation.id)
    assert_equal [ ANSWERS, CALLS_LOOKUP, brief ], stored.criteria
    assert_equal [ false, "anthropic/claude-haiku-4-5" ], [ stored.archived?, stored.judge_model ]
  end

  test "a sampling run scores the other criteria and skips tool_called" do
    record_generation("Your order shipped on Tuesday.")
    record_generation("")
    plain = support_evaluation(@agent, [ ANSWERS ]).run!

    run = support_evaluation(@agent, [ ANSWERS, CALLS_LOOKUP ]).run!

    assert run.complete?, run.error_message.to_s
    assert_equal({ "score" => 0.5, "min" => 0.0, "max" => 1.0, "passed" => 1, "total" => 2 }, run.scores.fetch("answers"))
    assert_equal plain.scores.fetch("answers"), run.scores.fetch("answers"), "scored as it is without the extra criterion"
    assert_equal [ plain.samples_evaluated, plain.samples_passed ], [ run.samples_evaluated, run.samples_passed ]
    assert_equal true, run.scores.fetch("calls_lookup_order")["skipped"]
    assert_nil run.scores.fetch("calls_lookup_order")["score"]
  end

  test "running an evaluation scored only on saved traces records a failed run that says so" do
    record_generation("Your order shipped on Tuesday.")
    evaluation = support_evaluation(@agent, [ CALLS_LOOKUP ])
    headline = evaluation.evaluation_runs.create!(status: :complete, scores: {}, created_at: 1.hour.ago, completed_at: 1.hour.ago)
    assert_equal headline, evaluation.headline_run

    run = evaluation.run!

    assert run.persisted?
    assert run.failed?
    assert_equal Evaluation::TRACE_ONLY_RUN_MESSAGE, run.error_message
    assert_equal "This evaluation's criteria are scored on saved traces. Open a trace and choose Evaluate.", run.error_message
    assert_not_nil run.completed_at
    assert_equal run, evaluation.latest_run
    assert_equal headline, Evaluation.find(evaluation.id).headline_run, "a failed run never becomes the headline"
  end

  test "an evaluation with any criterion a sampling run can score is still run" do
    record_generation("Your order shipped on Tuesday.")

    run = support_evaluation(@agent, [ CALLS_LOOKUP, ANSWERS ]).run!

    assert run.complete?
    assert_equal 1.0, run.scores.fetch("answers").fetch("score")
  end

  test "such a run brings an archived evaluation back, as any run does" do
    evaluation = support_evaluation(@agent, [ CALLS_LOOKUP ])
    evaluation.archive!
    assert Evaluation.find(evaluation.id).archived?

    run = evaluation.run!

    assert_equal Evaluation::TRACE_ONLY_RUN_MESSAGE, run.error_message
    assert_not Evaluation.find(evaluation.id).archived?
  end
end
