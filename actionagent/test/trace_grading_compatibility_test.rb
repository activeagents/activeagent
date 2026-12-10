# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# Whether a stored trace may be graded, automatically or by hand, and which
# evaluations can grade it. An evaluation that cannot is listed with why,
# and what a grade would do with each criterion is known before any judge
# is asked.
class TraceGradingCompatibilityTest < ActiveSupport::TestCase
  include TraceEvaluationHelpers

  Eligibility = ActionAgent::TraceGrading::Eligibility
  Compatibility = ActionAgent::TraceGrading::Compatibility
  Inputs = ActionAgent::TraceGrading::Inputs

  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  CALLS_LOOKUP = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order" } }.freeze
  FAST = { "key" => "fast", "type" => "max_latency_ms", "config" => { "ms" => 2_000 } }.freeze
  FEW_TOKENS = { "key" => "few_tokens", "type" => "token_budget", "config" => { "output_tokens" => 500 } }.freeze
  LONG_ENOUGH = { "key" => "long_enough", "type" => "min_length", "config" => { "chars" => 5_000 } }.freeze
  MENTIONS_SHIPPING = { "key" => "mentions_shipping", "type" => "contains", "config" => { "pattern" => "shipped" } }.freeze
  NO_REFUND = { "key" => "no_refund", "type" => "not_contains", "config" => { "pattern" => "refund" } }.freeze
  CORRECT = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "Is the answer correct?" } }.freeze
  POLITE = { "key" => "polite", "type" => "llm_judge", "config" => { "prompt" => "Is the answer polite?" } }.freeze
  LATENCY = { "key" => "latency", "type" => "trace_latency", "config" => { "p95_ms" => 3_000 } }.freeze
  ERROR_RATE = { "key" => "error_rate", "type" => "trace_error_rate", "config" => { "max_rate" => 0.05 } }.freeze

  READY = { needed: true, ready: true }.freeze
  NOT_READY = { needed: true, ready: false }.freeze

  setup do
    ActionAgent::TelemetryTrace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
  end

  def loaded(trace)
    ActionAgent::TelemetryTrace.find(trace.id)
  end

  def child_span(attributes)
    at = Time.current
    {
      "span_id" => SecureRandom.hex(8), "parent_span_id" => "outside-the-root", "name" => "agent.step", "type" => "step",
      "start_time" => at.utc.iso8601(6), "end_time" => (at + 0.01).utc.iso8601(6), "status" => "OK", "attributes" => attributes
    }
  end

  def expectations(evaluation, trace, judge: READY)
    Compatibility.criteria(evaluation, Inputs.new(loaded(trace)), judge: judge).to_h { |entry| [ entry[:key], entry.values_at(:expected, :reason) ] }
  end

  def for_trace(trace)
    Compatibility.for_trace(loaded(trace), agents: ActionAgent::Agent.all, traces: ActionAgent::TelemetryTrace.all)
  end

  # --- automatic eligibility ---------------------------------------------

  test "a finished trace of an application's agent is eligible" do
    assert_nil Eligibility.reason(loaded(reply_trace))
    assert_nil Eligibility.reason(loaded(reply_trace), agent: support_agent)
  end

  test "each reason a trace is not graded automatically" do
    assert_equal "no_agent_class", Eligibility.reason(loaded(reply_trace(agent_class: "")))
    assert_equal "otlp", Eligibility.reason(loaded(reply_trace(sdk_info: { "protocol" => "otlp" })))
    assert_equal "not_ok", Eligibility.reason(loaded(reply_trace(status: "ERROR")))
    assert_equal "not_ok", Eligibility.reason(loaded(reply_trace(status: "UNSET")))
    assert_equal "awaiting_input", Eligibility.reason(loaded(reply_trace(awaiting_input: true)))
    assert_equal "dashboard_run", Eligibility.reason(loaded(dashboard_run_trace(agent: mirrored_support_agent)))
    assert_equal "evaluation_trace", Eligibility.reason(loaded(reply_trace(eval_tag: true)))
    assert_equal "evaluation_trace", Eligibility.reason(loaded(reply_trace(extra_spans: [ child_span("eval.run_id" => "run-7") ]))),
                 "an eval. attribute on a child span marks the trace too"
    assert_nil Eligibility.reason(loaded(reply_trace(extra_spans: [ child_span("evaluation" => "none") ]))), "only the eval. prefix counts"
    assert_equal "judge_trace", Eligibility.reason(loaded(reply_trace(agent_class: "EvaluationJudgeAgent")))
    assert_equal "backdated", Eligibility.reason(loaded(reply_trace(timestamp: 25.hours.ago)))
    assert_nil Eligibility.reason(loaded(reply_trace(timestamp: 23.hours.ago)))

    judge = ActionAgent::Agent.new(name: "Judge", agent_class_name: "EvaluationJudgeAgent", provider: "openai", model: "gpt-4o-mini")
    assert_equal "EvaluationJudgeAgent", judge.reported_agent_class
    assert_equal "judge_trace", Eligibility.reason(loaded(reply_trace), agent: judge)
  end

  test "the checks answer in their order" do
    assert_equal "no_agent_class", Eligibility.reason(loaded(reply_trace(agent_class: "", status: "ERROR", sdk_info: { "protocol" => "otlp" })))
    assert_equal "otlp", Eligibility.reason(loaded(reply_trace(status: "ERROR", sdk_info: { "protocol" => "otlp" })))
    assert_equal "not_ok", Eligibility.reason(loaded(reply_trace(status: "ERROR", awaiting_input: true)))
    assert_equal "awaiting_input", Eligibility.reason(loaded(reply_trace(awaiting_input: true, eval_tag: true)))
    assert_equal "evaluation_trace", Eligibility.reason(loaded(reply_trace(eval_tag: true, agent_class: "EvaluationJudgeAgent")))
    assert_equal "judge_trace", Eligibility.reason(loaded(reply_trace(agent_class: "EvaluationJudgeAgent", timestamp: 25.hours.ago)))
  end

  test "deciding eligibility without an agent runs no query" do
    traces = [ reply_trace, reply_trace(eval_tag: true), reply_trace(timestamp: 25.hours.ago), reply_trace(awaiting_input: true) ].map { |trace| loaded(trace) }
    statements = []
    reasons = ActiveSupport::Notifications.subscribed(->(*, payload) { statements << payload[:sql] }, "sql.active_record") do
      traces.map { |trace| Eligibility.reason(trace) }
    end

    assert_equal [ nil, "evaluation_trace", "backdated", "awaiting_input" ], reasons
    assert_empty statements
  end

  # --- manual grading ----------------------------------------------------

  test "an operator is refused only a judge trace, a run awaiting input and a trace still arriving" do
    assert_equal "judge_trace", Eligibility.manual_refusal(loaded(reply_trace(agent_class: "EvaluationJudgeAgent")))
    assert_equal "awaiting_input", Eligibility.manual_refusal(loaded(reply_trace(awaiting_input: true)))

    arriving = reply_trace(sdk_info: { "protocol" => "otlp" })
    arriving.update_columns(updated_at: 1.minute.ago)
    assert_equal "still_arriving", Eligibility.manual_refusal(loaded(arriving))
    arriving.update_columns(updated_at: 3.minutes.ago)
    assert_nil Eligibility.manual_refusal(loaded(arriving)), "an OpenTelemetry trace that has settled can be graded"

    assert_nil Eligibility.manual_refusal(loaded(reply_trace(status: "ERROR")))
    assert_nil Eligibility.manual_refusal(loaded(dashboard_run_trace(agent: mirrored_support_agent)))
    assert_nil Eligibility.manual_refusal(loaded(reply_trace(timestamp: 25.hours.ago)))
    assert_nil Eligibility.manual_refusal(loaded(reply_trace(eval_tag: true)))
    assert_nil Eligibility.manual_refusal(loaded(reply_trace))
  end

  # --- evaluations -------------------------------------------------------

  test "why an evaluation cannot grade a trace" do
    agent = support_agent
    archived = support_evaluation(agent, [ ANSWERS ]).tap(&:archive!)
    suite = support_evaluation(agent, [ ANSWERS ])
    suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])
    undefined = support_evaluation(agent, [], judge_kind: "judge_defined")
    windowed = support_evaluation(agent, [ ERROR_RATE ])
    judge_agent = ActionAgent::Agent.create!(name: "Judge", agent_class_name: "EvaluationJudgeAgent", provider: "openai", model: "gpt-4o-mini")
    of_the_judge = support_evaluation(judge_agent, [ ANSWERS ])

    assert_equal "evaluation_archived", Compatibility.refusal(archived)
    assert_equal "scenario_suite", Compatibility.refusal(ActionAgent::Evaluation.find(suite.id))
    assert_equal "criteria_not_defined", Compatibility.refusal(undefined)
    assert_equal "no_single_trace_criteria", Compatibility.refusal(windowed)
    assert_equal "judge_agent", Compatibility.refusal(of_the_judge)

    assert_nil Compatibility.refusal(support_evaluation(agent, [ ANSWERS, CORRECT ]))
    assert_nil Compatibility.refusal(support_evaluation(agent, [ ANSWERS, LATENCY ])), "one single-trace criterion is enough"
    compared = support_evaluation(agent, [ ANSWERS ], config: { "compare_models" => %w[gpt-4o-mini claude-haiku-4-5] })
    assert_equal %w[gpt-4o-mini claude-haiku-4-5], compared.compare_models
    assert_nil Compatibility.refusal(compared)
  end

  test "what a grade of a capture-off trace would do with each criterion" do
    evaluation = support_evaluation(support_agent, [ CALLS_LOOKUP, FAST, MENTIONS_SHIPPING, CORRECT, LATENCY ])
    expected = expectations(evaluation, reply_trace(capture: false))

    assert_equal [ "scorable", nil ], expected["calls_lookup_order"]
    assert_equal [ "scorable", nil ], expected["fast"]
    assert_equal [ "unscorable", "content_not_captured" ], expected["mentions_shipping"]
    assert_equal [ "unscorable", "content_not_captured" ], expected["correct"]
    assert_equal [ "not_applicable", "window_aggregate" ], expected["latency"]
    assert_equal [ "tool_called" ], Compatibility.criteria(evaluation, Inputs.new(loaded(reply_trace)), judge: READY)
      .select { |entry| entry[:key] == "calls_lookup_order" }.map { |entry| entry[:type] }
  end

  test "a tool_called bound stored past validation that is not a whole number, or a max_calls below min_calls, is foreseen as not decided" do
    evaluation = support_evaluation(support_agent, [ CALLS_LOOKUP ])
    [ { "min_calls" => true }, { "min_calls" => 3, "max_calls" => 1 }, { "max_calls" => 0 } ].each do |bounds|
      evaluation.update_columns(criteria: [ CALLS_LOOKUP.merge("config" => { "tool" => "lookup_order" }.merge(bounds)) ])

      assert_equal [ "unscorable", "invalid_config" ], expectations(evaluation.reload, reply_trace)["calls_lookup_order"], bounds.inspect
    end
  end

  test "a judge criterion on a readable answer needs a ready judge" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CORRECT ])

    assert_equal [ "scorable", nil ], expectations(evaluation, reply_trace, judge: READY)["correct"]
    assert_equal [ "unscorable", "judge_unavailable" ], expectations(evaluation, reply_trace, judge: NOT_READY)["correct"]
    assert_equal [ "scorable", nil ], expectations(evaluation, reply_trace, judge: NOT_READY)["answers"]
  end

  test "what each answer state means for the criteria that read it" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, LONG_ENOUGH, MENTIONS_SHIPPING, NO_REFUND, CORRECT, FAST, FEW_TOKENS ])

    redacted = expectations(evaluation, reply_trace(answer: "[REDACTED]"))
    %w[answers long_enough mentions_shipping no_refund correct].each do |key|
      assert_equal [ "unscorable", "content_redacted" ], redacted[key], key
    end

    empty = expectations(evaluation, reply_trace(answer: nil))
    assert_equal [ "unscorable", "answer_empty" ], empty["correct"]
    %w[answers long_enough mentions_shipping no_refund].each { |key| assert_equal [ "scorable", nil ], empty[key], key }

    cut = expectations(evaluation, reply_trace(family: :adapter, answer: "Your order is on its way. #{'x' * 3_974}"))
    assert_equal [ "unscorable", "content_truncated" ], cut["long_enough"], "the captured part is short of the minimum and the full length is unknown"
    assert_equal [ "unscorable", "content_truncated" ], cut["mentions_shipping"], "no match in the captured part"
    assert_equal [ "unscorable", "content_truncated" ], cut["no_refund"]
    assert_equal [ "scorable", nil ], cut["answers"]
    assert_equal [ "scorable", nil ], cut["correct"]

    marked = expectations(evaluation, reply_trace(answer: "It shipped. #{'x' * 3_988}… (truncated, 9120 chars total)"))
    assert_equal [ "scorable", nil ], marked["long_enough"], "the marker gives the full length"
    assert_equal [ "scorable", nil ], marked["mentions_shipping"], "a match in the captured part decides"

    unmeasured = expectations(evaluation, reply_trace(duration_ms: nil, output_tokens: nil))
    assert_equal [ "unscorable", "metric_missing" ], unmeasured["fast"]
    assert_equal [ "unscorable", "metric_missing" ], unmeasured["few_tokens"]

    unknown = ActionAgent::Evaluation.new(criteria: [ { "key" => "tone", "type" => "sentiment" } ])
    assert_equal [ [ "not_applicable", "unsupported_type" ] ], expectations(unknown, reply_trace).values
  end

  test "how many judge calls a grade would make" do
    evaluation = support_evaluation(support_agent, [ CORRECT, POLITE, CALLS_LOOKUP ])

    assert_equal 2, Compatibility.judge_calls(evaluation, Inputs.new(loaded(reply_trace)), judge: READY)
    assert_equal 0, Compatibility.judge_calls(evaluation, Inputs.new(loaded(reply_trace(capture: false))), judge: READY)
    assert_equal 0, Compatibility.judge_calls(evaluation, Inputs.new(loaded(reply_trace)), judge: NOT_READY)
  end

  test "a grade asks the judge at most the per-result limit of times" do
    limit = ActionAgent::TraceGrading::MAX_JUDGE_CALLS_PER_RESULT
    judged = (1..(limit + 1)).map { |index| CORRECT.merge("key" => "correct_#{index}") }
    evaluation = support_evaluation(support_agent, judged + [ CALLS_LOOKUP ])
    read = Inputs.new(loaded(reply_trace))

    assert_equal limit, Compatibility.judge_calls(evaluation, read, judge: READY)
    expected = expectations(evaluation, reply_trace)
    assert_equal [ "scorable", nil ], expected["correct_#{limit}"]
    assert_equal [ "unscorable", "per_result_limit" ], expected["correct_#{limit + 1}"]
    assert_equal [ "scorable", nil ], expected["calls_lookup_order"]
    assert_equal [ "unscorable", "judge_unavailable" ], expectations(evaluation, reply_trace, judge: NOT_READY)["correct_#{limit + 1}"]
  end

  # --- the evaluations offered for a trace -------------------------------

  test "a trace is offered its agent's evaluations, and told why the others cannot grade it" do
    agent = support_agent
    sampling = support_evaluation(agent, [ ANSWERS, CORRECT ])
    suite = support_evaluation(agent, [ ANSWERS ])
    suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])
    archived = support_evaluation(agent, [ CALLS_LOOKUP ]).tap(&:archive!)
    of_title = support_evaluation(support_agent(action: "title"), [ ANSWERS ])
    other_agent = ActionAgent::Agent.create!(name: "Billing", agent_class_name: "BillingAgent", provider: "openai", model: "gpt-4o-mini")
    of_billing = support_evaluation(other_agent, [ ANSWERS ])
    trace = reply_trace
    assert_equal agent.id, trace.agent_id

    offered = for_trace(trace)

    assert_equal [ sampling ], offered[:compatible]
    assert_equal [ [ suite, "scenario_suite" ], [ archived, "evaluation_archived" ] ], offered[:incompatible]
    listed = offered[:compatible] + offered[:incompatible].map(&:first)
    assert_not_includes listed, of_title, "the title action is another agent"
    assert_not_includes listed, of_billing
  end

  test "a trace of an observed record is offered the evaluations of the class's mirrored and name-derived agents" do
    observed = support_agent
    mirrored = mirrored_support_agent
    by_name = ActionAgent::Agent.create!(name: "Support", provider: "openai", model: "gpt-4o-mini")
    assert_nil by_name.agent_class_name
    assert_equal "SupportAgent", by_name.telemetry_agent_class
    of_observed = support_evaluation(observed, [ ANSWERS ])
    of_mirrored = support_evaluation(mirrored, [ CALLS_LOOKUP ])
    of_named = support_evaluation(by_name, [ ANSWERS ])
    trace = reply_trace
    assert_equal observed.id, trace.agent_id, "the registrar attributes the trace to the observed record first"

    offered = for_trace(trace)

    assert_equal [ of_observed, of_mirrored, of_named ], offered[:compatible]
    assert_empty offered[:incompatible]
  end

  test "many dashboard-built agents created first do not crowd out the trace's own agents" do
    # Authored agents with no class name are candidates whatever they are
    # called, and each of these comes before the trace's owners by id.
    ActionAgent::Agent.insert_all(
      (1..Compatibility::CANDIDATE_LIMIT).map do |index|
        { name: "Helper #{index}", slug: "helper-#{index}", provider: "openai", model: "gpt-4o-mini", status: 0 }
      end
    )
    observed = support_agent
    mirrored = mirrored_support_agent
    of_observed = support_evaluation(observed, [ ANSWERS ])
    of_mirrored = support_evaluation(mirrored, [ CALLS_LOOKUP ])
    trace = reply_trace
    assert_equal observed.id, trace.agent_id

    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    offered = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { for_trace(trace) }

    assert_equal [ of_observed, of_mirrored ], offered[:compatible]
    assert_operator queries, :<, 10, "an authored agent's class is compared without asking the database"
  end

  test "an agent named for a class without its suffix does not own that class's traces" do
    bot = ActionAgent::Agent.create!(name: "Bot", agent_class_name: "SupportBot", provider: "openai", model: "gpt-4o-mini")
    assert_equal "SupportBotAgent", bot.telemetry_agent_class
    evaluation = support_evaluation(bot, [ ANSWERS ])
    trace = reply_trace(agent_class: "SupportBot")

    offered = for_trace(trace)

    assert_not_includes offered[:compatible], evaluation, "SupportBotAgent's traces are looked up under SupportBotAgent"
    assert_empty offered[:incompatible]
    assert_includes for_trace(reply_trace(agent_class: "SupportBotAgent"))[:compatible], evaluation
  end
end
