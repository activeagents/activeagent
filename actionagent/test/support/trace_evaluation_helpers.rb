# frozen_string_literal: true

# Synthetic records for the tests that grade saved traces: a SupportAgent
# whose `reply` action answers a customer and calls a `lookup_order` tool,
# and whose `title` action names the conversation.
#
# The agent comes two ways, because the two own their traces differently
# (Agent#telemetry_traces): #support_agent is a record observed from
# telemetry, one per action, and #mirrored_support_agent is the class
# mirrored into the dashboard, standing for every action.
module TraceEvaluationHelpers
  SUPPORT_SERVICE = "support-app"
  SUPPORT_INSTRUCTIONS = "You answer customers' questions about their orders."
  SUPPORT_PROMPT = "Where is my order?"
  LOOKUP_ARGUMENTS = { "order_id" => "A-1001" }.freeze
  LOOKUP_RESULT = { "status" => "shipped", "shipped_on" => "Tuesday" }.freeze
  LOOKUP_FAILURE = "order service unavailable"

  # The SupportAgent record the registrar keeps for +action+: observed, and
  # matched by service, class and action, so a #reply_trace of that action
  # is attributed to it.
  def support_agent(action: "reply")
    identity = { service_name: SUPPORT_SERVICE, agent_class_name: "SupportAgent", action_name: action }
    ActionAgent::Agent.observed_agents.find_by(identity) || ActionAgent::Agent.create!(
      name: "SupportAgent.#{action}", status: :observed, provider: "openai", model: "gpt-4o-mini", **identity
    )
  end

  # SupportAgent as a host mirrors its class into the dashboard: not
  # observed, and named by its class alone, so every trace reported under
  # the class is its trace, whatever the action.
  def mirrored_support_agent
    ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai", model: "gpt-4o-mini")
  end

  # An evaluation of +agent+ with +criteria+. Named by a counter, so one
  # agent can have several.
  def support_evaluation(agent, criteria, **attributes)
    @support_evaluation_count = @support_evaluation_count.to_i + 1
    judged = criteria.any? { |criterion| criterion.stringify_keys["type"] == "llm_judge" }
    agent.evaluations.create!(
      { name: "Support evaluation #{@support_evaluation_count}", judge_kind: judged ? "llm" : "rules", criteria: criteria }.merge(attributes)
    )
  end

  # Stores one trace of a SupportAgent generation, as an application's
  # reporter delivers it: a root span naming the class and the action, an
  # llm span, and a tool span for each name in +tools+.
  #
  #   family       :native writes the framework's attributes
  #                (prompt.input.messages and prompt.input.instructions on a
  #                prompt span, llm.output.message, tool.input.args,
  #                tool.output.result); :adapter writes llm.prompt,
  #                llm.instructions, llm.completion, tool.arguments and
  #                tool.result, and has no prompt span
  #   content_on   :llm_span or :root_span: the span the answer goes on, and
  #                with it the adapter family's prompt and instructions
  #   capture      false leaves every body attribute out, as a reporter that
  #                does not capture content does; names, statuses, durations
  #                and tokens stay
  #   answer       nil or blank writes no answer attribute
  #   tool_error   :span_status fails each tool call the way the
  #                instrumentation records a raise (status ERROR, no result);
  #                :attribute marks it `tool.error` and leaves the status OK
  #   status, llm_status
  #                the root span's and the llm span's; "ERROR" adds the error
  #                attributes a recorded raise leaves
  #   duration_ms, output_tokens
  #                nil leaves the root's duration, or every span's tokens, out
  #   awaiting_input
  #                marks the generation as paused for input
  #   eval_tag     adds the `eval.` attributes an evaluation run's own traces
  #                carry
  #   timestamp    the reporter's clock for the trace (a Time); now by default
  #   sdk_info     stored with the trace ({ "protocol" => "otlp" } makes it
  #                one that arrived over OpenTelemetry's protocol)
  #   extra_spans  appended to the spans as given
  #   agent        attributes the trace to this record up front, as a
  #                dashboard run does; without it the registrar attributes it
  #
  # @return [ActionAgent::TelemetryTrace]
  def reply_trace(agent: nil, answer: "Your order shipped on Tuesday.", prompt: SUPPORT_PROMPT, tools: [ "lookup_order" ],
                  tool_error: nil, capture: true, action: "reply", agent_class: "SupportAgent", sdk_info: {},
                  content_on: :llm_span, family: :native, status: "OK", llm_status: "OK", service: SUPPORT_SERVICE,
                  duration_ms: 812.4, output_tokens: 96, awaiting_input: false, eval_tag: false, timestamp: nil,
                  extra_spans: [])
    finished = timestamp || Time.current
    started = finished - ((duration_ms || 800.0) / 1000.0)
    trace_id = SecureRandom.hex(16)
    tokens = ->(input, output) { output_tokens && { "input" => input, "output" => output, "thinking" => 0, "total" => input + output } }

    root = trace_span(trace_id, "#{agent_class}.#{action}", "root", at: started, duration_ms: duration_ms, status: status,
                      tokens: tokens.call(240, output_tokens.to_i), attributes: {
                        "agent.class" => agent_class, "agent.action" => action, "agent.provider" => "openai", "agent.model" => "gpt-4o-mini"
                      })
    root["attributes"]["agent.awaiting_input"] = true if awaiting_input
    root["attributes"].update("eval.run_id" => "run-1", "eval.scenario_key" => "late-order") if eval_tag
    llm = trace_span(trace_id, "llm.generate", "llm", parent: root, at: started + 0.02, duration_ms: 640.0, status: llm_status,
                     tokens: tokens.call(240, output_tokens.to_i), attributes: { "llm.provider" => "openai", "llm.model" => "gpt-4o-mini" })
    spans = [ root, llm ]

    if family == :native
      prompt_span = trace_span(trace_id, "agent.prompt", "prompt", parent: root, at: started + 0.001, duration_ms: 4.0, tokens: tokens.call(0, 0))
      spans.insert(1, prompt_span)
    end
    if capture
      content = content_on == :root_span ? root : llm
      if family == :native
        prompt_span["attributes"].update(
          "prompt.input.instructions" => SUPPORT_INSTRUCTIONS,
          "prompt.input.messages" => JSON.generate([ { role: "user", content: prompt } ])
        )
        content["attributes"]["llm.output.message"] = answer if answer.present?
      else
        content["attributes"].update("llm.instructions" => SUPPORT_INSTRUCTIONS, "llm.prompt" => prompt)
        content["attributes"]["llm.completion"] = answer if answer.present?
      end
    end

    tools.each_with_index do |name, index|
      spans << tool_span(trace_id, name, parent: llm, at: started + 0.05 + (index * 0.1), family: family, capture: capture,
                         tool_error: tool_error, tokens: tokens.call(0, 0))
    end

    store_trace(trace_id, service, finished, spans + extra_spans.map(&:deep_stringify_keys), sdk_info, agent: agent)
  end

  # Stores the trace a run started from the dashboard leaves for +agent+:
  # under the dashboard's own service name, attributed to the agent up
  # front, with the instructions and the prompt on a prompt span and the
  # provider and model on the llm span. The run's answer is its return
  # value, so no span carries one. Tool spans hang off the root, and a
  # failed tool is marked `tool.error` with its status left alone
  # (+tool_error+ :attribute; :span_status sets the status instead).
  #
  # @return [ActionAgent::TelemetryTrace]
  def dashboard_run_trace(agent:, tools: [], tool_error: nil)
    finished = Time.current
    started = finished - 0.9
    trace_id = SecureRandom.hex(16)
    service = ActionAgent::AgentExecutionService::SERVICE_NAME
    zero = { "input" => 0, "output" => 0, "thinking" => 0, "total" => 0 }

    root = trace_span(trace_id, "#{agent.telemetry_agent_class}.prompt", "root", at: started, duration_ms: 900.0, tokens: zero, attributes: {
      "agent.class" => agent.telemetry_agent_class, "agent.action" => ActionAgent::Agent::DEFAULT_ACTION,
      "agent.provider" => agent.provider, "agent.model" => agent.model, "service.name" => service,
      "service.environment" => "test", "telemetry.sdk.name" => "activeagent", "telemetry.sdk.version" => ActiveAgent::VERSION
    })
    messages = JSON.generate([ { role: "user", content: SUPPORT_PROMPT } ])
    prompt_span = trace_span(trace_id, "agent.prompt", "prompt", parent: root, at: started + 0.001, duration_ms: 2.0, tokens: zero, attributes: {
      "prompt.input.instructions" => SUPPORT_INSTRUCTIONS, "prompt.input.instructions.tokens" => (SUPPORT_INSTRUCTIONS.length / 4.0).ceil,
      "prompt.input.messages" => messages, "messages.count" => 1, "prompt.input.messages.tokens" => (messages.length / 4.0).ceil
    })
    llm = trace_span(trace_id, "llm.generate", "llm", parent: root, at: started + 0.01, duration_ms: 700.0,
                     tokens: { "input" => 240, "output" => 96, "thinking" => 0, "total" => 336 },
                     attributes: { "llm.provider" => agent.provider, "llm.model" => agent.model })
    called = tools.each_with_index.map do |name, index|
      tool_span(trace_id, name, parent: root, at: started + 0.05 + (index * 0.1), family: :native, capture: true,
                tool_error: tool_error, tokens: zero)
    end

    sdk_info = { "name" => "activeagent", "version" => ActiveAgent::VERSION, "language" => "ruby", "runtime_version" => RUBY_VERSION }
    store_trace(trace_id, service, finished, [ root, prompt_span, llm, *called ], sdk_info, agent: agent,
                resource_attributes: { "platform.agent_id" => agent.id })
  end

  private

  # One span in the reporter's wire format. A nil duration or nil tokens
  # leaves that key out.
  def trace_span(trace_id, name, type, at:, parent: nil, duration_ms: nil, status: "OK", tokens: nil, attributes: {})
    attributes = attributes.dup
    attributes.update("error.type" => "StandardError", "error.message" => "#{name} failed") if status == "ERROR"
    {
      "span_id" => SecureRandom.hex(8), "trace_id" => trace_id, "parent_span_id" => parent && parent["span_id"],
      "name" => name, "type" => type, "start_time" => at.utc.iso8601(6),
      "end_time" => (at + (duration_ms.to_f / 1000.0)).utc.iso8601(6), "status" => status,
      "status_message" => status == "ERROR" ? "#{name} failed" : nil, "attributes" => attributes, "events" => []
    }.tap do |span|
      span["duration_ms"] = duration_ms if duration_ms
      span["tokens"] = tokens if tokens
    end
  end

  def tool_span(trace_id, name, parent:, at:, family:, capture:, tool_error:, tokens:)
    arguments_key, result_key = family == :adapter ? %w[tool.arguments tool.result] : %w[tool.input.args tool.output.result]
    span = trace_span(trace_id, "tool.#{name}", "tool", parent: parent, at: at, duration_ms: 35.0, tokens: tokens,
                      attributes: { "tool.name" => name })
    span["attributes"][arguments_key] = JSON.generate(LOOKUP_ARGUMENTS) if capture

    case tool_error
    when :span_status
      span.update("status" => "ERROR", "status_message" => LOOKUP_FAILURE)
      span["attributes"].update("error.type" => "StandardError", "error.message" => LOOKUP_FAILURE)
    when :attribute
      span["attributes"]["tool.error"] = true
      span["attributes"][result_key] = JSON.generate("error" => "#{name} failed: #{LOOKUP_FAILURE}") if capture
    else
      span["attributes"][result_key] = JSON.generate(LOOKUP_RESULT) if capture
    end
    span
  end

  # Stores the payload through the model's own ingest, naming the agent only
  # when one is given.
  def store_trace(trace_id, service, finished, spans, sdk_info, agent: nil, resource_attributes: {})
    payload = {
      "trace_id" => trace_id, "service_name" => service, "environment" => "production",
      "timestamp" => finished.utc.iso8601(6), "resource_attributes" => resource_attributes, "spans" => spans
    }
    ActionAgent::TelemetryTrace.create_from_payload(payload, sdk_info, **(agent ? { agent: agent } : {}))
  end
end
