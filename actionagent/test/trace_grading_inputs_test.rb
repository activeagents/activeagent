# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# What a stored trace holds for a grade to read. Each value has a state that
# says whether it can be scored, and a missing answer says why it is missing:
# a reporter that captured no content, a dashboard run that keeps its answer
# in its return value, or a generation that failed. None of it runs the agent.
class TraceGradingInputsTest < ActiveSupport::TestCase
  include TraceEvaluationHelpers

  Inputs = ActionAgent::TraceGrading::Inputs
  ANSWER = "Your order shipped on Tuesday."
  ITEM_KEYS = %w[answer prompt instructions tool_calls tool_arguments tool_results duration output_tokens].freeze

  # A span that counts how often its parent_span_id is read.
  class CountedSpan < Hash
    singleton_class.attr_accessor :lookups

    def [](key)
      CountedSpan.lookups += 1 if key == "parent_span_id"
      super
    end
  end

  setup do
    ActionAgent::TelemetryTrace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
  end

  def inputs(trace)
    Inputs.new(ActionAgent::TelemetryTrace.find(trace.id))
  end

  def item(report, key)
    report["items"].find { |entry| entry["key"] == key }
  end

  # A span to pass to reply_trace's extra_spans, hung under a parent that
  # is not the root so the trace keeps its own root.
  def extra_span(name, type, at:, status: "OK", attributes: {})
    {
      "span_id" => SecureRandom.hex(8), "parent_span_id" => "outside-the-root", "name" => name, "type" => type,
      "start_time" => at.utc.iso8601(6), "end_time" => (at + 0.01).utc.iso8601(6), "status" => status,
      "attributes" => attributes, "events" => []
    }
  end

  def extra_tool(at: 2.seconds.from_now, status: "OK", **attributes)
    extra_span("tool.lookup_order", "tool", at: at, status: status, attributes: { "tool.name" => "lookup_order" }.merge(attributes.stringify_keys))
  end

  test "a captured trace shows its answer, prompt and instructions" do
    read = inputs(reply_trace)

    assert_equal "on", read.capture
    assert_equal "present", read.answer.state
    assert_equal ANSWER, read.answer.text
    assert_equal ANSWER.length, read.answer.chars
    assert_nil read.answer.cause
    assert_equal "present", read.prompt.state
    assert_equal SUPPORT_PROMPT, read.prompt.text
    assert_equal "present", read.instructions.state
    assert_equal SUPPORT_INSTRUCTIONS, read.instructions.text
  end

  test "an answer on the root span beside a bare llm span is read" do
    trace = ActionAgent::TelemetryTrace.find(reply_trace(content_on: :root_span).id)

    assert_nil ActionAgent::TraceInteractionSerializer.new(trace).captured_exchange,
               "the interaction serializer reads the llm span only, so it finds no exchange here"
    assert_equal "present", Inputs.new(trace).answer.state
    assert_equal ANSWER, Inputs.new(trace).answer.text
  end

  test "the adapter family reads the same as the native family" do
    native = inputs(reply_trace(family: :native))
    adapter = inputs(reply_trace(family: :adapter))

    assert_equal native.capture, adapter.capture
    assert_equal native.answer.to_a, adapter.answer.to_a
    assert_equal native.prompt.to_a, adapter.prompt.to_a
    assert_equal native.instructions.to_a, adapter.instructions.to_a
    states = ->(read) { read.tool_calls.map { |call| call.slice(:name, :arguments_state, :result_state, :errored) } }
    assert_equal states.call(native), states.call(adapter)
    assert_equal [ { name: "lookup_order", arguments_state: "present", result_state: "present", errored: false } ], states.call(adapter)
  end

  test "of two generations the later one's answer is read" do
    later = extra_span("llm.generate", "llm", at: 5.seconds.from_now, attributes: { "llm.output.message" => "It arrives Friday." })
    earlier = extra_span("llm.generate", "llm", at: 5.minutes.ago, attributes: { "llm.output.message" => "Let me check." })

    assert_equal "It arrives Friday.", inputs(reply_trace(extra_spans: [ later ])).answer.text
    assert_equal ANSWER, inputs(reply_trace(extra_spans: [ earlier ])).answer.text, "the start time decides, not the order in the trace"
  end

  test "a later generation that failed or said nothing leaves no answer, whatever an earlier one said" do
    # One llm span per model call: the first answered and called the tool,
    # the second failed, or finished with no text.
    failed = extra_span("llm.generate", "llm", at: 5.seconds.from_now, status: "ERROR")
    errored = inputs(reply_trace(answer: "Let me look that order up for you.", status: "ERROR", extra_spans: [ failed ]))
    failed_call = inputs(reply_trace(answer: "Let me look that order up for you.", extra_spans: [ failed ]))
    silent = inputs(reply_trace(answer: "Let me look that order up for you.",
                                extra_spans: [ extra_span("llm.generate", "llm", at: 5.seconds.from_now) ]))

    assert_equal Inputs::Value.new("absent", nil, nil, "generation_failed"), errored.answer
    assert_equal Inputs::Value.new("absent", nil, nil, "generation_failed"), failed_call.answer
    assert_equal Inputs::Value.new("empty", nil, 0, nil), silent.answer
    assert_equal ANSWER, inputs(reply_trace(content_on: :root_span, extra_spans: [ extra_span("llm.generate", "llm", at: 5.seconds.from_now) ])).answer.text,
                 "an answer on the root is read when no llm span carries one"
  end

  test "an llm span nested in another covers the same model call" do
    # A framework's llm span around the provider SDK's: the inner one starts
    # later and, with its own content capture off, carries no answer.
    nested_in = lambda do |payload, **options|
      outer = payload["spans"].find { |span| span["type"] == "llm" }
      inner = extra_span("llm.chat", "llm", at: Time.zone.parse(outer["start_time"]) + 0.001, **options)
      payload["spans"] << inner.merge("parent_span_id" => outer["span_id"]).deep_stringify_keys
      inputs(store_payload(payload, {}))
    end

    assert_equal Inputs::Value.new("present", ANSWER, ANSWER.length, nil), nested_in.call(reply_payload).answer
    assert_equal Inputs::Value.new("present", ANSWER, ANSWER.length, nil),
                 nested_in.call(reply_payload(answer: nil), attributes: { "llm.output.message" => ANSWER }).answer,
                 "the inner span's answer is read when the outer one carries none"
    assert_equal Inputs::Value.new("absent", nil, nil, "generation_failed"), nested_in.call(reply_payload(answer: nil), status: "ERROR").answer
    assert_equal Inputs::Value.new("empty", nil, 0, nil), nested_in.call(reply_payload(answer: nil)).answer
  end

  test "within one model call the request that started last decides" do
    # An outer llm span that carries no answer, with two requests nested in
    # it: the first before the tool call, the second after it.
    requests_in = lambda do |payload, first, second|
      outer = payload["spans"].find { |span| span["type"] == "llm" }
      started = Time.zone.parse(outer["start_time"])
      [ [ first, 0.001 ], [ second, 0.3 ] ].each do |(options, offset)|
        request = extra_span("llm.chat", "llm", at: started + offset, **options)
        payload["spans"] << request.merge("parent_span_id" => outer["span_id"]).deep_stringify_keys
      end
      inputs(store_payload(payload, {}))
    end
    preamble = { attributes: { "llm.output.message" => "Let me look that order up for you." } }

    failed_last = requests_in.call(reply_payload(answer: nil, status: "ERROR", llm_status: "ERROR"), preamble, { status: "ERROR" })
    assert_equal Inputs::Value.new("absent", nil, nil, "generation_failed"), failed_last.answer,
                 "an earlier request's preamble is not the answer of a call whose last request failed"

    retried = requests_in.call(reply_payload(answer: nil), { status: "ERROR" }, {})
    assert_equal Inputs::Value.new("empty", nil, 0, nil), retried.answer,
                 "a request that failed before the one that decides does not make the call failed"

    answered = requests_in.call(reply_payload(answer: nil), preamble, { attributes: { "llm.output.message" => ANSWER } })
    assert_equal Inputs::Value.new("present", ANSWER, ANSWER.length, nil), answered.answer
  end

  test "reading the model call looks each span's parent up a bounded number of times, however deep the nesting" do
    # +depth+ llm spans, each the parent of the next, only the deepest
    # carrying the answer; +top+ is the outermost one's parent.
    chain = lambda do |depth, top|
      started = Time.utc(2026, 12, 1, 9)
      (1..depth).map do |level|
        CountedSpan[
          "span_id" => "llm-#{level}", "parent_span_id" => level == 1 ? top : "llm-#{level - 1}", "name" => "llm.chat",
          "type" => "llm", "start_time" => (started + level * 0.001).iso8601(6), "status" => "OK",
          "attributes" => level == depth ? { "llm.output.message" => ANSWER } : {}
        ]
      end
    end
    # How often the parents were looked up to read the answer.
    lookups = lambda do |spans|
      trace = ActionAgent::TelemetryTrace.new(status: "OK", service_name: SUPPORT_SERVICE, spans: [])
      trace.spans.concat(spans)
      CountedSpan.lookups = 0
      assert_equal Inputs::Value.new("present", ANSWER, ANSWER.length, nil), Inputs.new(trace).answer
      CountedSpan.lookups
    end

    {
      "a parent outside the trace" => ->(depth) { chain.call(depth, "outside-the-trace") },
      "no parent" => ->(depth) { chain.call(depth, nil) },
      "a chain that comes back on itself" => ->(depth) { chain.call(depth, "llm-#{depth}") }
    }.each do |shape, spans|
      shallow = lookups.call(spans.call(60))
      deep = lookups.call(spans.call(120))
      assert_operator deep, :<=, 2.5 * shallow, "#{shape}: twice the spans cost #{deep} lookups against #{shallow}"
      assert_operator deep, :<=, 10 * 120, "#{shape}: a few lookups per span"
    end
  end

  test "what a capture-off trace still shows" do
    read = inputs(reply_trace(capture: false))
    report = read.report

    assert_equal "off", read.capture
    assert_equal Inputs::Value.new("absent", nil, nil, "capture_off"), read.answer
    assert_equal 1, read.tool_calls.size
    assert_equal "lookup_order", read.tool_calls.first[:name]
    assert_equal "absent", read.tool_calls.first[:arguments_state]
    assert_equal "off", report["capture"]
    assert_equal({ "key" => "answer", "state" => "absent", "cause" => "capture_off", "chars" => nil }, item(report, "answer"))
    assert_equal "present", item(report, "tool_calls")["state"]
    assert_equal 1, item(report, "tool_calls")["count"]
    assert_equal [ "lookup_order" ], item(report, "tool_calls")["names"]
    assert_equal({ "key" => "tool_arguments", "state" => "absent", "count" => 1, "captured" => 0 }, item(report, "tool_arguments"))
  end

  test "a dashboard run does not store the answer" do
    read = inputs(dashboard_run_trace(agent: mirrored_support_agent, tools: [ "lookup_order" ]))
    report = read.report

    assert_equal "on", read.capture, "the dashboard stores the prompt, so content was captured"
    assert read.dashboard_run?
    assert_equal "absent", read.answer.state
    assert_not_equal "empty", read.answer.state
    assert_equal "not_stored_by_dashboard_runs", read.answer.cause
    assert_equal true, report["dashboard_run"]
    %w[prompt instructions tool_arguments tool_results].each do |key|
      assert_equal true, item(report, key)["preview"], "#{key} is cut without a marker by the dashboard's writer"
    end
    %w[answer tool_calls duration output_tokens].each { |key| assert_not item(report, key).key?("preview"), key }
    assert_equal false, inputs(reply_trace).report["dashboard_run"]
    assert_not item(inputs(reply_trace).report, "prompt").key?("preview")
  end

  test "a failed generation has no answer to judge" do
    errored = inputs(reply_trace(answer: nil, status: "ERROR"))
    failed_call = inputs(reply_trace(answer: nil, llm_status: "ERROR"))

    assert_equal Inputs::Value.new("absent", nil, nil, "generation_failed"), errored.answer
    assert_equal "OK", failed_call.trace.status
    assert_equal Inputs::Value.new("absent", nil, nil, "generation_failed"), failed_call.answer
  end

  test "a successful captured generation with no answer stored is empty" do
    answer = inputs(reply_trace(answer: nil)).answer

    assert_equal "empty", answer.state
    assert_nil answer.text
    assert_nil answer.cause
  end

  test "redacted values are not content" do
    [ "[REDACTED]", "Card [FILTERED] on file" ].each do |value|
      answer = inputs(reply_trace(answer: value)).answer

      assert_equal "redacted", answer.state, value
      assert_nil answer.text, "a redacted value is not passed on as text"
    end
  end

  test "an answer the instrumentation cut is truncated, with its full length" do
    captured = "a" * 4_000
    answer = inputs(reply_trace(answer: "#{captured}… (truncated, 9120 chars total)")).answer

    assert_equal "truncated", answer.state
    assert_equal 9_120, answer.chars
    assert_equal captured, answer.text
  end

  test "an adapter-family value at the adapter's limit is truncated with no known length" do
    limit = ActionAgent::TraceGrading::ADAPTER_CONTENT_LIMIT
    at_limit = inputs(reply_trace(family: :adapter, answer: "a" * limit)).answer
    under = inputs(reply_trace(family: :adapter, answer: "a" * (limit - 1))).answer

    assert_equal [ "truncated", nil ], [ at_limit.state, at_limit.chars ]
    assert_equal "a" * limit, at_limit.text
    assert_equal [ "present", limit - 1 ], [ under.state, under.chars ]

    result_at = inputs(reply_trace(family: :adapter, tools: [], extra_spans: [ extra_tool("tool.result" => "r" * limit) ]))
    result_under = inputs(reply_trace(family: :adapter, tools: [], extra_spans: [ extra_tool("tool.result" => "r" * (limit - 1)) ]))
    assert_equal "truncated", result_at.tool_calls[0][:result_state]
    assert_equal "present", result_under.tool_calls[0][:result_state]

    native = inputs(reply_trace(family: :native, answer: "a" * limit)).answer
    assert_equal [ "present", limit ], [ native.state, native.chars ], "the native family marks what it cuts"
  end

  test "an answer that is not a String is read as its JSON" do
    stored = { "text" => "Shipped Tuesday", "order" => "A-1001" }
    answer = inputs(reply_trace(answer: stored)).answer

    assert_equal "present", answer.state
    assert_equal stored.to_json, answer.text
  end

  test "a tool call's error signal, and a call awaiting input" do
    by_status = inputs(reply_trace(tool_error: :span_status)).tool_calls.first
    by_attribute = inputs(reply_trace(tool_error: :attribute)).tool_calls.first
    awaiting = inputs(reply_trace(tools: [], extra_spans: [ extra_tool("tool.awaiting_input" => true) ])).tool_calls.first
    clean = inputs(reply_trace).tool_calls.first

    assert_equal [ true, "span_status", false ], by_status.values_at(:errored, :error_signal, :awaiting_input)
    assert_equal [ true, "tool_error_attribute", false ], by_attribute.values_at(:errored, :error_signal, :awaiting_input)
    assert_equal [ false, nil, true ], awaiting.values_at(:errored, :error_signal, :awaiting_input)
    assert_equal [ false, nil, false ], clean.values_at(:errored, :error_signal, :awaiting_input)
    assert_equal 1, item(inputs(reply_trace(tool_error: :attribute)).report, "tool_calls")["errors"]
  end

  test "the tool lists count the calls and take the worst captured state" do
    none = inputs(reply_trace(tools: [])).report
    assert_equal({ "key" => "tool_calls", "state" => "present", "count" => 0, "names" => [], "errors" => 0 }, item(none, "tool_calls"))
    assert_equal({ "key" => "tool_arguments", "state" => "absent", "count" => 0, "captured" => 0 }, item(none, "tool_arguments"))

    redacted = extra_tool("tool.input.args" => "[REDACTED]")
    two = inputs(reply_trace(tools: [ "lookup_order" ], extra_spans: [ redacted ])).report
    assert_equal({ "key" => "tool_arguments", "state" => "redacted", "count" => 2, "captured" => 2 }, item(two, "tool_arguments"))
    assert_equal({ "key" => "tool_results", "state" => "present", "count" => 2, "captured" => 1 }, item(two, "tool_results"))
    assert_equal 2, item(two, "tool_calls")["count"]
    assert_equal [ "lookup_order" ], item(two, "tool_calls")["names"]
  end

  test "a missing duration or token count reads as nil" do
    assert_nil inputs(reply_trace(duration_ms: nil)).duration_ms
    assert_nil inputs(reply_trace(duration_ms: 0)).duration_ms
    assert_in_delta 812.4, inputs(reply_trace).duration_ms
    assert_nil inputs(reply_trace(output_tokens: nil)).output_tokens
    assert_equal 96, inputs(reply_trace(output_tokens: 96)).output_tokens

    report = inputs(reply_trace(duration_ms: nil, output_tokens: nil)).report
    assert_equal({ "key" => "duration", "state" => "absent", "ms" => nil }, item(report, "duration"))
    assert_equal({ "key" => "output_tokens", "state" => "absent", "tokens" => nil }, item(report, "output_tokens"))
  end

  test "input tokens counted beside a model call that reported no usage are no output token count" do
    # An embeddings request counts its input; the chat request after it
    # reported no usage, as a stream does unless asked to.
    embedding = extra_span("embeddings", "embedding", at: 1.second.ago)
      .merge("tokens" => { "input" => 9, "output" => 0, "thinking" => 0, "total" => 9 })
    read = inputs(reply_trace(output_tokens: nil, extra_spans: [ embedding ]))

    assert_nil read.output_tokens
    assert_equal({ "key" => "output_tokens", "state" => "absent", "tokens" => nil }, item(read.report, "output_tokens"))
  end

  test "the latest segment decides whether a run awaits input" do
    trace = reply_trace(awaiting_input: true)
    assert inputs(trace).awaiting_input?
    assert_not inputs(reply_trace).awaiting_input?

    resumed = {
      "span_id" => SecureRandom.hex(8), "parent_span_id" => nil, "name" => "SupportAgent.reply", "type" => "root",
      "start_time" => 1.minute.from_now.utc.iso8601(6), "end_time" => 2.minutes.from_now.utc.iso8601(6),
      "duration_ms" => 300.0, "status" => "OK", "attributes" => { "agent.class" => "SupportAgent", "agent.action" => "reply" }
    }
    ActionAgent::TelemetryTrace.find(trace.id).append_segment!([ resumed ])

    assert_not inputs(trace).awaiting_input?, "the resumed segment started later and does not await input"
  end

  test "the fingerprint is the trace's and changes when a span is appended" do
    trace = reply_trace
    before = inputs(trace)

    assert_equal ActionAgent::TraceGrading.fingerprint(ActionAgent::TelemetryTrace.find(trace.id)), before.fingerprint
    assert_equal before.fingerprint, before.report["fingerprint"]

    ActionAgent::TelemetryTrace.find(trace.id).append_segment!([ extra_span("llm.generate", "llm", at: 1.minute.from_now) ])
    after = inputs(trace)

    assert_not_equal before.fingerprint, after.fingerprint
    assert_equal ActionAgent::TraceGrading.fingerprint(ActionAgent::TelemetryTrace.find(trace.id)), after.fingerprint
  end

  test "the report lists the eight items by state and holds no captured text" do
    report = inputs(reply_trace).report
    json = report.to_json

    assert_equal ITEM_KEYS, report["items"].map { |entry| entry["key"] }
    assert_equal %w[present present present present present present present present], report["items"].map { |entry| entry["state"] }
    assert_equal "on", report["capture"]
    assert_equal JSON.parse(json), report, "the report is JSON as it stands"
    [ ANSWER, "Tuesday", SUPPORT_PROMPT, SUPPORT_INSTRUCTIONS, LOOKUP_ARGUMENTS["order_id"], LOOKUP_RESULT["status"] ].each do |text|
      assert_not_includes json, text
    end
  end

  test "attributes that are not a Hash read as nothing captured" do
    trace = reply_trace
    # A String answers [] with a substring: these would read as content if
    # the attributes were indexed as they are.
    garbled = trace.spans.map { |span| span.merge("attributes" => "llm.output.message llm.prompt tool.input.args agent.action") }
    trace.update_columns(spans: garbled)
    read = inputs(trace)

    report = assert_nothing_raised { read.report }
    assert_equal "off", read.capture
    assert_equal "absent", read.answer.state
    assert_equal "absent", read.prompt.state
    assert_equal "absent", read.instructions.state
    assert_not read.awaiting_input?
    assert_equal [ "absent" ], read.tool_calls.map { |call| call[:arguments_state] }
    assert_equal [ nil ], read.tool_calls.map { |call| call[:arguments] }
    assert_equal "absent", item(report, "tool_arguments")["state"]
  end

  test "a span that is not a Hash does not cost the tool calls beside it" do
    trace = reply_trace
    trace.update_columns(spans: trace.spans.dup.insert(1, 5, "a stray line"))
    read = inputs(trace)

    assert_equal [ "lookup_order" ], read.tool_calls.map { |call| call[:name] }
    assert_equal [ "present" ], read.tool_calls.map { |call| call[:arguments_state] }
    assert_equal 1, item(read.report, "tool_calls")["count"]
  end

  test "outbound messages redacted as a whole are a redacted prompt" do
    trace = reply_trace
    spans = trace.spans.map do |span|
      next span unless span["attributes"].key?("prompt.input.messages")

      span.merge("attributes" => span["attributes"].merge("prompt.input.messages" => Inputs::REDACTED))
    end
    trace.update_columns(spans: spans)

    prompt = inputs(trace).prompt

    assert_equal "redacted", prompt.state
    assert_nil prompt.text
  end
end
