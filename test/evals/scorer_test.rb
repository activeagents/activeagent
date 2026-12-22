# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsScorerTest < ActiveSupport::TestCase
  include EvalsTestSupport

  CRITERIA = [
    { "key" => "response_present", "type" => "response_present" },
    { "key" => "response_length", "type" => "min_length", "config" => { "chars" => 20 } },
    { "key" => "latency", "type" => "max_latency_ms", "config" => { "ms" => 1000 } },
    { "key" => "token_budget", "type" => "token_budget", "config" => { "output_tokens" => 100 } },
    { "key" => "mentions_alice", "type" => "contains", "config" => { "pattern" => "alice" } },
    { "key" => "no_apology", "type" => "not_contains", "config" => { "pattern" => "sorry" } }
  ].freeze

  JUDGED = [ { "key" => "quality", "type" => "llm_judge", "config" => { "prompt" => "Is it helpful?" } } ].freeze

  def scorer(criteria: CRITERIA, judge: nil, **options)
    ActiveAgent::Evals::Scorer.new(criteria: criteria, judge: judge, **options)
  end

  # A scorer with one llm_judge criterion whose judge tallies its calls in `calls`.
  def judged_scorer(calls, criteria: JUDGED, **options)
    scorer(criteria: criteria, judge: counting_judge(calls), **options)
  end

  def test_rule_criteria_score_the_replay
    scores = scorer.score(scenario, replay(answer: "Alice changed it on Monday.", duration_ms: 2000, output_tokens: 50))

    assert_equal 1.0, scores["response_present"]
    assert_equal 1.0, scores["response_length"]
    assert_equal 0.5, scores["latency"]
    assert_equal 1.0, scores["token_budget"]
    assert_equal 1.0, scores["mentions_alice"]
    assert_equal 1.0, scores["no_apology"]
  end

  def test_partial_credit_below_a_length_and_above_a_token_budget
    scores = scorer.score(scenario, replay(answer: "Ten chars.", output_tokens: 200))

    assert_equal 0.5, scores["response_length"]
    assert_equal 0.5, scores["token_budget"]
  end

  def test_a_negative_budget_scores_zero_instead_of_below_zero
    criteria = [
      { "key" => "latency", "type" => "max_latency_ms", "config" => { "ms" => -100 } },
      { "key" => "token_budget", "type" => "token_budget", "config" => { "output_tokens" => -1 } }
    ]
    scores = scorer(criteria: criteria).score(scenario, replay(answer: "Done.", duration_ms: 500, output_tokens: 2))

    assert_equal 0.0, scores["latency"]
    assert_equal 0.0, scores["token_budget"]
  end

  def test_an_empty_answer_scores_zero_on_every_criterion
    scores = scorer.score(scenario, replay(answer: ""))

    assert scores.values.all?(0.0)
  end

  def test_expectations_add_their_own_keys
    scores = scorer(criteria: []).score(
      scenario(tools: [ "find_tickets" ], contains: %w[Alice Monday Tuesday], not_contains: [ "Bob" ]),
      replay(answer: "Alice changed it on Monday.", tool_calls: [ { "name" => "find_tickets" }, { "name" => "fetch_url", "error" => true } ])
    )

    assert_equal 1.0, scores["expected_tools"]
    assert_equal 0.667, scores["expected_content"]
    assert_equal 1.0, scores["forbidden_content"]
    assert_equal 0.0, scores["tools_succeeded"]
  end

  def test_a_wrong_tool_that_succeeded_is_not_credited_as_a_success
    scores = scorer(criteria: []).score(
      scenario(tools: [ "find_tickets" ]),
      replay(answer: "Alice changed it.", tool_calls: [ { "name" => "fetch_url" } ])
    )

    assert_equal 0.0, scores["expected_tools"]
    assert_nil scores["tools_succeeded"], "a tool the scenario did not ask for is not evidence of the task"
  end

  def test_any_successful_tool_counts_when_the_scenario_names_none
    scores = scorer(criteria: []).score(scenario, replay(tool_calls: [ { "name" => "fetch_url" } ]))

    assert_equal 1.0, scores["tools_succeeded"]
  end

  def test_an_llm_judge_criterion_asks_the_judge_and_is_nil_without_one
    judge = fake_judge { |_instructions, prompt| prompt.include?("Criterion: Is it helpful?") ? '{"score": 0.8}' : "?" }
    criteria = [ { "key" => "quality", "type" => "llm_judge", "config" => { "prompt" => "Is it helpful?" } } ]

    assert_equal 0.8, scorer(criteria: criteria, judge: judge).score(scenario, replay)["quality"]
    assert_nil scorer(criteria: criteria).score(scenario, replay)["quality"]
  end

  def test_mean_ignores_unscorable_criteria
    assert_equal 0.75, ActiveAgent::Evals::Scorer.mean("a" => 1.0, "b" => 0.5, "c" => nil)
    assert_nil ActiveAgent::Evals::Scorer.mean("c" => nil)
  end

  def test_a_replay_that_missed_an_expected_tool_is_judged_only_by_default
    task = scenario(tools: [ "find_tickets" ])
    missed = replay(answer: "Alice changed it on Monday.", tool_calls: [])
    calls = Hash.new(0)

    gated_scorer = judged_scorer(calls, judge_failed_expectations: false)
    assert_equal false, gated_scorer.judge_failed_expectations
    assert_equal true, scorer.judge_failed_expectations

    gated = gated_scorer.score(task, missed)
    assert_equal 0.0, gated["expected_tools"]
    assert_nil gated["quality"]
    assert_equal 0, calls["score_criterion"], "a replay that failed an expectation is not worth a judge call"

    judged = judged_scorer(calls).score(task, missed)
    assert_equal 0.9, judged["quality"]
    assert_equal 1, calls["score_criterion"]
  end

  def test_a_replay_meeting_every_expectation_is_judged_whether_or_not_failed_ones_are
    task = scenario(tools: [ "find_tickets" ], contains: %w[Alice Monday], not_contains: [ "Bob" ])
    met = replay(answer: "Alice changed it on Monday.", tool_calls: [ { "name" => "find_tickets" } ])

    [ true, false ].each do |flag|
      calls = Hash.new(0)
      scores = judged_scorer(calls, judge_failed_expectations: flag).score(task, met)

      assert_equal 0.9, scores["quality"], "judge_failed_expectations: #{flag}"
      assert_equal({ "score_criterion" => 1 }, calls)
    end
  end

  def test_a_failed_tool_call_a_forbidden_phrase_or_a_missing_pattern_gates_the_judge
    calls = Hash.new(0)
    gated = judged_scorer(calls, judge_failed_expectations: false)

    errored = gated.score(scenario(tools: [ "find_tickets" ]), replay(tool_calls: [ { "name" => "find_tickets", "error" => true } ]))
    forbidden = gated.score(scenario(not_contains: [ "Alice" ]), replay)
    partial = gated.score(scenario(contains: %w[Alice Tuesday]), replay)

    assert_equal 0.0, errored["tools_succeeded"]
    assert_nil errored["quality"]
    assert_equal 0.0, forbidden["forbidden_content"]
    assert_nil forbidden["quality"]
    assert_equal 0.5, partial["expected_content"]
    assert_nil partial["quality"]
    assert_empty calls
  end

  def test_a_scenario_with_no_expectations_is_judged_and_a_blank_answer_never_is
    calls = Hash.new(0)
    gated = judged_scorer(calls, criteria: CRITERIA + JUDGED, judge_failed_expectations: false)

    assert_equal 0.9, gated.score(scenario, replay)["quality"]
    assert_equal({ "score_criterion" => 1 }, calls)

    blank = gated.score(scenario(tools: [ "find_tickets" ]), replay(answer: ""))
    assert blank.values.all?(0.0)
    assert_equal({ "score_criterion" => 1 }, calls, "a blank answer scores 0.0 without asking the judge")
  end

  def test_expectations_are_met_when_every_expectation_key_present_is_full
    met = ActiveAgent::Evals::Scorer.method(:expectations_met?)

    assert met.call({})
    assert met.call("quality" => 0.0, "expected_tools" => 1.0, "tools_succeeded" => 1.0)
    assert_not met.call("expected_content" => 0.5)
    assert_not met.call("forbidden_content" => 0.0)
    assert_not met.call("forbidden_tools" => 0.0)
    assert_not met.call("expected_tool_arguments" => 0.5)
    assert_equal %w[expected_tools expected_content forbidden_content tools_succeeded forbidden_tools expected_tool_arguments],
                 ActiveAgent::Evals::Scorer::EXPECTATION_KEYS
  end

  def test_scores_keep_their_key_order_whether_or_not_failed_expectations_are_judged
    criteria = CRITERIA.first(3) + JUDGED + CRITERIA.last(3)
    task = scenario(tools: [ "find_tickets" ], contains: %w[Alice Monday], not_contains: [ "Bob" ])
    missed = replay(answer: "Alice changed it.", tool_calls: [ { "name" => "find_tickets" }, { "name" => "fetch_url", "error" => true } ])
    expected = %w[response_present response_length latency quality token_budget mentions_alice no_apology
                  expected_tools expected_content forbidden_content tools_succeeded]

    [ true, false ].each do |flag|
      scores = judged_scorer(Hash.new(0), criteria: criteria, judge_failed_expectations: flag).score(task, missed)

      assert_equal expected, scores.keys, "judge_failed_expectations: #{flag}"
      assert_equal expected, JSON.parse(scores.to_json).keys
    end
  end

  def test_a_pattern_matches_as_a_substring_before_it_is_tried_as_a_regex
    matches = ActiveAgent::Evals::Scorer.method(:matches_pattern?)

    assert matches.call("costs $5 (approx", "(approx"), "an invalid regex is still a substring"
    assert matches.call("It costs $5 today", "$5"), "a regex anchor is literal when the text contains it"
    assert matches.call("40 (sample) have none", "40 (sample)")
    assert matches.call("Alice changed it", "alice|bob"), "a regex still matches"
    assert_not matches.call("Dr. Smith is here", "redacted")
  end

  def test_a_pathological_regex_times_out_instead_of_stalling_the_evaluation
    assert_not ActiveAgent::Evals::Scorer.matches_pattern?("#{'a' * 40}!", "(a+)+\\1$")
  end

  # --- forbidden tools and tool arguments ---------------------------------------

  def expectation_scores(task, **replay_attributes)
    scorer(criteria: []).score(task, replay(**replay_attributes))
  end

  def test_a_scenario_in_the_old_format_scores_the_keys_it_always_did
    task = scenario(tools: [ "find_tickets" ], contains: [ "Alice" ], not_contains: [ "Bob" ])

    assert_equal %w[expected_tools expected_content forbidden_content tools_succeeded],
                 expectation_scores(task, tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "open" } } ]).keys
    assert_equal({}, expectation_scores(scenario))
  end

  def test_a_forbidden_tool_scores_zero_when_called_and_one_when_not
    task = scenario(not_tools: %w[delete_ticket close_ticket])

    assert_equal 0.0, expectation_scores(task, tool_calls: [ { "name" => "find_tickets" }, { "name" => "close_ticket" } ])["forbidden_tools"]
    assert_equal 1.0, expectation_scores(task, tool_calls: [ { "name" => "find_tickets" } ])["forbidden_tools"]
    assert_equal 1.0, expectation_scores(task, tool_calls: [])["forbidden_tools"], "answering without a tool keeps to the rule"
  end

  def test_a_forbidden_tool_that_errored_was_still_called
    scores = expectation_scores(scenario(not_tools: [ "delete_ticket" ]), tool_calls: [ { "name" => "delete_ticket", "error" => true } ])

    assert_equal 0.0, scores["forbidden_tools"]
    assert_equal 0.0, scores["tools_succeeded"]
  end

  def test_tool_arguments_score_one_when_a_call_was_made_with_them
    task = scenario(tool_arguments: { "find_tickets" => { "status" => "open", "assignee" => { "matches" => "^ali" } } })

    assert_equal 1.0, expectation_scores(task, tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "open", "assignee" => "Alice", "limit" => 5 } } ])["expected_tool_arguments"]
    assert_equal 0.0, expectation_scores(task, tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "closed", "assignee" => "Alice" } } ])["expected_tool_arguments"]
    assert_equal 0.0, expectation_scores(task, tool_calls: [ { "name" => "find_tickets" } ])["expected_tool_arguments"], "a call recorded without arguments"
  end

  def test_tool_arguments_score_zero_when_the_tool_was_never_called
    task = scenario(tool_arguments: { "find_tickets" => { "status" => "open" } })

    assert_equal 0.0, expectation_scores(task, tool_calls: [])["expected_tool_arguments"]
    assert_equal 0.0, expectation_scores(task, tool_calls: [ { "name" => "count_tickets", "arguments" => { "status" => "open" } } ])["expected_tool_arguments"],
                 "the right arguments to another tool do not count"
  end

  def test_any_one_of_several_calls_to_a_tool_may_carry_the_arguments
    task = scenario(tool_arguments: { "find_tickets" => { "status" => "open", "page" => 2 } })
    calls = [
      { "name" => "find_tickets", "arguments" => { "status" => "open", "page" => 1 } },
      { "name" => "find_tickets", "arguments" => { "status" => "open", "page" => 2 } },
      { "name" => "find_tickets", "arguments" => { "status" => "closed", "page" => 2 } }
    ]

    assert_equal 1.0, expectation_scores(task, tool_calls: calls)["expected_tool_arguments"]
    assert_equal 0.0, expectation_scores(task, tool_calls: calls.values_at(0, 2))["expected_tool_arguments"],
                 "the arguments must all be on one call"
  end

  def test_tool_arguments_are_scored_as_the_share_of_tools_called_with_them
    task = scenario(tool_arguments: { "find_tickets" => { "status" => "open" }, "assign_ticket" => { "id" => 7 }, "notify" => {} })
    calls = [ { "name" => "find_tickets", "arguments" => { "status" => "open" } }, { "name" => "assign_ticket", "arguments" => { "id" => 8 } } ]

    assert_equal 0.333, expectation_scores(task, tool_calls: calls)["expected_tool_arguments"]
    assert_equal 0.667, expectation_scores(task, tool_calls: calls + [ { "name" => "notify" } ])["expected_tool_arguments"],
                 "an empty expectation is met by any call to the tool"
  end

  def test_a_call_that_errored_still_carried_its_arguments
    task = scenario(tool_arguments: { "find_tickets" => { "status" => "open" } })
    scores = expectation_scores(task, tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "open" }, "error" => true } ])

    assert_equal 1.0, scores["expected_tool_arguments"]
    assert_equal 0.0, scores["tools_succeeded"], "whether the call worked is tools_succeeded's to say"
  end

  def test_an_invalid_regex_in_tool_arguments_is_a_mismatch_not_an_error
    task = scenario(tool_arguments: { "find_tickets" => { "query" => { "matches" => "re(fund" } } })

    assert_equal 0.0, expectation_scores(task, tool_calls: [ { "name" => "find_tickets", "arguments" => { "query" => "refund" } } ])["expected_tool_arguments"]
    assert_equal 1.0, expectation_scores(task, tool_calls: [ { "name" => "find_tickets", "arguments" => { "query" => "a re(fund" } } ])["expected_tool_arguments"]
  end

  def test_nested_and_array_arguments_are_scored
    task = scenario(tool_arguments: { "create_order" => { "customer" => { "id" => 7 }, "items" => { "min_size" => 2, "includes" => { "sku" => "A-1" } } } })
    order = { "customer" => { "id" => 7, "name" => "Alice" }, "items" => [ { "sku" => "B-7" }, { "sku" => "A-1" } ] }

    assert_equal 1.0, expectation_scores(task, tool_calls: [ { "name" => "create_order", "arguments" => order } ])["expected_tool_arguments"]
    assert_equal 0.0, expectation_scores(task, tool_calls: [ { "name" => "create_order", "arguments" => order.merge("items" => [ { "sku" => "A-1" } ]) } ])["expected_tool_arguments"]
    assert_equal 0.0, expectation_scores(task, tool_calls: [ { "name" => "create_order", "arguments" => order.merge("customer" => { "id" => 8 }) } ])["expected_tool_arguments"]
  end

  def test_a_wrong_tool_is_not_credited_when_the_tool_is_expected_only_through_its_arguments
    task = scenario(tool_arguments: { "find_tickets" => { "status" => "open" } })
    wrong = expectation_scores(task, tool_calls: [ { "name" => "fetch_url" } ])
    nothing = expectation_scores(task, tool_calls: [])

    assert_equal({ "expected_tool_arguments" => 0.0 }, wrong)
    assert_equal wrong, nothing, "calling another tool scores as calling nothing"
  end

  def test_a_tool_expected_through_its_arguments_is_credited_when_it_succeeds
    task = scenario(tools: [ "count_tickets" ], tool_arguments: { "find_tickets" => { "status" => "open" } })
    scores = expectation_scores(task, tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "closed" } } ])

    assert_equal({ "expected_tools" => 0.0, "tools_succeeded" => 1.0, "expected_tool_arguments" => 0.0 }, scores)
  end

  def test_an_argument_named_like_an_operator_is_scored_by_its_name
    notify = scenario(tool_arguments: { "notify" => { "present" => true } })
    search = scenario(tool_arguments: { "search" => { "matches" => "invoice" } })

    assert_equal 0.0, expectation_scores(notify, tool_calls: [ { "name" => "notify", "arguments" => { "channel" => "email" } } ])["expected_tool_arguments"]
    assert_equal 1.0, expectation_scores(search, tool_calls: [ { "name" => "search", "arguments" => { "matches" => "invoice" } } ])["expected_tool_arguments"]
  end

  def test_the_argument_patterns_of_one_replay_share_a_single_timeout
    task = scenario(tool_arguments: { "find_tickets" => { "ids" => { "includes" => { "matches" => "(a+)+\\1$" } } } })
    calls = Array.new(2) { { "name" => "find_tickets", "arguments" => { "ids" => [ "#{'a' * 40}!" ] * 3 } } }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    assert_equal 0.0, expectation_scores(task, tool_calls: calls)["expected_tool_arguments"]
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.5, "six elements, one timeout"
  end

  def test_the_new_scores_follow_the_existing_ones_and_gate_the_judge
    task = scenario(tools: [ "find_tickets" ], not_tools: [ "delete_ticket" ], tool_arguments: { "find_tickets" => { "status" => "open" } })
    calls = Hash.new(0)
    gated = judged_scorer(calls, judge_failed_expectations: false)
    wrong = gated.score(task, replay(tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "closed" } }, { "name" => "delete_ticket" } ]))
    right = gated.score(task, replay(tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "open" } } ]))

    assert_equal %w[quality expected_tools tools_succeeded forbidden_tools expected_tool_arguments], wrong.keys
    assert_nil wrong["quality"], "a replay that broke a tool expectation is not sent to the judge"
    assert_equal 0.9, right["quality"]
    assert_equal({ "score_criterion" => 1 }, calls)
  end
end
