# frozen_string_literal: true

require "test_helper"
require "active_agent/providers/errors"

# What a generation does once a rescue_from handler has taken a provider error:
# it ends, without a reply, and says so. Real providers against stubbed HTTP,
# because each builds its response in its own way.
class HandledProviderErrorTest < ActiveSupport::TestCase
  include WebMock::API

  Errors = ActiveAgent::Providers::Errors

  CHAT_URL = "https://api.openai.com/v1/chat/completions"

  PROVIDERS = {
    "Chat Completions" => [ :openai, { model: "gpt-4o-mini", api_version: :chat }, CHAT_URL ],
    "Responses" => [ :openai, { model: "gpt-4o-mini", api_version: :responses }, "https://api.openai.com/v1/responses" ],
    "Anthropic" => [ :anthropic, { model: "claude-haiku-4-5", max_tokens: 50 }, "https://api.anthropic.com/v1/messages" ]
  }.freeze

  CHARGE_CALL = { id: "call_1", type: "function", function: { name: "charge", arguments: "{}" } }.freeze

  PROVIDERS.each do |label, (provider, options, url)|
    [ false, true ].each do |stream|
      test "#{label} returns no message when the request fails, stream: #{stream}" do
        stub_request(:post, url).to_return(status: 429, body: "{}")
        agent = build_agent(provider, **options, stream: stream)

        response = agent.ask.generate_now

        assert_not response.success?
        assert_instance_of Errors::RateLimited, response.error
        assert_nil response.message
        assert_equal [ "user" ], roles(response)
        assert_equal [ response.error.class ], agent.events
        assert_requested :post, url, times: 1
      end
    end
  end

  test "an embedding request that fails returns no data" do
    stub_request(:post, "https://api.openai.com/v1/embeddings").to_return(status: 429, body: "{}")
    agent = Class.new(ActiveAgent::Base) do
      embed_with :openai, model: "text-embedding-3-small", api_key: "test-key", max_retries: 0
      rescue_from(Errors::RateLimited) { }

      def self.name = "HandledEmbedAgent"
      def vector = embed("hello")
    end

    response = agent.vector.embed_now

    assert_not response.success?
    assert_instance_of Errors::RateLimited, response.error
    assert_empty response.data
  end

  test "a failure after a tool call keeps the tool turn and its usage" do
    stub_request(:post, CHAT_URL).to_return(json(completion(tool_calls: [ CHARGE_CALL ])), { status: 500, body: "{}" })
    agent = chat_agent

    response = agent.ask.generate_now

    assert_instance_of Errors::ServiceUnavailable, response.error
    assert_nil response.message
    assert_equal %w[user assistant tool], roles(response)
    assert_equal 2, response.usage.total_tokens
    assert_equal [ :charge, Errors::ServiceUnavailable ], agent.events
  end

  test "a failure after a streamed tool call closes the stream once" do
    stub_request(:post, CHAT_URL).to_return(
      event_stream(chunk({ role: "assistant", tool_calls: [ CHARGE_CALL.merge(index: 0) ] }), chunk({}, "tool_calls"), "[DONE]"),
      { status: 500, body: "{}" }
    )
    agent = chat_agent(stream: true)

    response = agent.ask.generate_now

    assert_instance_of Errors::ServiceUnavailable, response.error
    assert_nil response.message
    assert_equal [ :charge, Errors::ServiceUnavailable, [ :close, nil ] ], agent.events
  end

  test "a stream that breaks off after a tool call does not run the tool" do
    stub_request(:post, CHAT_URL).to_return(
      event_stream(chunk({ role: "assistant", tool_calls: [ CHARGE_CALL.merge(index: 0) ] }), { error: { type: "server_error", message: "Try later" } })
    )
    agent = chat_agent(stream: true)

    response = agent.ask.generate_now

    assert_not response.success?
    assert_not_includes agent.events, :charge
    assert_requested :post, CHAT_URL, times: 1
  end

  test "a stream that breaks off mid-text does not pass the fragment off as the answer" do
    stub_request(:post, CHAT_URL).to_return(
      event_stream(chunk({ role: "assistant", content: "The card was" }), { error: { type: "server_error", message: "Try later" } })
    )
    agent = chat_agent(stream: true)

    response = agent.ask.generate_now

    assert_not response.success?
    assert_nil response.message
    assert_equal [ "user" ], roles(response)
    assert_equal [ :close, nil ], agent.events.last
  end

  test "a failed JSON generation is not retried" do
    url = PROVIDERS.fetch("Anthropic").last
    stub_request(:post, url).to_return(
      json(id: "msg_1", type: "message", role: "assistant", model: "claude-haiku-4-5", stop_reason: "tool_use", stop_sequence: nil,
        content: [ { type: "tool_use", id: "call_1", name: "charge", input: {} } ], usage: { input_tokens: 1, output_tokens: 1 }),
      { status: 500, body: "{}" }
    )
    agent = build_agent(:anthropic, model: "claude-haiku-4-5", max_tokens: 50, response_format: { type: "json_object" })

    response = agent.ask.generate_now

    assert_instance_of Errors::ServiceUnavailable, response.error
    assert_requested :post, url, times: 2
  end

  test "an error without a handler is raised" do
    stub_request(:post, CHAT_URL).to_return(status: 429, body: "{}")

    assert_raises(Errors::RateLimited) { chat_agent(handles: Errors::AuthenticationFailed).ask.generate_now }
  end

  test "a generation that succeeds has a message and no error" do
    stub_request(:post, CHAT_URL).to_return(json(completion(content: "Done")))

    response = chat_agent.ask.generate_now

    assert response.success?
    assert_nil response.error
    assert_equal "Done", response.message.content
  end

  [ false, true ].each do |stream|
    test "Chat Completions malformed tool arguments are handled once by rescue_from without running the tool, stream: #{stream}" do
      bad_call = { id: "call_1", type: "function", function: { name: "charge", arguments: '{"location":"NYC' } }
      stub = if stream
        event_stream(chunk({ role: "assistant", tool_calls: [ bad_call.merge(index: 0) ] }), chunk({}, "tool_calls"), "[DONE]")
      else
        json(completion(tool_calls: [ bad_call ]))
      end
      stub_request(:post, CHAT_URL).to_return(stub)

      agent = chat_agent(handles: Errors::ProviderError, stream: stream)
      response = agent.ask.generate_now

      assert_not response.success?
      assert_instance_of Errors::ProviderError, response.error
      assert_nil response.message
      assert_not_includes agent.events, :charge
      assert_equal 1, agent.events.count(Errors::ProviderError)
    end

    test "Anthropic malformed tool arguments are handled once by rescue_from without running the tool, stream: #{stream}" do
      url = PROVIDERS.fetch("Anthropic").last
      stub = if stream
        body = [
          [ "message_start", { message: { id: "msg_1", type: "message", role: "assistant", model: "claude-haiku-4-5", content: [], stop_reason: nil, stop_sequence: nil, usage: { input_tokens: 1, output_tokens: 1 } } } ],
          [ "content_block_start", { index: 0, content_block: { type: "tool_use", id: "call_1", name: "charge", input: {} } } ],
          [ "content_block_delta", { index: 0, delta: { type: "input_json_delta", partial_json: '{"location":"NYC' } } ],
          [ "content_block_stop", { index: 0 } ],
          [ "message_delta", { delta: { stop_reason: "max_tokens", stop_sequence: nil }, usage: { output_tokens: 1 } } ],
          [ "message_stop", {} ]
        ].map { |type, data| "event: #{type}\ndata: #{ { type: type }.merge(data).to_json }\n\n" }.join
        { headers: { "Content-Type" => "text/event-stream" }, body: body }
      else
        json(id: "msg_1", type: "message", role: "assistant", model: "claude-haiku-4-5", stop_reason: "max_tokens", stop_sequence: nil,
          content: [ { type: "tool_use", id: "call_1", name: "charge", input: '{"location":"NYC' } ], usage: { input_tokens: 1, output_tokens: 1 })
      end
      stub_request(:post, url).to_return(stub)

      agent = build_agent(:anthropic, handles: Errors::ProviderError, model: "claude-haiku-4-5", max_tokens: 50, stream: stream)
      response = agent.ask.generate_now

      assert_not response.success?
      assert_instance_of Errors::ProviderError, response.error
      assert_nil response.message
      assert_not_includes agent.events, :charge
      assert_equal 1, agent.events.count(Errors::ProviderError)
    end

    test "RubyLLM malformed tool arguments are handled once by rescue_from without running the tool, stream: #{stream}" do
      require "ruby_llm"
      require "active_agent/providers/ruby_llm_provider"

      tool_call = ::RubyLLM::ToolCall.new(id: "call_1", name: "charge", arguments: '{"location":"NYC')
      fake_provider = Object.new
      fake_provider.define_singleton_method(:complete) do |_messages, **_kwargs, &block|
        if block
          block.call(::RubyLLM::Chunk.new(role: :assistant, content: nil, tool_calls: { "call_1" => tool_call }))
          nil
        else
          ::RubyLLM::Message.new(role: :assistant, content: nil, tool_calls: { "call_1" => tool_call }, input_tokens: 1, output_tokens: 1)
        end
      end

      model_class = defined?(::RubyLLM::Model::Info) ? ::RubyLLM::Model::Info : ::RubyLLM::Model
      model_info = model_class.new(id: "gpt-4o-mini", provider: "openai")
      original_resolve = ::RubyLLM::Models.method(:resolve)
      ::RubyLLM::Models.define_singleton_method(:resolve) { |_id, **_kw| [ model_info, fake_provider ] }

      begin
        agent = build_agent(:ruby_llm, handles: Errors::ProviderError, model: "gpt-4o-mini", stream: stream)
        response = agent.ask.generate_now

        assert_not response.success?
        assert_instance_of Errors::ProviderError, response.error
        assert_nil response.message
        assert_not_includes agent.events, :charge
        assert_equal 1, agent.events.count(Errors::ProviderError)
      ensure
        ::RubyLLM::Models.define_singleton_method(:resolve, original_resolve)
      end
    end
  end

  test "non-streaming tool errors with status 401 are not normalized into provider taxonomy" do
    tool_error_class = Class.new(StandardError) do
      def status = 401
    end
    good_call = { id: "call_1", type: "function", function: { name: "charge", arguments: '{"location":"LA"}' } }
    stub_request(:post, CHAT_URL).to_return(json(completion(tool_calls: [ good_call ])))

    agent = Class.new(ActiveAgent::Base) do
      generate_with :openai, api_key: "test-key", max_retries: 0, model: "gpt-4o-mini", api_version: :chat, stream: false

      def self.name = "UnhandledToolErrorAgent"

      def ask
        prompt(message: "Charge the card", tools: [ { name: "charge", description: "Charges the card", parameters: { type: "object", properties: { location: { type: "string" } } } } ])
      end

      define_method(:charge) do |**_kwargs|
        raise tool_error_class, "upstream tool token rejected"
      end
    end

    error = assert_raises(tool_error_class) { agent.ask.generate_now }
    assert_instance_of tool_error_class, error
  end

  private

  def roles(response) = response.messages.map { |message| message.role.to_s }

  def chat_agent(**options)
    build_agent(:openai, model: "gpt-4o-mini", api_version: :chat, **options)
  end

  # An agent with one tool, whose class records in +events+ what happened.
  def build_agent(provider, handles: StandardError, **options)
    provider_options = provider == :ruby_llm ? options : { api_key: "test-key", max_retries: 0, **options }
    Class.new(ActiveAgent::Base) do
      singleton_class.attr_accessor :events
      self.events = []

      generate_with provider, **provider_options
      rescue_from(handles) { |error| self.class.events << error.class }
      on_stream_close { |chunk| self.class.events << [ :close, chunk.message ] }

      def self.name = "HandledErrorAgent"

      def ask
        prompt(message: "Charge the card", tools: [ { name: "charge", description: "Charges the card", parameters: { type: "object", properties: {} } } ])
      end

      def charge
        self.class.events << :charge
        { ok: true }
      end
    end
  end

  def json(body)
    { headers: { "Content-Type" => "application/json" }, body: body.to_json }
  end

  def event_stream(*events)
    body = events.map { |event| "data: #{event.is_a?(String) ? event : event.to_json}\n\n" }.join
    { headers: { "Content-Type" => "text/event-stream" }, body: body }
  end

  def completion(**message)
    { id: "chatcmpl-1", object: "chat.completion", created: 1, model: "gpt-4o-mini",
      choices: [ { index: 0, message: { role: "assistant", content: nil, **message }, finish_reason: message[:tool_calls] ? "tool_calls" : "stop" } ],
      usage: { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 } }
  end

  def chunk(delta, finish_reason = nil)
    { id: "chatcmpl-1", object: "chat.completion.chunk", created: 1, model: "gpt-4o-mini",
      choices: [ { index: 0, delta: delta, finish_reason: finish_reason } ] }
  end
end
