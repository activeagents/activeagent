# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# Grading a saved trace: every criterion of the evaluation gets a state from
# what the trace stored, the judge is asked only when it can and may be,
# each judge call is counted before it is made, and no write lands once
# another delivery holds the result.
class TraceGraderTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include TraceEvaluationHelpers

  Grader = ActionAgent::TraceGrader
  Grading = ActionAgent::TraceGrading
  Budget = ActionAgent::TraceGrading::Budget
  Result = ActionAgent::TraceEvaluationResult
  CriterionResult = ActionAgent::TraceEvaluationCriterionResult
  Policy = ActionAgent::TraceEvaluationPolicy
  Job = ActionAgent::TraceEvaluationJob

  # The agent whose trace is graded, defined for real so the test can show
  # that grading never runs it or its tool.
  class SupportAgent < ApplicationAgent
    CALLS = []

    generate_with :mock

    def reply = prompt(message: "Where is my order?")

    def lookup_order(order_id:)
      CALLS << order_id
      raise "lookup_order ran"
    end
  end

  JudgeDown = Class.new(StandardError)

  ANSWER = "Your order shipped on Tuesday."
  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  LONG_ENOUGH = { "key" => "long_enough", "type" => "min_length", "config" => { "chars" => 100 } }.freeze
  MENTIONS_SHIPPING = { "key" => "mentions_shipping", "type" => "contains", "config" => { "pattern" => "shipped" } }.freeze
  NO_REFUND = { "key" => "no_refund", "type" => "not_contains", "config" => { "pattern" => "refund" } }.freeze
  FAST = { "key" => "fast", "type" => "max_latency_ms", "config" => { "ms" => 2_000 } }.freeze
  FEW_TOKENS = { "key" => "few_tokens", "type" => "token_budget", "config" => { "output_tokens" => 500 } }.freeze
  CALLS_LOOKUP = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order" } }.freeze
  CORRECT = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "Is the answer correct?" } }.freeze
  POLITE = { "key" => "polite", "type" => "llm_judge", "config" => { "prompt" => "Is the answer polite?" } }.freeze
  LATENCY = { "key" => "latency", "type" => "trace_latency", "config" => { "max_avg_ms" => 3_000 } }.freeze
  CONTENT_CRITERIA = [ ANSWERS, LONG_ENOUGH, MENTIONS_SHIPPING, NO_REFUND, CORRECT ].freeze

  RULE_EVIDENCE = {
    response_present: %w[answer_state answer_chars met],
    min_length: %w[chars min_chars met answer_truncated],
    pattern: %w[pattern matched answer_truncated],
    latency: %w[observed_ms budget_ms met],
    tokens: %w[output_tokens budget_tokens met],
    tool: %w[tool calls matched_names errors error_signals awaiting_input min_calls max_calls],
    judge: %w[threshold model answer_chars answer_truncated prompt_shown reply],
    absent: %w[answer_state cause],
    redacted: %w[answer_state]
  }.freeze

  # A generation as the sampling runner reads one.
  Generation = Struct.new(:content, :duration_seconds, :output_tokens)

  setup do
    Result.delete_all
    Policy.delete_all
    ActionAgent::TelemetryTrace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
    ActionAgent::ProviderKey.delete_all
    SupportAgent::CALLS.clear
  end

  def loaded(trace)
    ActionAgent::TelemetryTrace.find(trace.id)
  end

  def claimed(trace, evaluation, source: "manual", policy: nil)
    Result.claim!(trace: loaded(trace), evaluation: evaluation, source: source, policy: policy).first
  end

  # Grades a new SupportAgent trace (+trace_options+ go to #reply_trace)
  # with an evaluation of +criteria+, under +judge+.
  def graded(criteria, judge: counting_judge, **trace_options)
    result = claimed(reply_trace(**trace_options), support_evaluation(support_agent, criteria))
    with_judge(judge) { Grader.call(result) }
  end

  # The one criterion row of grading +criterion+ alone.
  def decided(criterion, judge: counting_judge, **trace_options)
    graded([ criterion ], judge: judge, **trace_options).criterion_results.reload.first
  end

  def rows(result)
    result.criterion_results.reload.index_by(&:criterion_key)
  end

  # An active policy as an activation that passed its checks leaves it,
  # the provider acknowledged, without asking the judge to be ready.
  def active_policy(evaluation, **attributes)
    Policy.create!(evaluation: evaluation, judge_call_cap: 10, **attributes).tap do |policy|
      policy.update_columns(state: "active", provider_ack_at: Time.current)
    end
  end

  # An automatic result of +criteria+ on a new trace, under an active policy.
  def auto_result(criteria, **policy_attributes)
    evaluation = support_evaluation(support_agent, criteria)
    policy = active_policy(evaluation, **policy_attributes)
    [ claimed(reply_trace, evaluation, source: "auto", policy: policy), policy ]
  end

  def assert_row(row, state, score: nil, reason: nil, evidence: nil)
    assert row, "a criterion row was written"
    assert_equal state, row.state, row.detail
    if CriterionResult::SCORED_STATES.include?(state)
      assert_in_delta score, row.score.to_f, 0.0005, row.criterion_key
    else
      assert_nil row.score, row.criterion_key
    end
    reason.nil? ? assert_nil(row.reason) : assert_equal(reason, row.reason)
    assert row.detail.present?, "#{row.criterion_key} has a detail sentence"
    assert_equal evidence.sort, row.evidence.keys.sort, row.criterion_key if evidence
  end

  # A tool span appended to a trace.
  def tool_call_span(name: "lookup_order", status: "OK", **attributes)
    at = Time.current
    {
      "span_id" => SecureRandom.hex(8), "parent_span_id" => "llm-span", "name" => "tool.#{name}", "type" => "tool",
      "start_time" => at.utc.iso8601(6), "end_time" => (at + 0.03).utc.iso8601(6), "duration_ms" => 30.0, "status" => status,
      "attributes" => { "tool.name" => name }.merge(attributes.stringify_keys)
    }
  end

  # An answer as the adapter family stores a long one: cut at its limit
  # with no marker, so its full length is unknown.
  def adapter_answer(words)
    words.ljust(Grading::ADAPTER_CONTENT_LIMIT, ".")
  end

  def marked(text, total)
    "#{text}… (truncated, #{total} chars total)"
  end

  # --- each criterion type ---------------------------------------------------

  test "response_present is decided from the stored answer" do
    assert_row decided(ANSWERS), "passed", score: 1.0, evidence: RULE_EVIDENCE[:response_present]
    assert_row decided(ANSWERS, answer: marked("Your order", 120)), "passed", score: 1.0, evidence: RULE_EVIDENCE[:response_present]
    assert_row decided(ANSWERS, answer: nil), "failed", score: 0.0, evidence: RULE_EVIDENCE[:response_present]
    assert_row decided(ANSWERS, capture: false), "unscorable", reason: "content_not_captured", evidence: RULE_EVIDENCE[:absent]
    assert_row decided(ANSWERS, answer: "[REDACTED]"), "unscorable", reason: "content_redacted", evidence: RULE_EVIDENCE[:redacted]
  end

  test "min_length is decided from the stored answer" do
    assert_row decided(LONG_ENOUGH, answer: "a" * 120), "passed", score: 1.0, evidence: RULE_EVIDENCE[:min_length]

    from_marker = decided(LONG_ENOUGH, answer: marked("a" * 20, 80))
    assert_row from_marker, "passed", score: 0.8, evidence: RULE_EVIDENCE[:min_length]
    assert_equal [ 80, false, true ], from_marker.evidence.values_at("chars", "met", "answer_truncated"),
                 "a marked truncation is scored on the length the marker gives, not the 20 captured characters"

    unmarked = decided(LONG_ENOUGH, family: :adapter, answer: adapter_answer("Your order shipped"))
    assert_row unmarked, "passed", score: 1.0, evidence: %w[chars captured_chars min_chars met answer_truncated]
    assert_equal Grading::ADAPTER_CONTENT_LIMIT, unmarked.evidence["captured_chars"]

    too_short = { "key" => "very_long", "type" => "min_length", "config" => { "chars" => 5_000 } }
    assert_row decided(too_short, family: :adapter, answer: adapter_answer("Your order shipped")), "unscorable",
               reason: "content_truncated", evidence: %w[chars captured_chars min_chars answer_truncated]
    assert_row decided(LONG_ENOUGH, answer: nil), "failed", score: 0.0, evidence: RULE_EVIDENCE[:min_length]
  end

  test "contains is decided from the stored answer" do
    assert_row decided(MENTIONS_SHIPPING), "passed", score: 1.0, evidence: RULE_EVIDENCE[:pattern]
    assert_row decided(MENTIONS_SHIPPING, answer: "It is on its way."), "failed", score: 0.0, evidence: RULE_EVIDENCE[:pattern]
    assert_row decided(MENTIONS_SHIPPING, family: :adapter, answer: adapter_answer("It is on its way")), "unscorable",
               reason: "content_truncated", evidence: RULE_EVIDENCE[:pattern]
    assert_row decided(MENTIONS_SHIPPING, family: :adapter, answer: adapter_answer("It shipped")), "passed", score: 1.0
    assert_row decided(MENTIONS_SHIPPING, answer: nil), "failed", score: 0.0
  end

  test "not_contains is decided from the stored answer" do
    assert_row decided(NO_REFUND), "passed", score: 1.0, evidence: RULE_EVIDENCE[:pattern]
    assert_row decided(NO_REFUND, answer: "We sent a refund."), "failed", score: 0.0, evidence: RULE_EVIDENCE[:pattern]
    assert_row decided(NO_REFUND, family: :adapter, answer: adapter_answer("We sent a refund")), "failed", score: 0.0,
               evidence: RULE_EVIDENCE[:pattern]
    assert_row decided(NO_REFUND, family: :adapter, answer: adapter_answer("It shipped")), "unscorable",
               reason: "content_truncated", evidence: RULE_EVIDENCE[:pattern]
    assert_row decided(NO_REFUND, answer: nil), "passed", score: 1.0
  end

  test "max_latency_ms and token_budget are decided from the trace's metrics" do
    assert_row decided(FAST, duration_ms: 812.4), "passed", score: 1.0, evidence: RULE_EVIDENCE[:latency]
    assert_row decided(FAST, duration_ms: nil), "unscorable", reason: "metric_missing", evidence: %w[observed_ms budget_ms]
    assert_row decided(FEW_TOKENS, output_tokens: 96), "passed", score: 1.0, evidence: RULE_EVIDENCE[:tokens]
    assert_row decided(FEW_TOKENS, output_tokens: nil), "unscorable", reason: "metric_missing", evidence: %w[output_tokens budget_tokens]
  end

  test "token_budget is not scored on the zero counts of spans whose usage was never reported" do
    # The framework's spans, built as the instrumentation builds them when
    # the provider reports no usage or the call raises: tokens are never
    # set, so every span carries the zero counts it started with.
    [ :ok, :error ].each do |status|
      trace_id = SecureRandom.hex(16)
      trace = ActiveAgents::Telemetry::Trace.new(trace_id: trace_id, service_name: SUPPORT_SERVICE, environment: "production")
      root = ActiveAgent::Telemetry::Span.new("SupportAgent.reply", trace_id: trace_id, span_type: :root)
      root.set_attribute("agent.class", "SupportAgent")
      root.set_attribute("agent.action", "reply")
      trace.add_span(root)
      llm = root.add_span("llm.generate", span_type: :llm)
      llm.set_attribute("llm.output.message", ANSWER) if status == :ok
      [ llm, root ].each { |span| span.set_status(status).finish }

      payload = JSON.parse(JSON.generate(trace.to_h))
      assert payload["spans"].all? { |span| span["tokens"] == { "input" => 0, "output" => 0, "thinking" => 0, "total" => 0 } }

      result = claimed(store_payload(payload, {}), support_evaluation(support_agent, [ FEW_TOKENS ]))
      row = with_judge(counting_judge) { Grader.call(result) }.criterion_results.reload.first
      assert_row row, "unscorable", reason: "metric_missing", evidence: %w[output_tokens budget_tokens]
      assert_equal "unscorable", result.reload.outcome, status
    end
  end

  test "tool_called counts the tool's calls in the stored spans" do
    once = decided(CALLS_LOOKUP, capture: false)
    assert_row once, "passed", score: 1.0, evidence: RULE_EVIDENCE[:tool]
    assert_equal [ 1, [ "lookup_order" ], 0 ], once.evidence.values_at("calls", "matched_names", "errors"), "capture plays no part"

    assert_row decided(CALLS_LOOKUP, tools: []), "failed", score: 0.0, evidence: RULE_EVIDENCE[:tool]

    twice = CALLS_LOOKUP.merge("key" => "twice", "config" => { "tool" => "lookup_order", "min_calls" => 2 })
    assert_row decided(twice), "failed", score: 0.0
    at_most_once = CALLS_LOOKUP.merge("key" => "at_most_once", "config" => { "tool" => "lookup_order", "max_calls" => 1 })
    assert_row decided(at_most_once, tools: %w[lookup_order lookup_order]), "failed", score: 0.0
    assert_row decided(at_most_once), "passed", score: 1.0

    # Bounds left null or blank, as a form with empty fields sends them,
    # are not set: at least one call, and no upper bound.
    blank_bounds = CALLS_LOOKUP.merge("key" => "blank_bounds", "config" => { "tool" => "lookup_order", "min_calls" => nil, "max_calls" => "" })
    never_called = decided(blank_bounds, tools: [])
    assert_row never_called, "failed", score: 0.0
    assert_equal [ 1, nil ], never_called.evidence.values_at("min_calls", "max_calls")
    assert_row decided(blank_bounds, tools: %w[lookup_order lookup_order]), "passed", score: 1.0
  end

  test "a tool_called bound stored past validation that is not a whole number, or a max_calls below min_calls, is not decided, and the rest still are" do
    [ { "min_calls" => true }, { "max_calls" => [ 1 ] }, { "max_calls" => -1 } ].each do |bounds|
      evaluation = support_evaluation(support_agent, [ CALLS_LOOKUP, CORRECT ])
      evaluation.update_columns(criteria: [ CALLS_LOOKUP.merge("config" => { "tool" => "lookup_order" }.merge(bounds)), CORRECT ])
      judge = counting_judge

      result = with_judge(judge) { Grader.call(claimed(reply_trace, evaluation.reload)) }

      assert_row rows(result)["calls_lookup_order"], "unscorable", reason: "invalid_config", evidence: RULE_EVIDENCE[:tool]
      assert_match(/whole number/, rows(result)["calls_lookup_order"].detail)
      assert_row rows(result)["correct"], "passed", score: 0.9
      assert_equal 1, judge.prompts.size, bounds.inspect
      assert_equal [ "complete", "unscorable", 1 ], [ result.reload.status, result.outcome, result.attempts ], bounds.inspect
    end

    {
      { "min_calls" => "two", "max_calls" => 1.5 } => "min_calls and max_calls are not whole numbers",
      { "min_calls" => 3, "max_calls" => 1 } => "max_calls (1) is less than its min_calls (3)",
      { "max_calls" => 0 } => "max_calls (0) is less than its min_calls (1)"
    }.each do |bounds, sentence|
      evaluation = support_evaluation(support_agent, [ CALLS_LOOKUP ])
      evaluation.update_columns(criteria: [ CALLS_LOOKUP.merge("config" => { "tool" => "lookup_order" }.merge(bounds)) ])

      row = rows(Grader.call(claimed(reply_trace, evaluation.reload)))["calls_lookup_order"]

      assert_row row, "unscorable", reason: "invalid_config", evidence: RULE_EVIDENCE[:tool]
      assert_includes row.detail, sentence
    end
  end

  test "an errored tool call fails tool_called on either signal unless success is not required" do
    lenient = CALLS_LOOKUP.merge("key" => "lenient", "config" => { "tool" => "lookup_order", "require_success" => false })

    { span_status: "span_status", attribute: "tool_error_attribute" }.each do |signal, name|
      failed = decided(CALLS_LOOKUP, tool_error: signal)
      assert_row failed, "failed", score: 0.0
      assert_equal [ 1, [ name ] ], failed.evidence.values_at("errors", "error_signals"), name

      assert_row decided(lenient, tool_error: signal), "passed", score: 1.0
    end
    as_text = lenient.merge("key" => "lenient_text", "config" => { "tool" => "lookup_order", "require_success" => "false" })
    assert_row decided(as_text, tool_error: :span_status), "passed", score: 1.0

    awaiting = decided(CALLS_LOOKUP, tools: [], extra_spans: [ tool_call_span("tool.awaiting_input" => true) ])
    assert_row awaiting, "passed", score: 1.0
    assert_equal [ 1, 0, 1 ], awaiting.evidence.values_at("calls", "errors", "awaiting_input"),
                 "a call awaiting input counts as a call and is not an error"
  end

  test "tool_called matches a call's base name, or its full name" do
    servers = %w[mcp__orders__lookup_order mcp__billing__lookup_order]

    by_base = decided(CALLS_LOOKUP, tools: servers)
    assert_row by_base, "passed", score: 1.0
    assert_equal [ 2, servers ], by_base.evidence.values_at("calls", "matched_names")

    one_server = CALLS_LOOKUP.merge("key" => "orders_lookup", "config" => { "tool" => "mcp__orders__lookup_order", "max_calls" => 1 })
    by_name = decided(one_server, tools: servers)
    assert_row by_name, "passed", score: 1.0
    assert_equal [ 1, [ "mcp__orders__lookup_order" ] ], by_name.evidence.values_at("calls", "matched_names")
  end

  test "llm_judge takes the judge's score" do
    passed = decided(CORRECT, judge: counting_judge(score: 0.9))
    assert_row passed, "passed", score: 0.9, evidence: RULE_EVIDENCE[:judge]
    assert_equal [ 0.7, "claude-haiku-4-5", ANSWER.length, false, false ],
                 passed.evidence.values_at("threshold", "model", "answer_chars", "answer_truncated", "prompt_shown")
    assert_equal '{"score":0.9}', passed.evidence["reply"]

    assert_row decided(CORRECT, judge: counting_judge(score: 0.4)), "failed", score: 0.4, evidence: RULE_EVIDENCE[:judge]
  end

  test "criteria that do not apply to one trace are not_applicable" do
    assert_row decided(LATENCY), "not_applicable", reason: "window_aggregate"

    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    evaluation.update_columns(criteria: [ ANSWERS, { "key" => "sentiment", "type" => "sentiment_score" } ])
    result = with_judge(counting_judge) { Grader.call(claimed(reply_trace, evaluation.reload)) }

    assert_row rows(result)["sentiment"], "not_applicable", reason: "unsupported_type"
    assert_equal "passed", result.outcome
  end

  # --- slopes ----------------------------------------------------------------

  test "slope criteria pass inside the stated tolerance and say so" do
    latency = { "key" => "latency_600", "type" => "max_latency_ms", "config" => { "ms" => 600 } }
    tokens = { "key" => "tokens_100", "type" => "token_budget", "config" => { "output_tokens" => 100 } }
    length = { "key" => "length_100", "type" => "min_length", "config" => { "chars" => 100 } }

    expectations = [
      [ latency, { duration_ms: 600 }, "passed", true ], [ latency, { duration_ms: 601 }, "passed", false ],
      [ latency, { duration_ms: 857 }, "passed", false ], [ latency, { duration_ms: 858 }, "failed", false ],
      [ tokens, { output_tokens: 100 }, "passed", true ], [ tokens, { output_tokens: 101 }, "passed", false ],
      [ tokens, { output_tokens: 142 }, "passed", false ], [ tokens, { output_tokens: 143 }, "failed", false ],
      [ length, { answer: "a" * 100 }, "passed", true ], [ length, { answer: "a" * 99 }, "passed", false ],
      [ length, { answer: "a" * 70 }, "passed", false ], [ length, { answer: "a" * 69 }, "failed", false ]
    ]
    expectations.each do |criterion, trace_options, state, met|
      row = decided(criterion, **trace_options)
      label = "#{criterion['key']} #{trace_options.values.first.to_s.length > 5 ? "#{trace_options[:answer].length} chars" : trace_options.values.first}"

      assert_equal state, row.state, label
      assert_equal met, row.evidence["met"], label
      next if met

      observed = trace_options[:duration_ms] || trace_options[:output_tokens] || trace_options[:answer].length
      bar = criterion["config"].values.first
      assert_includes row.detail, observed.to_s, label
      assert_includes row.detail, bar.to_s, label
    end

    assert_in_delta 0.7, decided(latency, duration_ms: 857).score.to_f, 0.0005, "600 / 857 is 0.7002"

    # 600 / 857.4 is 0.69979: failed, and stored below the pass mark rather
    # than rounded up to it.
    just_under = decided(latency, duration_ms: 857.4)
    assert_equal "failed", just_under.state
    assert_equal BigDecimal("0.699"), just_under.score.to_d
  end

  # --- the sampling runner's formulas ----------------------------------------

  test "rule scores are the sampling runner's" do
    rules = [
      ANSWERS, { "key" => "min_40", "type" => "min_length", "config" => { "chars" => 40 } }, MENTIONS_SHIPPING, NO_REFUND,
      { "key" => "fast_600", "type" => "max_latency_ms", "config" => { "ms" => 600 } },
      { "key" => "tokens_80", "type" => "token_budget", "config" => { "output_tokens" => 80 } }
    ]
    evaluation = support_evaluation(support_agent, rules)
    runner = ActionAgent::EvaluationRunnerService.new(evaluation)
    samples = [
      { answer: ANSWER, duration_ms: 812.4, output_tokens: 96 },
      { answer: "We sent a refund for the late order, which never shipped at all.", duration_ms: 450.0, output_tokens: 40 },
      { answer: nil, duration_ms: 2_400.0, output_tokens: 300 }
    ]

    samples.each do |sample|
      result = Grader.call(claimed(reply_trace(**sample), evaluation))
      generation = Generation.new(sample[:answer], sample[:duration_ms] / 1000.0, sample[:output_tokens])

      rules.each do |criterion|
        expected = runner.send(:score_sample, criterion, generation)
        row = rows(result)[criterion["key"]]
        assert_in_delta expected, row.score.to_f, 0.0005, "#{criterion['key']} on #{sample[:answer].inspect}"
        assert_equal expected >= 0.7 ? "passed" : "failed", row.state, "#{criterion['key']} on #{sample[:answer].inspect}"
      end
    end

    truncated = Grader.call(claimed(reply_trace(answer: marked("a" * 10, 30)), evaluation))
    assert_in_delta [ 30 / 40.0, 1.0 ].min, rows(truncated)["min_40"].score.to_f, 0.0005, "the formula on the marker's length"
    assert_in_delta 0.25, runner.send(:score_sample, rules[1], Generation.new("a" * 10)), 0.0005, "not on the captured text"
  end

  test "the judge is asked what a sampling run asks" do
    agent = support_agent
    evaluation = support_evaluation(agent, [ CORRECT ])
    context = ActionAgent::AgentContext.create!(contextable: agent, agent_name: "SupportAgent", action_name: "reply")
    context.generations.create!(content: ANSWER, model: "gpt-4o-mini", provider: "openai", input_tokens: 240, output_tokens: 96,
                                duration_seconds: 0.8, finish_reason: "stop")

    sampling = counting_judge
    run = with_judge(sampling, on: ActionAgent::EvaluationRunnerService) { ActionAgent::EvaluationRunnerService.call(evaluation) }
    assert_equal "complete", run.status

    grading = counting_judge
    with_judge(grading) { Grader.call(claimed(reply_trace(answer: ANSWER), evaluation)) }

    assert_equal 1, sampling.prompts.size
    assert_includes sampling.prompts.first, ANSWER
    assert_equal sampling.prompts, grading.prompts
    assert_equal sampling.instructions, grading.instructions
  end

  # --- outcome ---------------------------------------------------------------

  test "the outcome follows the rule and the score is the mean of the scored criteria" do
    passed = graded([ ANSWERS, LATENCY, CALLS_LOOKUP ])
    assert_equal [ "passed", 1.0 ], [ passed.outcome, passed.score.to_f ], "not_applicable decides nothing"
    assert_equal "complete", passed.status
    assert passed.completed_at.present?
    assert_nil passed.lease_token

    failed = graded([ ANSWERS, LONG_ENOUGH, CORRECT ], judge: counting_judge(score: 0.9))
    assert_equal "failed", failed.outcome
    assert_in_delta ((1.0 + 0.3 + 0.9) / 3).round(3), failed.score.to_f, 0.0001

    errored = graded([ ANSWERS, CORRECT ], judge: counting_judge(raises: JudgeDown))
    assert_equal [ "error", 1.0 ], [ errored.outcome, errored.score.to_f ]

    unscorable = graded([ CALLS_LOOKUP, ANSWERS ], capture: false)
    assert_equal [ "unscorable", 1.0 ], [ unscorable.outcome, unscorable.score.to_f ]

    nothing_scored = graded([ ANSWERS ], capture: false)
    assert_nil nothing_scored.score
  end

  # --- what the grade reads and runs -----------------------------------------

  test "grading runs neither the agent nor its tools" do
    events = []
    subscription = ActiveSupport::Notifications.subscribe("process.active_agent") { |*, payload| events << payload[:agent] }

    SupportAgent.reply.generate_now
    assert_equal [ SupportAgent.name ], events, "control: running the agent is seen"
    events.clear

    agent = ActionAgent::Agent.create!(name: "Support probe", agent_class_name: SupportAgent.name, provider: "mock", model: "mock-model")
    evaluation = support_evaluation(agent, [ ANSWERS, CALLS_LOOKUP, CORRECT ])
    result = claimed(reply_trace(agent_class: SupportAgent.name), evaluation)
    runs = ActionAgent::AgentRun.count
    ActiveAgent::Telemetry.tracer.flush
    traces = ActionAgent::TelemetryTrace.count
    judge = counting_judge

    ActionAgent::AgentExecutionService.stub(:new, ->(*) { flunk "grading started an agent run" }) do
      with_judge(judge) { Grader.call(result) }
    end
    ActiveAgent::Telemetry.tracer.flush

    assert_equal "passed", result.reload.outcome
    assert_equal 1, judge.prompts.size
    assert_empty events
    assert_empty SupportAgent::CALLS
    assert_equal runs, ActionAgent::AgentRun.count
    assert_equal traces, ActionAgent::TelemetryTrace.count
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
  end

  test "missing content is unscorable, not a fail" do
    judge = counting_judge
    off = graded(CONTENT_CRITERIA + [ CALLS_LOOKUP, FAST ], judge: judge, capture: false)
    CONTENT_CRITERIA.each do |criterion|
      row = rows(off)[criterion["key"]]
      assert_row row, "unscorable", reason: "content_not_captured"
      assert_equal "capture_off", row.evidence["cause"]
    end
    assert_empty judge.prompts
    assert_equal "passed", rows(off)["calls_lookup_order"].state
    assert_equal "passed", rows(off)["fast"].state

    dashboard_agent = mirrored_support_agent
    dashboard = Grader.call(claimed(dashboard_run_trace(agent: dashboard_agent), support_evaluation(dashboard_agent, [ ANSWERS ])))
    assert_row rows(dashboard)["answers"], "unscorable", reason: "content_not_captured"
    assert_match(/dashboard/, rows(dashboard)["answers"].detail)

    errored = graded([ ANSWERS ], answer: nil, status: "ERROR", llm_status: "ERROR")
    assert_row rows(errored)["answers"], "unscorable", reason: "content_not_captured"
    assert_match(/did not finish/, rows(errored)["answers"].detail)

    judge = counting_judge
    empty = graded([ ANSWERS, LONG_ENOUGH, CORRECT ], judge: judge, answer: nil)
    assert_row rows(empty)["answers"], "failed", score: 0.0
    assert_row rows(empty)["long_enough"], "failed", score: 0.0
    assert_row rows(empty)["correct"], "unscorable", reason: "answer_empty"
    assert_empty judge.prompts

    assert_row rows(graded([ FAST ], duration_ms: nil))["fast"], "unscorable", reason: "metric_missing"
  end

  test "an earlier model call's text is not graded when the last call failed" do
    at = 5.seconds.from_now
    failed_call = {
      "span_id" => SecureRandom.hex(8), "parent_span_id" => "outside-the-root", "name" => "llm.generate", "type" => "llm",
      "start_time" => at.utc.iso8601(6), "end_time" => (at + 0.5).utc.iso8601(6), "status" => "ERROR", "attributes" => {}
    }
    judge = counting_judge

    result = graded([ ANSWERS, CORRECT ], judge: judge, answer: "Let me look that order up for you.", status: "ERROR",
                    extra_spans: [ failed_call ])

    [ "answers", "correct" ].each do |key|
      assert_row rows(result)[key], "unscorable", reason: "content_not_captured"
      assert_equal "generation_failed", rows(result)[key].evidence["cause"]
    end
    assert_empty judge.prompts
    assert_equal "unscorable", result.reload.outcome
  end

  test "the provider SDK's llm span nested in the framework's is graded as the same model call" do
    payload = reply_payload
    outer = payload["spans"].find { |span| span["type"] == "llm" }
    payload["spans"] << outer.merge("span_id" => SecureRandom.hex(8), "parent_span_id" => outer["span_id"], "name" => "chat",
                                    "start_time" => (Time.zone.parse(outer["start_time"]) + 0.001).utc.iso8601(6), "attributes" => {})
    judge = counting_judge

    result = claimed(store_payload(payload, {}), support_evaluation(support_agent, [ ANSWERS, MENTIONS_SHIPPING, CORRECT ]))
    with_judge(judge) { Grader.call(result) }

    assert_equal %w[passed passed passed], rows(result).values_at("answers", "mentions_shipping", "correct").map(&:state)
    assert_equal 1, judge.prompts.size
  end

  test "redacted content is unscorable" do
    [ "[REDACTED]", "Your order [FILTERED] shipped on Tuesday." ].each do |answer|
      judge = counting_judge
      result = graded(CONTENT_CRITERIA, judge: judge, answer: answer)

      CONTENT_CRITERIA.each { |criterion| assert_row rows(result)[criterion["key"]], "unscorable", reason: "content_redacted" }
      assert_empty judge.prompts, answer
    end
  end

  # --- the judge -------------------------------------------------------------

  test "a failed judge call is its own state" do
    raised = graded([ CORRECT ], judge: counting_judge(raises: JudgeDown.new("provider said token sk-abc123 was refused")))
    row = rows(raised)["correct"]
    assert_row row, "judge_error", reason: "judge_call_failed", evidence: %w[error_class]
    assert_equal JudgeDown.name, row.evidence["error_class"]
    assert_includes row.detail, JudgeDown.name
    assert_not_includes row.detail, "sk-abc123"
    assert_equal "error", raised.outcome

    unusable = graded([ CORRECT ], judge: counting_judge(reply: "I would rather not say."))
    assert_row rows(unusable)["correct"], "judge_error", reason: "judge_response_unusable"
    assert_equal "I would rather not say.", rows(unusable)["correct"].evidence["reply"]
    assert_equal "error", unusable.outcome

    failed_elsewhere = graded([ LONG_ENOUGH, CORRECT ], judge: counting_judge(raises: JudgeDown))
    assert_equal "failed", failed_elsewhere.outcome
  end

  test "the judge call is counted before it is made" do
    recorded = []
    previous = ActionAgent.usage_recorder
    ActionAgent.usage_recorder = ->(owner, kind, quantity) { recorded << [ owner, kind, quantity ] }

    # A cost cap holds only with a priced judge model.
    evaluation = support_evaluation(support_agent, [ CORRECT ], judge_model: "claude-haiku-4-5")
    policy = active_policy(evaluation, cost_cap_usd: 1)
    result = claimed(reply_trace, evaluation, source: "auto", policy: policy)
    with_judge(counting_judge(raises: JudgeDown)) { Grader.call(result) }

    assert_equal 1, result.reload.judge_calls
    assert_equal 1, policy.reload.period_judge_calls
    assert_equal [ [ support_agent.owner, :trace_evaluation, 1 ] ], recorded

    # The call that raised reported no usage, though it may have been
    # billed: it is an unpriced call, and the cost cap closes on it.
    assert_equal [ 1, nil ], [ result.judge_unpriced_calls, result.judge_cost_usd ]
    assert_equal [ 1, 0.0 ], [ policy.period_unpriced_calls, policy.period_cost_usd.to_f ]
    assert_equal :exhausted, Budget.reserve_call(policy)

    recorded.clear
    graded([ ANSWERS, CALLS_LOOKUP ])
    assert_empty recorded, "a grading that asks nobody records nothing"
  ensure
    ActionAgent.usage_recorder = previous
  end

  test "a result never makes more than twelve judge calls" do
    limit = Grading::MAX_JUDGE_CALLS_PER_RESULT
    evaluation = support_evaluation(support_agent, [ CORRECT ])
    spent = claimed(reply_trace, evaluation)
    CriterionResult.create!(result: spent, position: 0, criterion_key: "correct", criterion_type: "llm_judge", state: "judge_error",
                            reason: "judge_call_failed", detail: "The judge call failed (JudgeDown).", evidence: { "error_class" => "JudgeDown" })
    spent.update_columns(judge_calls: limit)
    judge = counting_judge

    with_judge(judge) { Grader.call(spent) }

    assert_row rows(spent)["correct"], "judge_error", reason: "judge_call_failed"
    assert_empty judge.prompts
    assert_equal [ limit, "complete", "error" ], [ spent.reload.judge_calls, spent.status, spent.outcome ]

    fresh = claimed(reply_trace, evaluation)
    fresh.update_columns(judge_calls: limit)
    with_judge(judge) { Grader.call(fresh) }
    assert_row rows(fresh)["correct"], "unscorable", reason: "per_result_limit"
    assert_empty judge.prompts
    assert_equal limit, fresh.reload.judge_calls
  end

  test "the real judge class is not traced" do
    evaluation = support_evaluation(support_agent, [ CORRECT ])
    result = claimed(reply_trace, evaluation)
    previous = enable_local_telemetry
    ActionAgent::TelemetryTrace.where.not(id: result.telemetry_trace_id).delete_all
    events = []
    subscription = ActiveSupport::Notifications.subscribe("prompt.active_agent") { |*, payload| events << payload }

    assert_no_enqueued_jobs do
      grader = Grader.new(evaluation)
      with_judge_provider(:mock, on: Grader) do
        instrument(grader.send(:judge_class))
        grader.grade(result)
      end
      ActiveAgent::Telemetry.tracer.flush
    end

    assert_equal [ 1, "complete" ], [ result.reload.judge_calls, result.status ]
    assert_empty events
    assert_not ActionAgent::TelemetryTrace.exists?(agent_class: ActionAgent::EvaluationRunnerService::JUDGE_AGENT_NAME)

    # Control: the parent's own judge, asked under the same provider, is
    # traced, so the absence above is the opt-out's doing.
    runner = ActionAgent::EvaluationRunnerService.new(evaluation)
    with_judge_provider(:mock, on: ActionAgent::EvaluationRunnerService) do
      instrument(runner.send(:judge_class))
      runner.send(:judge_generate, :score, message: "m", instructions: "i")
    end
    ActiveAgent::Telemetry.tracer.flush

    assert_operator events.size, :>=, 1
    assert_equal 1, ActionAgent::TelemetryTrace.where(agent_class: ActionAgent::EvaluationRunnerService::JUDGE_AGENT_NAME).count
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
    restore_telemetry(previous) if previous
  end

  test "the judge runs untraced, without retries and with a timeout" do
    evaluation = support_evaluation(support_agent, [ CORRECT ], judge_model: "claude-haiku-4-5")

    ActiveAgent.stub(:configuration, { anthropic: { access_token: "synthetic" } }) do
      options = Grader.new(evaluation).send(:judge_class).prompt_options

      assert_equal [ false, 0, Grading::JUDGE_TIMEOUT, "claude-haiku-4-5" ], options.values_at(:instrumentation, :max_retries, :timeout, :model)
    end
  end

  test "no judge without the opt-out" do
    judge = counting_judge
    Grading.stub(:untraced_judge_supported?, false) do
      assert_row decided(CORRECT, judge: judge), "unscorable", reason: "judge_unavailable"
    end
    assert_empty judge.prompts

    without_credentials = ActiveAgent.stub(:configuration, {}) do
      Grader.call(claimed(reply_trace, support_evaluation(support_agent, [ CORRECT ])))
    end
    assert_row rows(without_credentials)["correct"], "unscorable", reason: "judge_unavailable"

    local = with_judge_provider(:claude_code, on: Grader) do
      Grader.call(claimed(reply_trace, support_evaluation(support_agent, [ CORRECT ])))
    end
    assert_row rows(local)["correct"], "unscorable", reason: "judge_unavailable"
  end

  test "judge_status says whether the judge is needed, ready, priced and whose key it uses" do
    agent = support_agent
    rules = support_evaluation(agent, [ ANSWERS ])
    judged = support_evaluation(agent, [ CORRECT ])

    assert_equal false, Grader.judge_status(rules)[:needed]
    assert_equal true, Grader.judge_status(judged)[:needed]
    with_judge(counting_judge) { assert Grader.judge_status(judged)[:ready] }

    unavailable = ActiveAgent.stub(:configuration, {}) { Grader.judge_status(judged) }
    assert_equal false, unavailable[:ready]
    assert unavailable[:reason].present?
    assert_nil unavailable[:credentials]

    assert_not_equal "default", ActionAgent::ModelPricing.rate_detail("claude-haiku-4-5", provider: :anthropic)[:source]
    priced = support_evaluation(agent, [ CORRECT ], judge_model: "claude-haiku-4-5")
    status = with_judge(counting_judge) { Grader.judge_status(priced) }
    assert_equal [ true, "anthropic", "claude-haiku-4-5", "evaluation", true ],
                 status.values_at(:ready, :provider, :model, :model_source, :priced)

    assert_equal "default", ActionAgent::ModelPricing.rate_detail(UNPRICED_MODEL, provider: :anthropic)[:source]
    unpriced = support_evaluation(agent, [ CORRECT ], judge_model: UNPRICED_MODEL)
    assert_equal false, with_judge(counting_judge) { Grader.judge_status(unpriced)[:priced] }

    ActionAgent::ProviderKey.create!(provider: "anthropic", credential: "sk-ant-synthetic")
    assert_equal "owner", ActiveAgent.stub(:configuration, {}) { Grader.judge_status(judged)[:credentials] }
    ActionAgent::ProviderKey.delete_all
    assert_equal "host", ActiveAgent.stub(:configuration, { anthropic: { access_token: "synthetic" } }) { Grader.judge_status(judged)[:credentials] }

    stranded = support_evaluation(agent, [ CORRECT ], judge_model: "openai/gpt-4o-mini")
    raising = ActiveAgent.stub(:configuration, { anthropic: { access_token: "synthetic" } }) do
      assert_raises(ArgumentError) { Grader.new(stranded).judge_provider }
      Grader.judge_status(stranded)
    end
    assert_equal [ false, nil, nil ], raising.values_at(:ready, :provider, :credentials)
    assert_match(/No credentials for judge provider/, raising[:reason])

    unchecked = Grading.stub(:untraced_judge_supported?, -> { raise NameError, "uninitialized constant" }) do
      with_judge(counting_judge) { Grader.judge_status(judged) }
    end
    assert_equal false, unchecked[:ready]
    assert_includes unchecked[:reason], "NameError"
  end

  # activeagent does not autoload its providers, and this process loaded
  # them long ago, so a fresh Ruby boots the app (eager loading off, as in
  # development or a job worker) and asks before anything loaded an agent.
  OPT_OUT_SCRIPT = <<~RUBY
    require "bundler/setup"
    require #{File.expand_path('../../test/dummy/config/environment', __dir__).inspect}
    (puts "providers-preloaded"; exit) if defined?(ActiveAgent::Providers::BaseProvider)
    puts ActionAgent::TraceGrading.untraced_judge_supported?
  RUBY

  test "the opt-out check loads the provider it reads" do
    output = IO.popen([ RbConfig.ruby, "-e", OPT_OUT_SCRIPT ], err: [ :child, :out ], &:read)

    assert_predicate $?, :success?, output
    skip "the app loaded its providers at boot; the order under test cannot occur" if output.include?("providers-preloaded")
    assert_equal "true", output.lines.last.to_s.strip, output
  end

  test "the host quota can deny the judge" do
    asked = 0
    previous = ActionAgent.quota_checker
    ActionAgent.quota_checker = lambda do |_owner, kind|
      asked += 1 if kind == :trace_evaluation
      kind == :trace_evaluation ? "Over the plan's judge allowance" : nil
    end
    judge = counting_judge

    denied = graded([ CORRECT, POLITE ], judge: judge)
    assert_row rows(denied)["correct"], "unscorable", reason: "quota_denied"
    assert_includes rows(denied)["correct"].detail, "Over the plan's judge allowance"
    assert_row rows(denied)["polite"], "unscorable", reason: "quota_denied"
    assert_equal 1, asked, "the quota is asked once per grading"
    assert_empty judge.prompts

    ActionAgent.quota_checker = ->(*) { raise "quota service down" }
    logged = []
    raised = Rails.logger.stub(:error, ->(message = nil) { logged << message.to_s }) { graded([ CORRECT ], judge: judge) }
    assert_row rows(raised)["correct"], "unscorable", reason: "quota_denied"
    assert_includes rows(raised)["correct"].detail, Grading::QUOTA_CHECK_FAILED
    assert_equal 1, logged.count { |line| line.include?("quota") }
    assert_empty judge.prompts
  ensure
    ActionAgent.quota_checker = previous
  end

  # --- versions and traces ---------------------------------------------------

  test "a changed evaluation is not graded under the old version" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CORRECT ])
    trace = reply_trace
    result = claimed(trace, evaluation)
    evaluation.update!(criteria: [ ANSWERS, CORRECT.merge("config" => { "prompt" => "Does the answer name the shipping day?" }) ])
    judge = counting_judge

    with_judge(judge) { Job.perform_now(result.id) }

    result.reload
    assert_equal "complete", result.status
    result.criterion_results.each { |row| assert_row row, "unscorable", reason: "evaluation_changed" }
    assert_equal 2, result.criterion_results.size
    assert_empty judge.prompts

    again, created = Result.claim!(trace: loaded(trace), evaluation: evaluation.reload, source: "manual")
    assert created, "a grade of the new version is a second result"
    assert_not_equal result.id, again.id
  end

  test "a trace that is no longer the agent's is unavailable" do
    agent = mirrored_support_agent
    trace = reply_trace
    result = claimed(trace, support_evaluation(agent, [ ANSWERS, CALLS_LOOKUP ]))
    trace.update_columns(agent_class: "BillingAgent")

    Grader.call(result)

    result.criterion_results.reload.each { |row| assert_row row, "unscorable", reason: "trace_unavailable" }
    assert_equal [ "complete", "unscorable" ], [ result.reload.status, result.outcome ]
  end

  test "fingerprints ignore the order of keys" do
    spans = [ { "span_id" => "a", "attributes" => { "llm.model" => "gpt-4o-mini", "agent.class" => "SupportAgent" }, "type" => "root" } ]
    reordered = [ { "type" => "root", "attributes" => { "agent.class" => "SupportAgent", "llm.model" => "gpt-4o-mini" }, "span_id" => "a" } ]
    trace = ActionAgent::TelemetryTrace.new(spans: spans)

    assert_equal Grading.fingerprint(trace), Grading.fingerprint(ActionAgent::TelemetryTrace.new(spans: reordered))
    assert_not_equal Grading.fingerprint(trace), Grading.fingerprint(ActionAgent::TelemetryTrace.new(spans: spans + spans)),
                     "the spans themselves still count, in order"
  end

  # --- retries and leases ----------------------------------------------------

  test "a live lease is waited for, and an expired one reclaimed" do
    evaluation = support_evaluation(support_agent, [ CORRECT, POLITE ])
    result = claimed(reply_trace, evaluation)
    expiry = 4.minutes.from_now.change(usec: 0)
    result.update_columns(status: "running", lease_token: "another-delivery", lease_expires_at: expiry, attempts: 1)
    CriterionResult.create!(result: result, position: 0, criterion_key: "correct", criterion_type: "llm_judge", state: "passed",
                            score: 0.9, detail: "The judge scored the answer 0.9.", evidence: {})
    judge = counting_judge

    assert_enqueued_with(job: Job, args: [ result.id ], at: expiry) do
      with_judge(judge) { Grader.call(result) }
    end
    assert_equal [ "running", "another-delivery", 1 ], [ result.reload.status, result.lease_token, result.attempts ]
    assert_equal 1, result.criterion_results.count
    assert_empty judge.prompts

    travel 6.minutes do
      with_judge(judge) { Grader.call(result) }
    end

    assert_equal 1, judge.prompts.size
    assert_includes judge.prompts.first, POLITE["config"]["prompt"]
    assert_equal [ "complete", "passed", 2 ], [ result.reload.status, result.outcome, result.attempts ]
  end

  test "writes under a lost lease change nothing" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CORRECT, POLITE ])
    result = claimed(reply_trace, evaluation)
    taken_over = lambda do |_message|
      Result.where(id: result.id).update_all(lease_token: "another-delivery", lease_expires_at: 5.minutes.from_now)
    end
    judge = counting_judge(on_prompt: taken_over)

    with_judge(judge) { Grader.call(result) }

    result.reload
    assert_equal [ "running", "another-delivery", nil ], [ result.status, result.lease_token, result.outcome ]
    assert_equal 1, result.judge_calls, "the call was counted while the lease was held"
    assert_equal [ 0, 0, nil, 0 ], [ result.judge_input_tokens, result.judge_output_tokens, result.judge_cost_usd, result.judge_unpriced_calls ]
    assert_equal [ "answers" ], result.criterion_results.map(&:criterion_key), "the judge criterion was not written"
    assert_equal 1, judge.prompts.size, "the grading stopped"
    assert_nil result.completed_at

    # A criterion row is fenced on its own as well: under a token the result
    # no longer holds, it is not written.
    stale = Grader.new(evaluation)
    stale.instance_variable_set(:@result, result)
    stale.instance_variable_set(:@token, "the-lost-token")
    catch(:stop) { stale.send(:write_row!, 1, CORRECT, "passed", 0.9, nil, "The judge scored the answer 0.9.", {}) }
    assert_equal [ "answers" ], result.criterion_results.reload.map(&:criterion_key)
  end

  test "the fourth claim closes the result" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CALLS_LOOKUP, CORRECT ])
    result = claimed(reply_trace, evaluation)
    result.update_columns(attempts: Grading::MAX_ATTEMPTS)
    judge = counting_judge

    with_judge(judge) { Grader.call(result) }

    assert_equal [ "complete", "unscorable" ], [ result.reload.status, result.outcome ]
    assert_row rows(result)["answers"], "passed", score: 1.0
    assert_row rows(result)["calls_lookup_order"], "passed", score: 1.0
    assert_row rows(result)["correct"], "unscorable", reason: "attempts_exhausted"
    assert_empty judge.prompts

    broken = claimed(reply_trace, evaluation)
    broken.update_columns(attempts: Grading::MAX_ATTEMPTS)
    Grading::Inputs.stub(:new, ->(*) { raise "the trace could not be read" }) do
      with_judge(judge) { Grader.call(broken) }
    end

    assert_equal "complete", broken.reload.status
    broken.criterion_results.each do |row|
      assert_row row, "unscorable", reason: "attempts_exhausted"
      assert_equal "RuntimeError", row.evidence["error_class"]
    end
    assert_equal 3, broken.criterion_results.size
    assert_empty judge.prompts
  end

  test "a job that raises gives the result back" do
    result = claimed(reply_trace, support_evaluation(support_agent, [ ANSWERS ]))

    freeze_time do
      Grading::Inputs.stub(:new, ->(*) { raise "boom" }) do
        assert_enqueued_with(job: Job, args: [ result.id ], at: 30.seconds.from_now) { Job.perform_now(result.id) }
      end
    end

    assert_equal [ "pending", nil, nil, 1 ], [ result.reload.status, result.lease_token, result.lease_expires_at, result.attempts ]
    assert_nothing_raised { Job.perform_now(result.id + 1_000) }
  end

  # --- the budget ------------------------------------------------------------

  test "the budget holds inside a grading" do
    result, policy = auto_result([ ANSWERS, CORRECT, POLITE ], judge_call_cap: 1)
    judge = counting_judge

    with_judge(judge) { Grader.call(result) }

    assert_row rows(result)["correct"], "passed", score: 0.9
    assert_row rows(result)["polite"], "unscorable", reason: "budget_exhausted"
    assert_equal 1, result.reload.judge_calls, "the count taken for the refused call was given back"
    assert_equal 1, policy.reload.period_judge_calls
    assert_equal 1, judge.prompts.size
    assert_equal "unscorable", result.outcome
  end

  test "a paused policy gives the result back between judge calls, and resuming finishes it" do
    result, policy = auto_result([ ANSWERS, CORRECT, POLITE ])
    calls = 0
    judge = counting_judge(on_prompt: ->(_) { policy.update_columns(state: "paused") if (calls += 1) == 1 })

    with_judge(judge) { Grader.call(result) }

    result.reload
    assert_equal [ "pending", nil, nil, nil, 0 ], [ result.status, result.lease_token, result.lease_expires_at, result.outcome, result.attempts ]
    assert_equal %w[answers correct], result.criterion_results.map(&:criterion_key)
    assert_equal 1, result.judge_calls

    policy.update_columns(state: "active")
    with_judge(judge) { Grader.call(result) }

    assert_equal 2, judge.prompts.size
    assert_includes judge.prompts.last, POLITE["config"]["prompt"]
    assert_equal [ "complete", "passed" ], [ result.reload.status, result.outcome ]
  end

  test "four pauses in a row still end in a completed result" do
    judges = (1..5).map { |n| { "key" => "judged_#{n}", "type" => "llm_judge", "config" => { "prompt" => "Check #{n}" } } }
    result, policy = auto_result(judges)
    judge = counting_judge(on_prompt: ->(_) { policy.update_columns(state: "paused") })

    4.times do |cycle|
      with_judge(judge) { Grader.call(result) }
      assert_equal [ "pending", 0 ], [ result.reload.status, result.attempts ], "cycle #{cycle + 1}"
      policy.update_columns(state: "active")
    end
    with_judge(judge) { Grader.call(result) }

    assert_equal [ "complete", "passed", 1 ], [ result.reload.status, result.outcome, result.attempts ]
    assert_equal 5, judge.prompts.size
    assert(result.criterion_results.all? { |row| row.state == "passed" })
  end

  test "a policy disabled or deleted during a grading leaves its remaining judge criteria inactive" do
    [ ->(policy) { policy.update_columns(state: "disabled") }, ->(policy) { Policy.where(id: policy.id).delete_all } ].each do |stop|
      result, policy = auto_result([ ANSWERS, CORRECT, POLITE ])
      calls = 0
      judge = counting_judge(on_prompt: ->(_) { stop.call(policy) if (calls += 1) == 1 })

      with_judge(judge) { Grader.call(result) }

      assert_equal [ "complete", "unscorable" ], [ result.reload.status, result.outcome ]
      assert_row rows(result)["correct"], "passed", score: 0.9
      assert_row rows(result)["polite"], "unscorable", reason: "policy_inactive"
      assert_equal 1, judge.prompts.size
    end
  end

  test "a policy whose judge may no longer be asked is paused, and its result given back" do
    result, policy = auto_result([ ANSWERS, CORRECT ])
    policy.update_columns(provider_ack_at: nil)
    judge = counting_judge
    asked = 0
    previous = ActionAgent.quota_checker
    ActionAgent.quota_checker = ->(_owner, kind) { asked += 1 if kind == :trace_evaluation; nil }

    with_judge(judge) { Grader.call(result) }

    assert_empty judge.prompts
    assert_equal 0, asked, "the host's quota is not asked about a call that is not made"
    assert_equal [ "paused", "acknowledgement_required" ], policy.reload.then { |row| [ row.state, row.pause_reason ] }
    result.reload
    assert_equal [ "pending", nil, 0, 0 ], [ result.status, result.lease_token, result.attempts, result.judge_calls ]
    assert_equal %w[answers], result.criterion_results.map(&:criterion_key)
    assert_equal 0, policy.period_judge_calls

    with_judge(judge) do
      policy.transition!("active", acknowledged: true, open_ingest_acknowledged: true)
      Grader.call(result)
    end
    assert_equal [ "complete", "passed" ], [ result.reload.status, result.outcome ]
    assert_equal 1, judge.prompts.size
    assert_equal 1, asked
  ensure
    ActionAgent.quota_checker = previous
  end

  test "a manual result ignores the policy's counters" do
    evaluation = support_evaluation(support_agent, [ CORRECT ])
    policy = active_policy(evaluation, judge_call_cap: 0)
    judge = counting_judge

    result = with_judge(judge) { Grader.call(claimed(reply_trace, evaluation)) }

    assert_row rows(result)["correct"], "passed", score: 0.9
    assert_equal [ 0, nil ], [ policy.reload.period_judge_calls, policy.period_started_at ]
  end

  test "a re-decision that cannot ask keeps the row" do
    result, policy = auto_result([ CORRECT ], judge_call_cap: 1)
    policy.update_columns(period_started_at: Budget.period_start(policy), period_judge_calls: 1)
    CriterionResult.create!(result: result, position: 0, criterion_key: "correct", criterion_type: "llm_judge", state: "judge_error",
                            reason: "judge_call_failed", detail: "The judge call failed (JudgeDown).", evidence: { "error_class" => "JudgeDown" })
    judge = counting_judge

    with_judge(judge) { Grader.call(result) }

    assert_row rows(result)["correct"], "judge_error", reason: "judge_call_failed"
    assert_equal [ "complete", "error", 0 ], [ result.reload.status, result.outcome, result.judge_calls ]
    assert_empty judge.prompts
  end

  test "a judge call's cost is recorded, and an unpriced call is counted instead" do
    assert_not_equal "default", ActionAgent::ModelPricing.rate_detail("claude-haiku-4-5", provider: :anthropic)[:source]
    priced, policy = auto_result([ CORRECT ])
    with_judge(counting_judge(input_tokens: 120, output_tokens: 8)) { Grader.call(priced) }

    cost = ActionAgent::ModelPricing.estimate(model: "claude-haiku-4-5", provider: :anthropic, input_tokens: 120, output_tokens: 8)
    priced.reload
    assert_equal [ 1, 120, 8, 0 ], [ priced.judge_calls, priced.judge_input_tokens, priced.judge_output_tokens, priced.judge_unpriced_calls ]
    assert_operator cost, :>, 0
    assert_in_delta cost, priced.judge_cost_usd.to_f, 0.000001
    assert_in_delta cost, policy.reload.period_cost_usd.to_f, 0.000001
    assert_equal [ "anthropic", "claude-haiku-4-5" ], [ priced.judge_provider, priced.judge_model ]

    assert_equal "default", ActionAgent::ModelPricing.rate_detail(UNPRICED_MODEL, provider: :anthropic)[:source]
    [ counting_judge(model: UNPRICED_MODEL), counting_judge(input_tokens: 0, output_tokens: 0) ].each do |judge|
      unpriced, policy = auto_result([ CORRECT ])
      with_judge(judge) { Grader.call(unpriced) }

      unpriced.reload
      assert_equal [ 1, 1, nil ], [ unpriced.judge_calls, unpriced.judge_unpriced_calls, unpriced.judge_cost_usd ]
      assert_equal [ 1, 0.0 ], [ policy.reload.period_unpriced_calls, policy.period_cost_usd.to_f ]
    end
  end

  test "a result's judge cost is stored at the column's six decimal places" do
    concise = { "key" => "concise", "type" => "llm_judge", "config" => { "prompt" => "Is the answer concise?" } }
    result, = auto_result([ CORRECT, POLITE, concise ])
    with_judge(counting_judge(input_tokens: 120, output_tokens: 8)) { Grader.call(result) }

    cost = ActionAgent::ModelPricing.estimate(model: "claude-haiku-4-5", provider: :anthropic, input_tokens: 120, output_tokens: 8)
    total = (cost.to_d * 3).round(6)
    assert_not_equal total.to_f, cost.to_f + cost.to_f + cost.to_f, "three of this cost do not add up exactly in floating point"
    stored = Result.connection.select_value("SELECT judge_cost_usd FROM #{Result.quoted_table_name} WHERE id = #{result.id}")
    assert_equal total, BigDecimal(stored.to_s), "the stored sum carries nothing past the column's scale"
  end

  private

  # Installs generation instrumentation on +agent_class+ alone, a judge
  # class built for one test, as a host that enabled telemetry would have
  # it, so no other agent is instrumented for the rest of the process. A
  # class that already inherits the instrumentation is left as it is, or
  # each generation would be traced twice.
  def instrument(agent_class)
    instrumentation = ActiveAgent::Telemetry::Instrumentation::GenerationInstrumentation
    return agent_class if agent_class.ancestors.include?(instrumentation)

    agent_class.include(ActiveAgent::Telemetry::Instrumentation)
    agent_class.instrument_telemetry!
    agent_class
  end

  # Turns telemetry on with traces stored locally, returning what
  # #restore_telemetry puts back.
  def enable_local_telemetry
    config = ActiveAgent::Telemetry.configuration
    previous = { tracer: ActiveAgent::Telemetry.instance_variable_get(:@tracer), enabled: config.enabled, local_storage: config.local_storage }
    local = ActiveAgent::Telemetry::Configuration.new
    local.enabled = true
    local.local_storage = true
    local.service_name = "support-app"
    ActiveAgent::Telemetry.instance_variable_set(:@tracer, ActiveAgent::Telemetry::Tracer.new(local))
    config.enabled = true
    config.local_storage = true
    previous
  end

  def restore_telemetry(previous)
    config = ActiveAgent::Telemetry.configuration
    ActiveAgent::Telemetry.instance_variable_set(:@tracer, previous[:tracer])
    config.enabled = previous[:enabled]
    config.local_storage = previous[:local_storage]
  end
end
