# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsRunnerTest < ActiveSupport::TestCase
  include EvalsTestSupport

  def test_an_ungrounded_answer_fails_the_scenario_and_reaches_the_judge_for_a_tool
    task = scenario("tickets_1", "what tickets are on my plate?", group: "tickets")
    model = spec("test-model")
    recommend_prompts = []
    judge = fake_judge do |_instructions, prompt|
      recommend_prompts << prompt if prompt.include?("Detected fault")
      '{"score": 0.9, "recommendation": "Add a tool that lists the caller tickets.", ' \
        '"suggested_tool": {"name": "list_tickets", "description": "Tickets assigned to the caller"}}'
    end
    report = ActiveAgent::Evals::Runner.new(
      scenarios: [ task ], models: [ model ], judge: judge, available_tools: { "search_docs" => "Search the docs" },
      replay: ->(*) { replay(answer: "You have 3 open tickets: #412 Login bug and #388 Export timeout.", tool_calls: []) }
    ).call

    result = report.results.first
    assert_equal "failed", result.status
    assert_equal "ungrounded_answer", result.diagnosis["fault"]
    assert_equal 1, recommend_prompts.size, "the fault should reach the judge for a recommendation"
    assert_match(/ungrounded_answer/, recommend_prompts.first)
    assert_equal "list_tickets", result.diagnosis.dig("judge", "suggested_tool", "name")
    assert_includes ActiveAgent::Evals::Runner::DEFAULT_REFINE_FAULTS, "ungrounded_answer"
  end

  def test_a_closed_refine_gate_skips_the_recommendation_but_keeps_the_fault
    task = scenario("tickets_1", "what tickets are on my plate?", group: "tickets")
    recommend_prompts = []
    judge = fake_judge do |_instructions, prompt|
      recommend_prompts << prompt if prompt.include?("Detected fault")
      '{"score": 0.9, "recommendation": "Add a tool that lists the caller tickets."}'
    end
    asked = 0
    runner = ActiveAgent::Evals::Runner.new(
      scenarios: [ task ], models: [ spec("test-model") ], judge: judge, available_tools: { "search_docs" => "Search the docs" },
      replay: ->(*) { replay(answer: "You have 3 open tickets: #412 Login bug and #388 Export timeout.", tool_calls: []) },
      refine_gate: -> { asked += 1; false }
    )

    result = runner.call.results.first

    assert_equal 1, asked, "the gate is asked once, for the one refinable fault"
    assert_empty recommend_prompts
    assert_equal "ungrounded_answer", result.fault
    assert_nil result.diagnosis["judge"]
  end

  def test_context_wrapper_covers_replay_judging_and_recommendation_before_on_result
    events = []
    current = nil
    task = scenario("order_1", "Where is order ABC-123?", group: "orders")
    model = spec("test-model")
    wrapper = lambda do |scenario, spec, &evaluate|
      current = [ scenario.key, spec.label ]
      events << :enter
      evaluate.call
    ensure
      events << :leave
      current = nil
    end
    judge = fake_judge do |*|
      assert_equal [ task.key, model.label ], current
      events << :judge
      '{"score": 0.2, "recommendation": "Use the actual order status."}'
    end
    report = ActiveAgent::Evals::Runner.new(
      scenarios: [ task ], models: [ model ], judge: judge, around_evaluation: wrapper,
      replay: ->(*) { assert_equal [ task.key, model.label ], current; events << :replay; replay(answer: "It may have shipped.") },
      on_result: ->(result) { assert_nil current; assert_equal "failed", result.status; events << :result }
    ).call

    assert_equal [ :enter, :replay, :judge, :judge, :leave, :result ], events
    assert_equal 1, report.results.size
  end

  def test_wrapper_errors_propagate_and_direct_evaluate_does_not_use_the_wrapper
    task = scenario("order_1", "Where is order ABC-123?", group: "orders")
    model = spec("test-model")
    runner = ActiveAgent::Evals::Runner.new(
      scenarios: [ task ], models: [ model ],
      around_evaluation: ->(*) { raise "context unavailable" },
      replay: ->(*) { flunk "the wrapper should fail before replay" }
    )

    assert_equal "context unavailable", assert_raises(RuntimeError) { runner.call }.message
    assert runner.evaluate(task, model, replay(answer: "The order shipped.")).passed?
  end

  def test_a_wrapper_that_does_not_return_the_result_is_named_rather_than_corrupting_the_report
    task = scenario("order_1", "Where is order ABC-123?", group: "orders")
    model = spec("test-model")
    # The natural mistake: finish some work after yielding, so the wrapper
    # returns that value instead of the Result it was handed.
    trailing = []
    runner = ActiveAgent::Evals::Runner.new(
      scenarios: [ task ], models: [ model ],
      around_evaluation: lambda { |*, &evaluate| evaluate.call; trailing << :done },
      replay: ->(*) { replay(answer: "The order shipped.") },
      on_result: ->(*) { flunk "a bad wrapper return must be caught before on_result" }
    )

    error = assert_raises(ArgumentError) { runner.call }
    assert_includes error.message, "around_evaluation must return the Result"
    assert_includes error.message, "Array"
    assert_equal [ :done ], trailing
  end

  def test_successful_tool_and_content_checks_cannot_override_failing_task_completion
    [ [ 0.2, {} ], [ 0.0, { contains: [ "ABC-123" ] } ] ].each do |grade, expectations|
      task = scenario("order_1", "Where is order ABC-123?", group: "orders", tools: [ "lookup_order" ], **expectations)
      judge = fake_judge { |*| { score: grade, recommendation: "Use the actual order status." }.to_json }
      report = ActiveAgent::Evals::Runner.new(
        scenarios: [ task ], models: [ spec("test-model") ], judge: judge,
        available_tools: [ "lookup_order" ],
        replay: ->(*) { replay(answer: "ABC-123 probably shipped.", tool_calls: [ { name: "lookup_order" } ]) }
      ).call
      result = report.results.first

      assert_operator result.score, :>=, ActiveAgent::Evals::PASS_THRESHOLD
      assert_equal grade, result.scores["task_completion"]
      assert_equal "failed", result.status
      assert_equal "low_quality", result.fault
      assert_includes result.summary, "Task completion scored #{ActiveAgent::Evals::Format.score(grade)} against a pass threshold of 70%"
      assert_equal "Use the actual order status.", result.recommendation
      assert_equal 0.0, report.summary_by_model["test-model"]["pass_rate"]
      assert_equal grade, report.summary_by_model["test-model"]["avg_task_completion"]
      assert_includes report.to_markdown, "low quality"
    end
  end

  def test_task_completion_uses_the_configured_threshold_and_preserves_unscorable_fallback
    [ [ 0.8, "passed" ], [ 0.79, "failed" ], [ nil, "passed" ] ].each do |grade, status|
      judge = fake_judge { |*| { score: grade }.to_json }
      report = ActiveAgent::Evals::Runner.new(
        scenarios: [ scenario("order_1", "Where is order ABC-123?", tools: [ "lookup_order" ]) ],
        models: [ spec("test-model") ], judge: judge, threshold: 0.8,
        replay: ->(*) { replay(answer: "The order shipped.", tool_calls: [ { name: "lookup_order" } ]) }
      ).call

      assert_equal status, report.results.first.status
    end
  end

  CRITERIA = [ { "key" => "response_present", "type" => "response_present" } ].freeze

  def test_required_judge_scores_cannot_silently_pass_on_rules
    [ ->(*) { raise "judge offline" }, ->(*) { '{"score": false}' } ].each do |completion|
      report = ActiveAgent::Evals::Runner.new(
        scenarios: [ scenario("order_1", "Where is order ABC-123?", tools: [ "lookup_order" ]) ],
        models: [ spec("test-model") ], judge: fake_judge(&completion), require_judge_scores: true,
        replay: ->(*) { replay(answer: "The order shipped.", tool_calls: [ { name: "lookup_order" } ]) }
      ).call

      result = report.results.first
      assert_equal "failed", result.status
      assert_equal "judge_unavailable", result.fault
      assert_nil result.scores["task_completion"]
      assert_equal 0.0, report.summary_by_model["test-model"]["pass_rate"]
      assert_includes report.to_markdown, "judge unavailable"
    end
  end

  def test_configured_judge_criteria_gate_a_pass_the_way_task_completion_does
    # The dashboard always configures an explicit llm_judge criterion, which
    # suppresses the implicit task_completion grade — so before this, its
    # evaluations kept the dilution bug the task-completion gate fixes.
    task = scenario("order_1", "Where is order ABC-123?", group: "orders", tools: [ "lookup_order" ], contains: [ "ABC-123" ])
    criteria = [ { "key" => "quality", "type" => "llm_judge" } ]
    judge = fake_judge { |*| '{"score": 0.0, "recommendation": "Tell the customer where the order is."}' }
    report = ActiveAgent::Evals::Runner.new(
      scenarios: [ task ], models: [ spec("test-model") ], criteria: criteria, judge: judge,
      available_tools: [ "lookup_order" ],
      replay: ->(*) { replay(answer: "ABC-123 is in the system.", tool_calls: [ { name: "lookup_order" } ]) }
    ).call
    result = report.results.first

    assert_operator result.score, :>=, ActiveAgent::Evals::PASS_THRESHOLD
    assert_equal "failed", result.status
    assert_equal "low_quality", result.fault
    assert_includes result.diagnosis["summary"], "Judged quality scored 0% against a pass threshold of 70%"
  end

  def test_a_soft_grade_among_strong_ones_still_passes
    # Gating each judge criterion on its own would fail this; the gate is the
    # mean, so a suite with one soft dimension out of four stays green.
    grades = [ 0.95, 0.90, 0.85, 0.65 ].each
    criteria = %w[accuracy tone actionability completeness].map { |key| { "key" => key, "type" => "llm_judge" } }
    judge = fake_judge { |*| %({"score": #{grades.next}}) }
    report = ActiveAgent::Evals::Runner.new(
      scenarios: [ scenario ], models: [ spec("test-model") ], criteria: criteria, judge: judge,
      replay: ->(*) { replay }
    ).call

    assert_equal "passed", report.results.first.status
  end

  def test_a_replay_that_missed_its_expected_tool_is_not_judged_when_asked_and_keeps_the_judge_budget
    missed = scenario("order_1", "Where is order ABC-123?", group: "orders", tools: [ "lookup_order" ])
    ungrounded = scenario("tickets_1", "what tickets are on my plate?", group: "tickets")
    calls = Hash.new(0)
    asked = 0
    runner = ActiveAgent::Evals::Runner.new(
      scenarios: [ missed, ungrounded ], models: [ spec("test-model") ], judge: counting_judge(calls),
      available_tools: { "lookup_order" => "Find an order by number" }, judge_failed_expectations: false, judge_limit: 1,
      refine_gate: -> { asked += 1; true },
      replay: lambda { |scenario, *|
        next replay(answer: "The order shipped.", tool_calls: []) if scenario == missed

        replay(answer: "You have 3 open tickets: #412 Login bug and #388 Export timeout.", tool_calls: [])
      }
    )

    gated, refined = runner.call.results
    assert_equal false, runner.judge_failed_expectations
    assert_equal "failed", gated.status
    assert_equal "expected_tool_not_called", gated.fault
    assert_not gated.scores.key?("task_completion")
    assert_nil gated.diagnosis["judge"]
    assert_equal "ungrounded_answer", refined.fault
    assert_equal "Call the expected tool.", refined.recommendation, "the one judge_limit call is still available after the gated replay"
    assert_equal 1, asked, "the gate is asked only for the replay the judge can change"
    assert_equal({ "score_task" => 1, "recommend" => 1 }, calls)
  end

  def test_the_runner_hands_the_judge_the_replays_tool_calls
    seen = []
    judge = fake_judge { |_instructions, prompt| seen << prompt; '{"score": 0.9}' }
    ActiveAgent::Evals::Runner.new(
      scenarios: [ scenario("count_1", "How many open issues are there?", group: "backlog") ], models: [ spec("test-model") ],
      judge: judge, available_tools: [ "count_issues" ], refine_faults: false,
      replay: ->(*) { replay(answer: "There are 19.", tool_calls: [ { name: "count_issues", arguments: { status: "open" }, detail: '{"count":19}' } ]) }
    ).call

    assert_includes seen.first, %(- count_issues: {"status":"open"}\n  returned: {"count":19})
  end

  def test_a_judge_whose_score_task_takes_no_tool_calls_is_called_as_before
    legacy = Class.new do
      attr_reader :asked

      def score_task(scenario:, answer:)
        @asked = [ scenario.key, answer ]
        0.9
      end

      def label = "legacy"
    end.new

    report = ActiveAgent::Evals::Runner.new(
      scenarios: [ scenario("count_1", "How many open issues are there?", group: "backlog") ], models: [ spec("test-model") ],
      judge: legacy, refine_faults: false,
      replay: ->(*) { replay(answer: "There are 19.", tool_calls: [ { name: "count_issues" } ]) }
    ).call

    assert_equal [ "count_1", "There are 19." ], legacy.asked
    assert_equal 0.9, report.results.first.scores["task_completion"]
  end

  def test_a_replay_meeting_its_expectations_is_judged_and_refined_with_failed_ones_ungraded
    task = scenario("order_1", "Where is order ABC-123?", group: "orders", tools: [ "lookup_order" ], contains: [ "ABC-123" ])
    calls = Hash.new(0)
    report = ActiveAgent::Evals::Runner.new(
      scenarios: [ task ], models: [ spec("test-model") ], available_tools: [ "lookup_order" ], judge_failed_expectations: false,
      judge: counting_judge(calls, reply: '{"score": 0.2, "recommendation": "Quote the carrier status."}'),
      replay: ->(*) { replay(answer: "ABC-123 probably shipped.", tool_calls: [ { name: "lookup_order" } ]) }
    ).call
    result = report.results.first

    assert_equal 0.2, result.scores["task_completion"]
    assert_equal "low_quality", result.fault
    assert_equal "Quote the carrier status.", result.recommendation
    assert_equal({ "score_task" => 1, "recommend" => 1 }, calls)
  end

  def test_every_gated_replay_fails_on_an_evidence_fault_even_when_judge_scores_are_required
    order = [ "order_1", "Where is order ABC-123?" ]
    gated = {
      "expected_tool_not_called" => [ scenario(*order, tools: [ "lookup_order" ]), replay(answer: "It shipped.") ],
      "tool_error" => [ scenario(*order, tools: [ "lookup_order" ]),
                        replay(answer: "It shipped.", tool_calls: [ { name: "lookup_order", error: true, detail: "timeout" } ]) ],
      "missing_capability" => [ scenario(*order, tools: [ "lookup_order" ]), replay(answer: "I can't access the order system.") ],
      "ungrounded_answer" => [ scenario(*order, not_contains: [ "sorry" ]), replay(answer: "Sorry, you have 3 open tickets.") ],
      "forbidden_content" => [ scenario(*order, not_contains: [ "sorry" ]), replay(answer: "Sorry, it shipped.") ],
      "missing_content" => [ scenario(*order, contains: [ "ABC-123" ]), replay(answer: "It shipped.") ]
    }

    gated.each do |fault, (task, answer)|
      [ CRITERIA, CRITERIA + [ { "key" => "quality", "type" => "llm_judge" } ] ].each do |criteria|
        calls = Hash.new(0)
        report = ActiveAgent::Evals::Runner.new(
          scenarios: [ task ], models: [ spec("test-model") ], criteria: criteria, judge: counting_judge(calls),
          available_tools: [ "lookup_order" ], require_judge_scores: true, judge_failed_expectations: false,
          replay: ->(*) { answer }
        ).call
        result = report.results.first

        assert_equal "failed", result.status, fault
        assert_equal fault, result.fault
        assert_not result.scores.key?("task_completion"), fault
        assert_nil result.scores["quality"], fault
        assert_nil result.diagnosis["judge"], fault
        assert_empty calls, "#{fault} must not reach the judge"
      end
    end
  end

  def test_required_judge_scores_cover_explicit_llm_criteria_without_affecting_rules
    criteria = CRITERIA + [ { "key" => "accuracy", "type" => "llm_judge" } ]
    report = ActiveAgent::Evals::Runner.new(
      scenarios: [ scenario ], models: [ spec("test-model") ], criteria: criteria,
      require_judge_scores: true, replay: ->(*) { replay }
    ).call
    assert_equal "judge_unavailable", report.results.first.fault
    assert_equal [ "accuracy" ], report.results.first.diagnosis.dig("evidence", "unscored_criteria")

    rules = ActiveAgent::Evals::Runner.new(
      scenarios: [ scenario ], models: [ spec("test-model") ], criteria: CRITERIA,
      require_judge_scores: true, replay: ->(*) { replay }
    ).call
    assert rules.results.first.passed?
  end

  def scenarios
    [
      scenario("tickets_1", "Which open tickets mention a refund?", group: "tickets"),
      scenario("tickets_2", "Show me all tickets with no assignee", group: "tickets", tools: [ "find_tickets" ]),
      scenario("history_1", "Who changed the shipping policy?", group: "history")
    ]
  end

  def models
    ActiveAgent::Evals::ModelSpec.parse_all(%w[gpt-5-mini qwen3:8b], default_provider: "openai")
  end

  # A stand-in agent: answers with the model name, calls find_tickets only for
  # the "assignee" question on gpt, and refuses the history question on qwen.
  def replay_agent(scenario, spec)
    return Replay.new(answer: "I don't have access to change history.", duration_ms: 100) if scenario.group == "history" && spec.provider == "ollama"

    calls = scenario.prompt.include?("assignee") && spec.provider == "openai" ? [ { "name" => "find_tickets", "arguments" => { "status" => "open" } } ] : []
    Replay.new(answer: "#{spec.model} says: 12 refund requests match.", tool_calls: calls, duration_ms: 250, input_tokens: 10, output_tokens: 5, cost: 0.001)
  end

  def runner(**options)
    ActiveAgent::Evals::Runner.new(
      scenarios: scenarios, models: models, criteria: CRITERIA,
      available_tools: { "find_tickets" => "Search tickets", "fetch_url" => "Fetch a page" },
      replay: method(:replay_agent), **options
    )
  end

  def test_every_scenario_runs_once_per_model_and_results_arrive_as_they_land
    landed = []
    report = runner(on_result: ->(result) { landed << [ result.scenario.key, result.label ] }).call

    assert_equal 6, report.results.size
    assert_equal [ %w[tickets_1 gpt-5-mini], %w[tickets_1 qwen3:8b] ], landed.first(2)
    assert_equal %w[gpt-5-mini qwen3:8b], report.models.map(&:label)
    assert report.results.all? { |result| result.trial == 1 }, "a run with the default replays each scenario once"
    assert_equal 1, report.trials
  end

  def test_trials_replay_each_scenario_under_each_model_scenario_by_scenario_model_by_model
    landed = []
    report = runner(trials: 3, on_result: ->(result) { landed << [ result.scenario.key, result.label, result.trial ] }).call
    expected = scenarios.flat_map { |task| models.flat_map { |model| (1..3).map { |trial| [ task.key, model.label, trial ] } } }

    assert_equal 18, report.results.size
    assert_equal expected, landed
    assert_equal expected, report.results.map { |result| [ result.scenario.key, result.label, result.trial ] }
    assert_equal %w[tickets_1 tickets_2 history_1], report.results.map { |result| result.scenario.key }.uniq, "the keys stay as they are"
    assert_equal 3, report.trials
    assert_equal [ 9, 3 ], report.summary_by_model["gpt-5-mini"].values_at("scenarios", "unique_scenarios")
  end

  def test_trials_must_be_a_whole_number_of_one_or_more
    [ 0, 1.5, "3", nil ].each do |trials|
      error = assert_raises(ArgumentError) { runner(trials: trials) }
      assert_equal "trials must be an Integer of 1 or more, got #{trials.inspect}", error.message
    end
    assert_equal 1, runner.trials
  end

  def test_evaluate_numbers_the_result_with_the_trial_it_is_given
    answer = replay(answer: "12 refund requests match.")

    assert_equal 2, runner.evaluate(scenarios.first, models.first, answer, trial: 2).trial
    assert_equal 1, runner.evaluate(scenarios.first, models.first, answer).trial
  end

  def test_the_trial_reaches_the_result_through_a_context_wrapper
    report = runner(trials: 2, around_evaluation: ->(_scenario, _spec, &evaluate) { evaluate.call }).call
    by_pair = report.results.group_by { |result| [ result.scenario.key, result.label ] }

    assert_equal 6, by_pair.size
    assert_equal [ [ 1, 2 ] ] * 6, by_pair.values.map { |results| results.map(&:trial) }, "each scenario × model carries trials 1 and 2"
  end

  def test_trials_pool_into_a_scenarios_pass_share_in_the_comparison
    # gpt-5-mini answers tickets_1 well twice and badly the third time; the
    # share of that scenario it passed is 2 of 3, not three coin flips.
    seen = Hash.new(0)
    flaky = lambda do |scenario, spec|
      seen[[ scenario.key, spec.label ]] += 1
      next Replay.new(answer: "") if scenario.key == "tickets_1" && spec.provider == "openai" && seen[[ scenario.key, spec.label ]] == 3

      replay_agent(scenario, spec)
    end
    report = runner(trials: 3, replay: flaky).call
    summary = report.summary_by_model["gpt-5-mini"]

    assert_equal [ 9, 3, 8 ], summary.values_at("scenarios", "unique_scenarios", "passed")
    assert_equal 88.9, summary["pass_rate"], "the model's own pass rate counts every replay"
    comparison = report.comparison["models"]["gpt-5-mini"]
    assert_equal 3, comparison["scenarios"], "the comparison counts scenarios, not replays"
    assert_equal 88.9, comparison["pass_rate"], "(2/3 + 1 + 1) / 3, the same as 8/9 while every scenario has three trials; the scenario count shows the pooling"
    assert_equal 3, report.comparison["pairs"].first["scenarios"]
    assert_match(/\APassed 8 of 9 replays of 3 scenarios \(89%\)/, report.verdict["rationale"])
  end

  def test_faults_are_assigned_from_the_evidence_and_rolled_up
    report = runner.call
    by_key = report.results.group_by { |result| [ result.scenario.key, result.label ] }

    assert by_key[%w[tickets_1 gpt-5-mini]].first.passed?
    assert_equal "expected_tool_not_called", by_key[%w[tickets_2 qwen3:8b]].first.fault
    assert by_key[%w[tickets_2 gpt-5-mini]].first.passed?
    assert_equal "missing_capability", by_key[%w[history_1 qwen3:8b]].first.fault

    summary = report.summary_by_model
    assert_equal 100.0, summary["gpt-5-mini"]["pass_rate"]
    assert_equal 33.3, summary["qwen3:8b"]["pass_rate"]
    assert_equal({ "expected_tool_not_called" => 1, "missing_capability" => 1 }, summary["qwen3:8b"]["faults"])
    assert_equal 0.002, summary["qwen3:8b"]["cost"]

    faults = report.recommendations.map { |entry| entry["fault"] }
    assert_equal %w[expected_tool_not_called missing_capability], faults.sort
    assert_equal "gpt-5-mini", report.winner
    assert_equal "pass rate", report.verdict["judge"]
  end

  def test_the_suites_pass_thresholds_set_the_threshold_and_travel_onto_the_report
    thresholds = ActiveAgent::Evals::PassThresholds.new(suite: { "threshold" => 0.8, "min_pass_rate" => 0.5 }, groups: { "history" => { "gated" => false } })
    gated = runner(pass_thresholds: thresholds)
    report = gated.call

    assert_equal 0.8, gated.threshold
    assert_equal thresholds, gated.pass_thresholds
    assert_equal thresholds, report.pass_thresholds
    assert_equal thresholds.to_h, report.to_h["pass_thresholds"]
    assert_equal %w[tickets tickets history history nil nil], report.gates.map { |gate| gate.group || "nil" }
    assert report.passed?, "qwen3:8b fails tickets_2 and history_1: 1/2 tickets meets 50%, and history is not gated"
    assert_equal 0.9, runner(pass_thresholds: thresholds, threshold: 0.9).threshold, "an explicit threshold wins over the pass block"
    assert_equal ActiveAgent::Evals::PASS_THRESHOLD, runner.threshold
    assert_nil runner.pass_thresholds
    assert_not runner.call.to_h.key?("gates")
  end

  def test_a_run_with_pass_thresholds_and_judge_failed_expectations_false_gates_as_a_fully_judged_one
    thresholds = ActiveAgent::Evals::PassThresholds.new(suite: { "threshold" => 0.8, "min_pass_rate" => 0.5 }, groups: { "history" => { "gated" => false } })
    runs = [ true, false ].to_h do |flag|
      calls = Hash.new(0)
      run = runner(pass_thresholds: thresholds, judge: counting_judge(calls), judge_failed_expectations: flag)
      [ flag, [ run, run.call, calls.dup ] ]
    end
    skipping, report, calls = runs[false]
    judged = runs[true][1]

    assert_equal false, skipping.judge_failed_expectations
    assert_equal 0.8, skipping.threshold
    assert_equal thresholds, report.pass_thresholds
    assert_equal judged.results.map(&:status), report.results.map(&:status)
    assert_equal judged.gates.map(&:to_h), report.gates.map(&:to_h)
    assert_equal judged.to_h["gates"], report.to_h["gates"]
    assert report.passed?, "qwen3:8b fails tickets_2 and history_1 either way: 1/2 tickets meets 50%, and history is not gated"
    assert_equal({ "score_task" => 5, "recommend" => 1 }, calls, "tickets_2 on qwen3:8b missed find_tickets and is not judged")
    assert_equal({ "score_task" => 6, "recommend" => 2 }, runs[true][2])
  end

  def test_criterion_scores_are_cohort_maps_when_comparing_and_flat_otherwise
    comparing = runner.call.criterion_scores
    single = ActiveAgent::Evals::Runner.new(scenarios: scenarios, models: models.first(1), criteria: CRITERIA,
                                             replay: method(:replay_agent)).call.criterion_scores

    assert_equal %w[gpt-5-mini qwen3:8b], comparing["response_present"].keys
    assert_equal 1.0, comparing.dig("response_present", "gpt-5-mini", "score")
    assert_equal 0.0, comparing.dig("expected_tools", "qwen3:8b", "score")
    assert_equal 3, single["response_present"]["total"]
  end

  def test_a_replay_that_raises_becomes_an_errored_result_and_the_run_continues
    report = ActiveAgent::Evals::Runner.new(
      scenarios: scenarios.first(2), models: models.first(1),
      replay: ->(_scenario, _spec) { raise "provider down" }
    ).call

    assert_equal 2, report.results.size
    assert report.results.all?(&:errored?)
    assert_equal "run_error", report.results.first.fault
    assert_match(/provider down/, report.results.first.replay.error)
    assert_equal 2, report.summary_by_model["gpt-5-mini"]["errored"]
  end

  def test_a_hash_replay_is_accepted
    report = ActiveAgent::Evals::Runner.new(
      scenarios: scenarios.first(1), models: models.first(1),
      replay: ->(_scenario, _spec) { { answer: "12 refund requests match.", tool_calls: [ { name: "find_tickets" } ] } }
    ).call

    assert report.results.first.passed?
    assert_equal [ "find_tickets" ], report.results.first.replay.tool_names
  end

  def test_the_judge_scores_task_completion_refines_recommendations_and_writes_the_verdict
    judge = fake_judge(label: "claude-opus-5") do |instructions, prompt|
      if instructions.include?("comparing model cohorts")
        '{"winner": "qwen3:8b", "rationale": "Cheaper and just as complete."}'
      elsif instructions.include?("recommend the fix")
        '{"recommendation": "Add an audit tool.", "suggested_tool": {"name": "record_history", "description": "Who changed what"}}'
      elsif prompt.include?("Who changed the shipping policy?")
        '{"score": 0.2}'
      else
        '{"score": 0.9}'
      end
    end

    report = runner(judge: judge, instructions: "Answer from data.").call
    history_gpt = report.results.find { |result| result.scenario.key == "history_1" && result.label == "gpt-5-mini" }
    history_qwen = report.results.find { |result| result.scenario.key == "history_1" && result.label == "qwen3:8b" }

    assert_equal 0.2, history_gpt.scores["task_completion"]
    assert_equal "low_quality", history_gpt.fault
    assert_equal "Add an audit tool.", history_gpt.recommendation
    assert_equal({ "name" => "record_history", "description" => "Who changed what" }, history_gpt.suggested_tool)
    assert_equal "missing_capability", history_qwen.fault
    assert_equal "qwen3:8b", report.winner
    assert_equal "claude-opus-5", report.verdict["judge"]
    assert_includes report.recommendations.flat_map { |entry| entry["suggested_tools"] }, { "name" => "record_history", "description" => "Who changed what" }
  end

  def test_a_failing_judge_degrades_to_rule_scoring
    judge = fake_judge { |_instructions, _prompt| raise "judge offline" }

    report = runner(judge: judge).call

    assert_nil report.results.first.scores["task_completion"]
    assert_equal "pass rate", report.verdict["judge"]
  end

  def test_the_judge_grades_every_answered_replay_by_default_and_skips_the_gated_ones_when_asked
    counts = [ true, false ].to_h do |flag|
      calls = Hash.new(0)
      runner(judge: counting_judge(calls), judge_failed_expectations: flag).call
      [ flag, calls ]
    end

    # Six answered replays, two refinable faults (tickets_2 on qwen3:8b missed
    # find_tickets, history_1 on qwen3:8b refused); the gate spares the first.
    assert_equal({ "score_task" => 6, "recommend" => 2 }, counts[true])
    assert_equal({ "score_task" => 5, "recommend" => 1 }, counts[false])
  end

  def test_a_gated_run_reports_its_scores_in_the_same_key_order
    criteria = CRITERIA + [ { "key" => "quality", "type" => "llm_judge" } ]
    reports = [ true, false ].to_h do |flag|
      [ flag, runner(criteria: criteria, judge: counting_judge(Hash.new(0)), judge_failed_expectations: flag).call ]
    end
    gated = reports[false].results.find { |result| result.scenario.key == "tickets_2" && result.label == "qwen3:8b" }

    assert_equal "expected_tool_not_called", gated.fault
    assert_nil gated.scores["quality"]
    assert_equal %w[response_present quality expected_tools], gated.to_h["scores"].keys
    reports[true].to_h["results"].zip(reports[false].to_h["results"]).each do |judged, skipped|
      assert_equal judged["scores"].keys, skipped["scores"].keys, judged["scenario_key"]
    end
    JSON.parse(reports[true].to_json)["results"].zip(JSON.parse(reports[false].to_json)["results"]).each do |judged, skipped|
      assert_equal judged["scores"].keys, skipped["scores"].keys, judged["scenario_key"]
    end
  end

  def test_the_report_renders_markdown_and_json
    report = runner.call
    markdown = report.to_markdown
    parsed = JSON.parse(report.to_json)

    assert_includes markdown, "| `gpt-5-mini` | 3/3 (100%) | 100% |"
    assert_includes markdown, "**Best model: gpt-5-mini**"
    assert_includes markdown, "| `history_1` Who changed the shipping policy? | ✅ 100% | ❌ 100% missing capability | ~$0.0010 |"
    assert_includes markdown, "### ❗ missing capability\n\nScenarios: `history_1` · models: `qwen3:8b`"
    assert_equal "gpt-5-mini", parsed["verdict"]["winner"]
    assert_equal 6, parsed["results"].size
  end

  def test_the_report_renders_a_self_contained_html_page
    report = runner.call
    html = report.to_html

    assert_includes html, "<!doctype html>"
    assert_includes html, "<style>"
    assert_no_match(%r{(?:src|href)=["']https?://}i, html, "the page must not reference external assets")
    assert_includes html, "gpt-5-mini"
    assert_includes html, "Recommendations"
    assert_includes html, %(<details class="ov-row")
    assert_includes html, "Who changed the shipping policy?"
  end

  def test_html_report_escapes_answer_markup
    report = ActiveAgent::Evals::Report.new(
      results: [ ActiveAgent::Evals::Result.new(
        scenario: scenario("xss_1", "<script>alert(1)</script> in a prompt"),
        spec: spec("gpt-5-mini"),
        replay: replay(answer: "<img src=x onerror=alert(1)>"),
        scores: { "response_present" => 1.0 }, score: 1.0, status: "passed"
      ) ],
      models: [ spec("gpt-5-mini") ]
    )
    html = report.to_html

    assert_not_includes html, "<script>alert(1)</script>"
    assert_not_includes html, "<img src=x"
    assert_includes html, "&lt;script&gt;"
  end

  def test_an_argument_error_inside_the_replay_is_an_errored_result_not_an_aborted_run
    report = ActiveAgent::Evals::Runner.new(
      scenarios: scenarios.first(1), models: models,
      replay: lambda { |_scenario, spec|
        raise ArgumentError, "Invalid Ollama Chat request parameters" if spec.provider == "ollama"

        Replay.new(answer: "12 refund requests match.")
      }
    ).call

    assert_equal %w[passed errored], report.results.map(&:status)
    assert_match(/ArgumentError: Invalid Ollama/, report.results.last.replay.error)
  end

  def test_a_replay_that_returns_neither_a_replay_nor_a_hash_is_the_callers_bug
    runner = ActiveAgent::Evals::Runner.new(scenarios: scenarios.first(1), models: models.first(1), replay: ->(_scenario, _spec) { "nope" })

    assert_raises(ArgumentError) { runner.call }
  end

  def test_the_verdict_ranks_a_model_with_no_cost_estimate_after_one_with_a_known_cost
    # Both models pass everything; qwen3:8b reports no cost and gpt-5-mini
    # does. Unknown is not free, so the priced model wins the tie-break
    # whichever order the models were requested in.
    replay = lambda do |_scenario, spec|
      Replay.new(answer: "12 refund requests match.", cost: spec.provider == "openai" ? 0.001 : nil)
    end

    [ %w[qwen3:8b gpt-5-mini], %w[gpt-5-mini qwen3:8b] ].each do |names|
      specs = ActiveAgent::Evals::ModelSpec.parse_all(names, default_provider: "openai")
      report = ActiveAgent::Evals::Runner.new(scenarios: scenarios.first(1), models: specs, criteria: CRITERIA, replay: replay).call

      assert_equal 2, report.results.count(&:passed?)
      assert_nil report.summary_by_model["qwen3:8b"]["cost"]
      assert_equal "gpt-5-mini", report.winner, "models requested as #{names.join(', ')}"
    end
  end

  # Two refund scenarios both models answer the same way.
  def refund_scenarios
    [ scenario("tickets_1", "Which open tickets mention a refund?", group: "tickets"),
      scenario("tickets_3", "Which open tickets mention a refund?", group: "tickets") ]
  end

  def test_the_verdict_compares_cost_per_priced_scenario_so_an_unpriced_replay_does_not_look_free
    # Both models pass everything. gpt-5-mini is priced on both scenarios at
    # $0.001 each; qwen3:8b is priced on one at $0.0015 and not on the
    # other, so its summed cost is lower while each priced replay costs more.
    replay = lambda do |scenario, spec|
      cost = if spec.provider == "openai" then 0.001
      elsif scenario.key == "tickets_1" then 0.0015
      end
      Replay.new(answer: "12 refund requests match.", cost: cost)
    end
    specs = ActiveAgent::Evals::ModelSpec.parse_all(%w[qwen3:8b gpt-5-mini], default_provider: "openai")
    report = ActiveAgent::Evals::Runner.new(scenarios: refund_scenarios, models: specs, criteria: CRITERIA, replay: replay).call
    summary = report.summary_by_model

    assert_equal 4, report.results.count(&:passed?)
    assert_equal [ 2, 0.002 ], summary["gpt-5-mini"].values_at("priced", "cost")
    assert_equal [ 1, 0.0015 ], summary["qwen3:8b"].values_at("priced", "cost")
    assert_equal "gpt-5-mini", report.winner
    assert_equal "Passed 2 of 2 scenarios (100%) with a mean score of 100% at $0.0020.", report.verdict["rationale"]
  end

  def test_a_partially_priced_model_reads_as_an_estimate_in_the_verdict_and_the_markdown_but_not_the_judge_prompt
    replay = lambda do |scenario, spec|
      return Replay.new(answer: "") unless spec.provider == "openai"

      Replay.new(answer: "12 refund requests match.", cost: scenario.key == "tickets_1" ? 0.001 : nil)
    end
    verdict_prompts = []
    judge = fake_judge do |_instructions, prompt|
      verdict_prompts << prompt if prompt.include?("Results per model")
      '{"score": 0.9}'
    end
    specs = ActiveAgent::Evals::ModelSpec.parse_all(%w[gpt-5-mini qwen3:8b], default_provider: "openai")
    report = ActiveAgent::Evals::Runner.new(scenarios: refund_scenarios, models: specs, criteria: CRITERIA, replay: replay).call

    assert_equal "gpt-5-mini", report.winner
    # A cost over some of the replays is a lower bound: it reads as an
    # estimate, with the legend, rather than as a count of priced replays.
    assert_equal "Passed 2 of 2 scenarios (100%) with a mean score of 100% at ~$0.0010 (estimated).",
                 report.verdict["rationale"]
    assert_includes report.to_markdown, "| ~$0.0010 | ~$1.0000 | — |", "the rate per 1,000 from one replay of two is an estimate too"
    assert_includes report.to_markdown, "| — | run error ×2 |"
    assert_includes report.to_markdown, "_~ estimated from tokens × model rates_"
    assert_not_includes report.to_markdown, "scenarios priced"

    judged = ActiveAgent::Evals::Report.new(results: report.results, models: specs, judge: judge)
    judged.verdict
    assert_equal 1, verdict_prompts.size
    assert_includes verdict_prompts.first, "gpt-5-mini: pass rate 100.0%"
    assert_includes verdict_prompts.first, "gpt-5-mini: pass rate 100.0%, mean score 1.0, avg latency n/ams, cost $0.001\n"
    assert_no_match(/priced|judge/, verdict_prompts.first, "the judge is told the agent's cost alone")
  end

  def test_a_prompt_containing_a_pipe_does_not_break_the_markdown_matrix
    piped = [ scenario("s_1", "Compare A | B for price", group: "compare") ]
    report = ActiveAgent::Evals::Runner.new(scenarios: piped, models: models.first(1), replay: ->(*) { Replay.new(answer: "ok") }).call
    row = report.to_markdown.lines.find { |line| line.include?("`s_1`") }

    assert_includes row, "Compare A \\| B for price | ✅ |"
  end
end
