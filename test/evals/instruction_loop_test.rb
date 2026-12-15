# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsInstructionLoopTest < ActiveSupport::TestCase
  include EvalsTestSupport

  InstructionLoop = ActiveAgent::Evals::InstructionLoop
  Runner = ActiveAgent::Evals::Runner

  BASELINE = "You are a support agent.\nBe brief."

  # An agent that looks an order up only when its instructions say to, and
  # stops greeting the user once they say to answer only with facts.
  def agent(instructions, scenario)
    if scenario.key == "greeting"
      { answer: instructions.include?("only with facts") ? "Order ABC-123." : "Hello! How can I help?" }
    elsif instructions.include?("lookup_order")
      { answer: "It shipped on Monday.", tool_calls: [ { "name" => "lookup_order" } ] }
    else
      { answer: "I am not sure." }
    end
  end

  def scenarios
    @scenarios ||= [
      scenario("order_status", "Has order ABC-123 shipped?", group: "orders", tools: [ "lookup_order" ]),
      scenario("order_eta", "When does order ABC-123 arrive?", group: "orders", tools: [ "lookup_order" ]),
      scenario("greeting", "Hi there", group: "chat", contains: [ "Hello" ])
    ]
  end

  def evaluations
    @evaluations ||= []
  end

  def evaluate
    lambda do |instructions|
      evaluations << instructions
      Runner.new(scenarios: scenarios, models: [ gpt ], instructions: instructions,
                 available_tools: { "lookup_order" => "Find an order by number" },
                 replay: ->(scenario, _spec) { agent(instructions, scenario) }).call
    end
  end

  # A judge that answers each rewrite request with the next of `rewrites`,
  # recording the prompts it was sent.
  def rewriting_judge(*rewrites, prompts: [])
    fake_judge do |instructions, prompt|
      next unless instructions == ActiveAgent::Evals::Judge::INSTRUCTIONS_INSTRUCTIONS

      prompts << prompt
      rewrite = rewrites.shift
      rewrite && { instructions: rewrite, rationale: "It never said when to look an order up.", changes: [ "Added a lookup rule" ] }.to_json
    end
  end

  def run_loop(judge, **options)
    InstructionLoop.new(instructions: BASELINE, judge: judge, evaluate: evaluate, **options).call
  end

  def test_keeps_a_rewrite_that_passes_more_scenarios_and_breaks_none
    improved = "#{BASELINE}\nCall lookup_order before answering about an order."

    outcome = run_loop(rewriting_judge(improved))

    assert_predicate outcome, :improved?
    assert_equal improved, outcome.instructions
    assert_equal "target_met", outcome.stopped
    assert_in_delta 33.3, outcome.baseline.pass_rate
    assert_in_delta 100.0, outcome.best.pass_rate
    assert_equal %w[order_status order_eta], outcome.best.fixed
    assert_equal "It never said when to look an order up.", outcome.best.rationale
    assert_equal [ BASELINE, improved ], evaluations
  end

  def test_rejects_a_rewrite_that_breaks_a_passing_scenario_and_tells_the_judge_why
    prompts = []
    breaking = "Call lookup_order and answer only with facts."
    improved = "#{BASELINE}\nCall lookup_order before answering about an order."

    outcome = run_loop(rewriting_judge(breaking, improved, prompts: prompts))

    rejected = outcome.rounds[1]
    assert_not rejected.accepted
    assert_equal [ "greeting" ], rejected.regressions
    assert_equal "it newly failed greeting", rejected.reason
    assert_equal improved, outcome.instructions
    assert_equal 2, outcome.best.number
    assert_includes prompts.last, "Rejected: it newly failed greeting"
    assert_includes prompts.last, BASELINE, "the next rewrite starts from the best instructions, not the rejected ones"
    assert_not_includes prompts.last, "only with facts"
  end

  def test_a_rewrite_that_passes_no_more_than_before_is_not_kept
    outcome = run_loop(rewriting_judge("You are a support agent.\nBe very brief."), rounds: 1)

    assert_not outcome.improved?
    assert_equal BASELINE, outcome.instructions
    assert_equal "rounds_exhausted", outcome.stopped
    assert_equal "it passed 1 of 3, no more than before", outcome.rounds.last.reason
    assert_equal "", outcome.diff
  end

  def test_stops_when_the_judge_proposes_nothing_or_repeats_itself
    assert_equal "no_revision", run_loop(rewriting_judge).stopped
    assert_equal "repeated_revision", run_loop(rewriting_judge(BASELINE)).stopped
    assert_equal [ BASELINE, BASELINE ], evaluations, "a repeated rewrite is not scored again"
  end

  def test_instructions_that_already_meet_the_target_are_not_rewritten
    prompts = []

    outcome = run_loop(rewriting_judge("anything", prompts: prompts), target_pass_rate: 30)

    assert_equal "target_met", outcome.stopped
    assert_empty prompts
    assert_equal 1, outcome.rounds.size
  end

  def test_the_judge_is_never_shown_a_held_out_failure_but_it_still_counts
    prompts = []
    improved = "#{BASELINE}\nCall lookup_order before answering about an order."

    outcome = run_loop(rewriting_judge(improved, prompts: prompts), holdout: [ "order_eta" ])

    assert_includes prompts.first, "Has order ABC-123 shipped?"
    assert_not_includes prompts.first, "When does order ABC-123 arrive?"
    assert_in_delta 0.0, outcome.baseline.holdout_pass_rate
    assert_in_delta 100.0, outcome.best.holdout_pass_rate
  end

  def test_the_judge_reads_the_failures_and_what_already_passes
    prompts = []

    run_loop(rewriting_judge(nil, prompts: prompts))

    assert_includes prompts.first, "(expected_tool_not_called)"
    assert_includes prompts.first, "Expected tools: lookup_order"
    assert_includes prompts.first, "The agent answered: I am not sure."
    assert_includes prompts.first, "It already handles these requests, which must keep working:\n- Hi there"
  end

  def test_the_outcome_reports_each_round_and_the_change
    rounds = []
    improved = "#{BASELINE}\nCall lookup_order before answering about an order."

    outcome = run_loop(rewriting_judge(improved), on_round: ->(round) { rounds << round.number })

    assert_equal [ 0, 1 ], rounds
    assert_equal "  You are a support agent.\n  Be brief.\n+ Call lookup_order before answering about an order.", outcome.diff
    assert_equal true, outcome.to_h["improved"]
    assert_equal [ true, true ], outcome.to_h["rounds"].map { |round| round["accepted"] }
    assert_includes outcome.to_markdown, "Pass rate 33.3% → 100.0% after round 1."
    assert_includes outcome.to_markdown, "+ Call lookup_order before answering about an order."
  end

  def test_the_diff_marks_removed_and_added_lines
    assert_equal "  a\n- b\n+ c\n  d", InstructionLoop.diff("a\nb\nd", "a\nc\nd")
  end

  def test_a_scenario_counts_as_passing_only_when_every_trial_passes
    flaky = 0
    evaluate = lambda do |instructions|
      Runner.new(scenarios: scenarios.first(1), models: [ gpt ], trials: 2, instructions: instructions,
                 replay: ->(_scenario, _spec) { (flaky += 1).odd? ? { answer: "Shipped.", tool_calls: [ { "name" => "lookup_order" } ] } : { answer: "Unsure." } }).call
    end

    outcome = InstructionLoop.new(instructions: BASELINE, judge: rewriting_judge, evaluate: evaluate).call

    assert_in_delta 0.0, outcome.baseline.pass_rate
  end

  def test_needs_a_judge_a_positive_round_count_and_a_report
    assert_raises(ArgumentError) { InstructionLoop.new(instructions: BASELINE, judge: nil, evaluate: evaluate) }
    assert_raises(ArgumentError) { InstructionLoop.new(instructions: BASELINE, judge: rewriting_judge, evaluate: evaluate, rounds: 0) }
    error = assert_raises(ArgumentError) { InstructionLoop.new(instructions: BASELINE, judge: rewriting_judge, evaluate: ->(_) { :nope }).call }
    assert_match(/must return an ActiveAgent::Evals::Report/, error.message)
  end
end
