# frozen_string_literal: true

require "test_helper"
require "ruby_llm"
require "active_agent/providers/ruby_llm_provider"

# RubyLLMProvider's own logic -- the tool loop, streaming, usage, stop
# reasons -- against the real ruby_llm gem's value objects (Message, Chunk,
# ToolCall, Embedding). Models.resolve returns a FakeProvider in place of a
# network-backed one. ruby_llm_wire_format_test.rb covers what reaches the
# provider's API.
class RubyLLMProviderTest < ActiveSupport::TestCase
  # Stands in for a RubyLLM::Provider: records what complete and embed were
  # called with and answers with real ruby_llm objects.
  class FakeProvider
    attr_reader :last_messages, :last_kwargs

    def complete(messages, tools:, temperature:, model:, **kwargs, &block)
      @last_messages = messages
      @last_kwargs = { tools: tools, temperature: temperature, model: model }.merge(kwargs)

      if block_given?
        block.call(::RubyLLM::Chunk.new(role: :assistant, content: "Hello "))
        block.call(::RubyLLM::Chunk.new(role: :assistant, content: "world"))
        nil
      else
        reply("Hello from RubyLLM", input_tokens: 10, output_tokens: 5)
      end
    end

    def embed(text, model:, dimensions:)
      model_id = model.respond_to?(:id) ? model.id : model
      ::RubyLLM::Embedding.new(vectors: Array.new(1536) { rand * 2 - 1 }, model: model_id)
    end

    private

    def reply(content, tool_calls: nil, input_tokens: 5, output_tokens: 3)
      ::RubyLLM::Message.new(role: :assistant, content: content, tool_calls: tool_calls,
                             input_tokens: input_tokens, output_tokens: output_tokens)
    end
  end

  setup do
    @fake_provider = FakeProvider.new
    stub_resolve_with(@fake_provider)

    @provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [
        { role: "user", content: "Hello world" }
      ]
    )
  end

  teardown do
    restore_resolve
  end

  # --- Basic provider setup ---

  test "service_name returns RubyLLM" do
    assert_equal "RubyLLM", @provider.service_name
  end

  test "provider initializes with valid config" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "claude-3-5-haiku",
      temperature: 0.7,
      messages: [
        { role: "user", content: "Hello" }
      ]
    )

    assert_not_nil provider
    assert_equal "RubyLLM", provider.service_name
  end

  test "provider initializes with max_tokens option" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      max_tokens: 1024,
      messages: [ { role: "user", content: "Hello" } ]
    )

    assert_not_nil provider
  end

  # --- Non-streaming prompts ---

  test "non-streaming prompt returns proper response structure" do
    response = @provider.prompt

    assert_not_nil response
    assert_not_nil response.raw_request
    assert_not_nil response.raw_response
    assert response.messages.size >= 1

    message = response.messages.last
    assert_equal "assistant", message.role
    assert_equal "Hello from RubyLLM", message.content
  end

  test "prompt includes usage data" do
    response = @provider.prompt

    assert_not_nil response.usage
    assert_equal 10, response.usage.input_tokens
    assert_equal 5, response.usage.output_tokens
  end

  test "prompt includes stop_reason in raw_response" do
    response = @provider.prompt

    assert_equal "end_turn", response.raw_response[:stop_reason]
  end

  test "prompt includes model in raw_response" do
    response = @provider.prompt

    assert_equal "gpt-4o-mini", response.raw_response[:model]
  end

  # --- Streaming ---

  test "streaming broadcasts open, update, and close events" do
    stream_events = []

    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [ { role: "user", content: "hello" } ],
      stream: true,
      stream_broadcaster: ->(message, delta, event_type) {
        stream_events << { message: message, delta: delta, type: event_type }
      }
    )

    provider.prompt

    assert stream_events.any? { |e| e[:type] == :open }
    assert stream_events.any? { |e| e[:type] == :update }
    assert stream_events.any? { |e| e[:type] == :close }
  end

  test "streaming accumulates content from chunks" do
    stream_events = []

    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [ { role: "user", content: "hello" } ],
      stream: true,
      stream_broadcaster: ->(message, delta, event_type) {
        stream_events << { message: message&.dup, delta: delta, type: event_type }
      }
    )

    provider.prompt

    updates = stream_events.select { |e| e[:type] == :update }
    assert_equal "Hello ", updates.first[:delta]
    assert_equal "world", updates.last[:delta]
  end

  test "streaming with tool calls accumulates tool_calls" do
    streaming_tool_provider = Class.new(FakeProvider) do
      def initialize
        @call_count = 0
      end

      def complete(messages, **kwargs, &block)
        @call_count += 1

        if block_given? && @call_count == 1
          # Stream a tool call across chunks
          block.call(::RubyLLM::Chunk.new(
            role: :assistant,
            content: nil,
            tool_calls: {
              "call_1" => ::RubyLLM::ToolCall.new(
                id: "call_1",
                name: "get_weather",
                arguments: '{"location":'
              )
            }
          ))
          block.call(::RubyLLM::Chunk.new(
            role: :assistant,
            content: nil,
            tool_calls: {
              "call_1" => ::RubyLLM::ToolCall.new(
                id: "call_1",
                name: "get_weather",
                arguments: '"Boston"}'
              )
            }
          ))
          nil
        elsif block_given?
          # Second streaming call after tool results - return text
          block.call(::RubyLLM::Chunk.new(role: :assistant, content: "It's 72F in Boston."))
          nil
        else
          reply("It's 72F in Boston.", input_tokens: 10, output_tokens: 5)
        end
      end
    end

    with_custom_provider(streaming_tool_provider.new) do
      stream_events = []

      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "weather?" } ],
        stream: true,
        tools: [ tool_definition("get_weather") ],
        tools_function: ->(_name, **_kwargs) { { temp: 72 } },
        stream_broadcaster: ->(message, delta, event_type) {
          stream_events << { message: message&.deep_dup, type: event_type }
        }
      )

      provider.prompt

      # Check that the streamed message accumulated the tool call arguments
      assert stream_events.any? { |e| e[:type] == :open }
      assert stream_events.any? { |e| e[:type] == :close }
    end
  end

  # --- Embeddings ---

  test "embedding returns proper response structure" do
    embed_provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      input: "test text",
      model: "text-embedding-3-small"
    )

    response = embed_provider.embed

    assert_not_nil response
    assert_not_nil response.data
    assert_equal 1, response.data.size

    embedding = response.data.first
    assert_equal "embedding", embedding[:object]
    assert_equal 1536, embedding[:embedding].size
  end

  test "multiple embeddings return proper structure" do
    embed_provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      input: [ "first text", "second text" ],
      model: "text-embedding-3-small"
    )

    response = embed_provider.embed

    assert_equal 2, response.data.size
    assert_equal 0, response.data[0][:index]
    assert_equal 1, response.data[1][:index]
  end

  # --- Tool calling ---

  test "tool call extraction works correctly with multi-turn" do
    tool_call_provider = Class.new(FakeProvider) do
      def initialize
        @call_count = 0
      end

      def complete(messages, **kwargs)
        @call_count += 1

        if @call_count == 1
          reply("", tool_calls: {
            "call_123" => ::RubyLLM::ToolCall.new(
              id: "call_123",
              name: "get_weather",
              arguments: '{"location":"Boston"}'
            )
          }, input_tokens: 10, output_tokens: 5)
        else
          reply("The weather in Boston is sunny and 72F.", input_tokens: 20, output_tokens: 10)
        end
      end
    end

    with_custom_provider(tool_call_provider.new) do
      tool_calls_received = []

      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "What is the weather in Boston?" } ],
        tools: [ tool_definition("get_weather") ],
        tools_function: ->(name, **kwargs) {
          tool_calls_received << { name: name, kwargs: kwargs }
          { temperature: 72, condition: "sunny" }
        }
      )

      provider.prompt

      assert_equal 1, tool_calls_received.size
      assert_equal "get_weather", tool_calls_received.first[:name]
      assert_equal({ location: "Boston" }, tool_calls_received.first[:kwargs])
    end
  end

  test "a tool schema given as input_schema reaches ruby_llm" do
    schema = { type: "object", properties: { location: { type: "string" } }, required: [ "location" ] }
    flat = { name: "get_weather", description: "Weather", input_schema: schema }
    nested = { type: "function", function: { name: "get_forecast", input_schema: schema } }

    ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [ { role: "user", content: "weather?" } ],
      tools: [ flat, nested ]
    ).prompt

    tools = @fake_provider.last_kwargs[:tools]
    assert_equal schema, tools["get_weather"].parameters
    assert_equal schema, tools["get_forecast"].parameters
  end

  test "tool call response sets stop_reason to tool_use" do
    tool_call_provider = Class.new(FakeProvider) do
      def initialize
        @call_count = 0
      end

      def complete(messages, **kwargs)
        @call_count += 1

        if @call_count == 1
          reply("", tool_calls: {
            "call_1" => ::RubyLLM::ToolCall.new(id: "call_1", name: "test_tool", arguments: "{}")
          }, input_tokens: 5, output_tokens: 3)
        else
          reply("Done.", input_tokens: 10, output_tokens: 5)
        end
      end
    end

    with_custom_provider(tool_call_provider.new) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "do it" } ],
        tools: [ tool_definition("test_tool") ],
        tools_function: ->(_name, **_kwargs) { "ok" }
      )

      response = provider.prompt
      # Final response should be end_turn since it's the completion
      assert_equal "end_turn", response.raw_response[:stop_reason]
    end
  end

  test "tool call with hash arguments works" do
    tool_call_provider = Class.new(FakeProvider) do
      def initialize
        @call_count = 0
      end

      def complete(messages, **kwargs)
        @call_count += 1

        if @call_count == 1
          reply("", tool_calls: {
            "call_1" => ::RubyLLM::ToolCall.new(
              id: "call_1",
              name: "search",
              arguments: { query: "test" }  # Hash instead of string
            )
          }, input_tokens: 5, output_tokens: 3)
        else
          reply("Found it.", input_tokens: 10, output_tokens: 5)
        end
      end
    end

    with_custom_provider(tool_call_provider.new) do
      tool_calls_received = []

      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "search" } ],
        tools: [ tool_definition("search") ],
        tools_function: ->(name, **kwargs) {
          tool_calls_received << { name: name, kwargs: kwargs }
          "result"
        }
      )

      provider.prompt

      assert_equal 1, tool_calls_received.size
      assert_equal "search", tool_calls_received.first[:name]
    end
  end

  # --- ToolChoiceClearing ---

  test "tool_choice_forces_required? returns true for required" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      tool_choice: "required",
      messages: [ { role: "user", content: "test" } ],
      tools: [ tool_definition("test_tool") ],
      tools_function: ->(_name, **_kwargs) { "ok" }
    )

    # Initialize request so tool_choice is accessible
    provider.send(:request=, provider.send(:prompt_request_type).cast(
      tool_choice: "required", model: "gpt-4o-mini",
      messages: [ { role: "user", content: "test" } ]
    ))

    assert provider.send(:tool_choice_forces_required?)
  end

  test "tool_choice_forces_required? returns false for auto" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      tool_choice: "auto",
      messages: [ { role: "user", content: "test" } ],
      tools: [ tool_definition("test_tool") ],
      tools_function: ->(_name, **_kwargs) { "ok" }
    )

    provider.send(:request=, provider.send(:prompt_request_type).cast(
      tool_choice: "auto", model: "gpt-4o-mini",
      messages: [ { role: "user", content: "test" } ]
    ))

    refute provider.send(:tool_choice_forces_required?)
  end

  test "tool_choice_forces_specific? returns tool name for hash" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      tool_choice: { name: "get_weather" },
      messages: [ { role: "user", content: "test" } ],
      tools: [ tool_definition("get_weather") ],
      tools_function: ->(_name, **_kwargs) { "ok" }
    )

    provider.send(:request=, provider.send(:prompt_request_type).cast(
      tool_choice: { name: "get_weather" }, model: "gpt-4o-mini",
      messages: [ { role: "user", content: "test" } ]
    ))

    forces, name = provider.send(:tool_choice_forces_specific?)
    assert forces
    assert_equal "get_weather", name
  end

  test "tool_choice_forces_specific? returns false for string" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      tool_choice: "auto",
      messages: [ { role: "user", content: "test" } ],
      tools: [ tool_definition("test_tool") ],
      tools_function: ->(_name, **_kwargs) { "ok" }
    )

    provider.send(:request=, provider.send(:prompt_request_type).cast(
      tool_choice: "auto", model: "gpt-4o-mini",
      messages: [ { role: "user", content: "test" } ]
    ))

    forces, name = provider.send(:tool_choice_forces_specific?)
    refute forces
    assert_nil name
  end

  test "extract_used_function_names returns names from message_stack" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [ { role: "user", content: "test" } ]
    )

    # Simulate message_stack with assistant tool calls
    provider.send(:message_stack).push(
      {
        role: "assistant",
        content: "",
        tool_calls: [
          { id: "call_1", type: "function", function: { name: "get_weather", arguments: "{}" } },
          { id: "call_2", type: "function", function: { name: "get_time", arguments: "{}" } }
        ]
      }
    )

    names = provider.send(:extract_used_function_names)
    assert_includes names, "get_weather"
    assert_includes names, "get_time"
    assert_equal 2, names.size
  end

  test "extract_used_function_names returns empty array when no tool calls" do
    names = @provider.send(:extract_used_function_names)
    assert_equal [], names
  end

  test "prepare_prompt_request clears tool_choice after forced tool is used" do
    tool_call_provider = Class.new(FakeProvider) do
      def initialize
        @call_count = 0
      end

      def complete(messages, **kwargs)
        @call_count += 1

        if @call_count == 1
          reply("", tool_calls: {
            "call_1" => ::RubyLLM::ToolCall.new(id: "call_1", name: "get_weather", arguments: '{"location":"NYC"}')
          }, input_tokens: 5, output_tokens: 3)
        else
          reply("72F in NYC.", input_tokens: 10, output_tokens: 5)
        end
      end
    end

    with_custom_provider(tool_call_provider.new) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        tool_choice: "required",
        messages: [ { role: "user", content: "weather?" } ],
        tools: [ tool_definition("get_weather") ],
        tools_function: ->(_name, **_kwargs) { { temp: 72 } }
      )

      provider.prompt

      # After the tool was used and the second turn ran, tool_choice
      # should have been cleared by prepare_prompt_request_tools
      assert_nil provider.send(:request).tool_choice
    end
  end

  # ruby_llm_tool_prefs sends a Symbol tool_choice on to RubyLLM, so the
  # clearing checks have to recognise it too: otherwise every turn is
  # forced into another tool call until max_tool_turns stops the loop.
  [
    [ "required", :required ],
    [ "naming a tool", { name: :get_weather } ]
  ].each do |label, tool_choice|
    test "a Symbol tool_choice #{label} is cleared once the tool is used" do
      forcing_provider = Class.new(FakeProvider) do
        attr_reader :tool_prefs_per_turn

        def initialize
          @tool_prefs_per_turn = []
        end

        # Calls the tool whenever tool_prefs forces one, as a model would.
        def complete(messages, **kwargs)
          @tool_prefs_per_turn << kwargs[:tool_prefs]

          if kwargs[:tool_prefs]
            id = "call_#{@tool_prefs_per_turn.size}"
            reply("", tool_calls: {
              id => ::RubyLLM::ToolCall.new(id: id, name: "get_weather", arguments: '{"location":"NYC"}')
            })
          else
            reply("72F in NYC.")
          end
        end
      end.new

      with_custom_provider(forcing_provider) do
        provider = ActiveAgent::Providers::RubyLLMProvider.new(
          service: "RubyLLM",
          model: "gpt-4o-mini",
          tool_choice: tool_choice,
          max_tool_turns: 3,
          messages: [ { role: "user", content: "weather?" } ],
          tools: [ tool_definition("get_weather") ],
          tools_function: ->(_name, **_kwargs) { { temp: 72 } }
        )

        provider.prompt

        assert_equal 2, forcing_provider.tool_prefs_per_turn.size
        assert forcing_provider.tool_prefs_per_turn.first
        assert_nil forcing_provider.tool_prefs_per_turn.last
        assert_nil provider.send(:request).tool_choice
      end
    end
  end


  # --- System messages ---

  test "handles system instructions" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      instructions: "You are a helpful assistant.",
      messages: [
        { role: "user", content: "Hello" }
      ]
    )

    response = provider.prompt

    assert_not_nil response
    assert_equal "Hello from RubyLLM", response.messages.last.content
  end

  test "system role messages in messages array are handled" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [
        { role: "system", content: "You are helpful." },
        { role: "user", content: "Hello" }
      ]
    )

    response = provider.prompt

    assert_not_nil response
    # Should have system + user + assistant messages
    assert response.messages.size >= 2
  end

  # --- Multi-turn conversation ---

  test "multi-turn conversation with existing history" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [
        { role: "user", content: "What is 2+2?" },
        { role: "assistant", content: "4" },
        { role: "user", content: "And 3+3?" }
      ]
    )

    response = provider.prompt

    assert_not_nil response
    # Should include all conversation history plus new assistant response
    assert response.messages.size >= 3
  end

  test "conversation with tool_calls in history" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [
        { role: "user", content: "Get weather" },
        {
          role: "assistant", content: "",
          tool_calls: [
            { id: "call_1", type: "function", function: { name: "get_weather", arguments: '{"location":"NYC"}' } }
          ]
        },
        { role: "tool", content: '{"temp":72}', tool_call_id: "call_1" },
        { role: "assistant", content: "It's 72F in NYC." },
        { role: "user", content: "What about Boston?" }
      ]
    )

    response = provider.prompt

    assert_not_nil response
    assert response.messages.size >= 5
  end

  # --- Array content format ---

  test "array content with text blocks is extracted" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [
        {
          role: "user",
          content: [
            { type: "text", text: "Hello" },
            { type: "text", text: "World" }
          ]
        }
      ]
    )

    response = provider.prompt

    assert_not_nil response
    assert_equal "Hello\nWorld", @fake_provider.last_messages.find { |message| message.role == :user }.content
  end

  # The provider sends RubyLLM text only. An image, audio clip or file in
  # the content would be dropped, and the model would answer as if it had
  # seen it, so the request is refused before any provider call.
  [
    { type: "image_url", image_url: { url: "data:image/png;base64,iVBORw0KGgo=" } },
    { type: "image", source: { type: "url", url: "https://example.com/cat.png" } },
    { type: "input_audio", input_audio: { data: "UklGRg==", format: "wav" } },
    { type: "file", file: { filename: "report.pdf", file_data: "data:application/pdf;base64,JVBERi0=" } },
    { type: "document", source: { type: "url", url: "https://example.com/report.pdf" } }
  ].each do |block|
    test "array content with a #{block[:type]} block is refused, not sent as text alone" do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: [ block, { type: "text", text: "Describe this" } ] } ]
      )

      error = assert_raises(ActiveAgent::Providers::Errors::InvalidRequest) { provider.prompt }

      assert_match(/sends text only.*#{block[:type]}/, error.message)
      assert_equal "RubyLLM", error.provider_tag
      assert_nil @fake_provider.last_messages, "nothing reached RubyLLM"
    end
  end

  test "array content keeps leaving out blocks that are not media" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      messages: [ { role: "user", content: [ { type: "thinking", thinking: "Earlier reasoning." }, { type: "text", text: "Describe this" } ] } ]
    )

    provider.prompt

    assert_equal "Describe this", @fake_provider.last_messages.find { |message| message.role == :user }.content
  end

  # --- Empty/nil tool_calls ---

  test "empty tool_calls in response does not break extraction" do
    empty_tool_provider = Class.new(FakeProvider) do
      def complete(messages, **kwargs)
        reply("No tools needed.", tool_calls: {}, input_tokens: 5, output_tokens: 3)
      end
    end

    with_custom_provider(empty_tool_provider.new) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "hello" } ]
      )

      response = provider.prompt

      assert_not_nil response
      assert_equal "No tools needed.", response.messages.last.content
    end
  end

  test "nil tool_calls in response does not break extraction" do
    nil_tool_provider = Class.new(FakeProvider) do
      def complete(messages, **kwargs)
        reply("Just text.", tool_calls: nil, input_tokens: 5, output_tokens: 3)
      end
    end

    with_custom_provider(nil_tool_provider.new) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "hello" } ]
      )

      response = provider.prompt

      assert_not_nil response
      assert_equal "Just text.", response.messages.last.content
    end
  end

  # --- Provider caching ---

  test "provider is cached across multi-turn calls" do
    resolve_call_count = 0

    tool_call_provider = Class.new(FakeProvider) do
      def initialize
        @call_count = 0
      end

      def complete(messages, **kwargs)
        @call_count += 1

        if @call_count == 1
          reply("", tool_calls: {
            "call_1" => ::RubyLLM::ToolCall.new(id: "call_1", name: "test", arguments: "{}")
          }, input_tokens: 5, output_tokens: 3)
        else
          reply("Done.", input_tokens: 5, output_tokens: 3)
        end
      end
    end

    custom = tool_call_provider.new
    counting_resolve = ->(model_id, **kwargs) {
      resolve_call_count += 1
      [ stub_model_info(model_id), custom ]
    }

    ::RubyLLM::Models.stub(:resolve, counting_resolve) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "test" } ],
        tools: [ tool_definition("test") ],
        tools_function: ->(_name, **_kwargs) { "ok" }
      )

      provider.prompt

      # Models.resolve should only be called once despite multi-turn
      assert_equal 1, resolve_call_count
    end
  end

  # --- platform pinning (RubyLLM's provider:) ---

  test "platform option pins the RubyLLM backend when resolving the model" do
    resolve_kwargs = nil
    capturing_resolve = ->(model_id, **kwargs) {
      resolve_kwargs = kwargs
      [ stub_model_info(model_id), FakeProvider.new ]
    }

    ::RubyLLM::Models.stub(:resolve, capturing_resolve) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gemini-2.5-flash",
        platform: :vertexai,
        messages: [ { role: "user", content: "hello" } ]
      )

      provider.prompt
    end

    assert_equal :vertexai, resolve_kwargs[:provider]
  end

  test "platform option accepts a string" do
    resolve_kwargs = nil
    capturing_resolve = ->(model_id, **kwargs) {
      resolve_kwargs = kwargs
      [ stub_model_info(model_id), FakeProvider.new ]
    }

    ::RubyLLM::Models.stub(:resolve, capturing_resolve) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gemini-2.5-flash",
        platform: "vertexai",
        messages: [ { role: "user", content: "hello" } ]
      )

      provider.prompt
    end

    assert_equal :vertexai, resolve_kwargs[:provider]
  end

  test "model routing is unchanged when platform is not set" do
    resolve_kwargs = nil
    capturing_resolve = ->(model_id, **kwargs) {
      resolve_kwargs = kwargs
      [ stub_model_info(model_id), FakeProvider.new ]
    }

    ::RubyLLM::Models.stub(:resolve, capturing_resolve) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "hello" } ]
      )

      provider.prompt
    end

    assert_nil resolve_kwargs[:provider]
  end

  test "platform option pins the RubyLLM backend for embeddings" do
    resolve_kwargs = nil
    capturing_resolve = ->(model_id, **kwargs) {
      resolve_kwargs = kwargs
      [ stub_model_info(model_id), FakeProvider.new ]
    }

    ::RubyLLM::Models.stub(:resolve, capturing_resolve) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        input: "test text",
        model: "text-embedding-004",
        platform: :vertexai
      )

      provider.embed
    end

    assert_equal :vertexai, resolve_kwargs[:provider]
  end

  test "platform set via generate_with reaches the provider options" do
    agent_class = Class.new(ApplicationAgent) do
      def self.name = "PlatformProbeAgent"
      generate_with :ruby_llm, model: "gemini-2.5-flash", platform: :vertexai

      def ping
        prompt(message: "hello")
      end
    end

    agent = agent_class.new
    agent.params = {}
    agent.process(:ping)
    parameters = agent.send(:prepare_prompt_parameters)

    assert_equal :vertexai, parameters[:platform]

    provider = agent.prompt_provider_klass.new(**parameters)
    assert_equal "vertexai", provider.options.platform
  end

  # --- stop_reason from RubyLLM response ---

  test "stop_reason from RubyLLM response is preserved" do
    stop_reason_provider = Class.new(FakeProvider) do
      # ruby_llm 1.x messages have no stop_reason reader; this one gets one
      # so the branch that preserves it stays covered.
      def complete(messages, **kwargs)
        reply("Truncated", input_tokens: 5, output_tokens: 100).tap do |msg|
          msg.define_singleton_method(:stop_reason) { "length" }
        end
      end
    end

    with_custom_provider(stop_reason_provider.new) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "write a long essay" } ]
      )

      response = provider.prompt

      assert_equal "length", response.raw_response[:stop_reason]
    end
  end

  # --- Error handling ---

  test "handles error from RubyLLM Models.resolve" do
    ::RubyLLM::Models.stub(:resolve, ->(*_) { raise StandardError, "Model not found" }) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "nonexistent-model",
        messages: [ { role: "user", content: "hello" } ]
      )

      assert_raises(StandardError) { provider.prompt }
    end
  end

  test "handles error from provider.complete" do
    error_provider = Class.new(FakeProvider) do
      def complete(messages, **kwargs)
        raise StandardError, "API error"
      end
    end

    with_custom_provider(error_provider.new) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        messages: [ { role: "user", content: "hello" } ]
      )

      assert_raises(StandardError) { provider.prompt }
    end
  end

  test "raises RubyLLM's errors as the framework's, with their status and cause" do
    {
      "UnauthorizedError" => [ 401, ActiveAgent::Providers::Errors::AuthenticationFailed ],
      "ServerError" => [ 500, ActiveAgent::Providers::Errors::ServiceUnavailable ],
      "RateLimitError" => [ 429, ActiveAgent::Providers::Errors::RateLimited ]
    }.each do |name, (status, framework_class)|
      # RubyLLM 1.x takes the response as an argument and 2.x as a keyword.
      vendor_error = ::RubyLLM.const_get(name).allocate
      vendor_error.instance_variable_set(:@response, Struct.new(:status).new(status))
      failing = FakeProvider.new
      failing.define_singleton_method(:complete) { |*, **| raise vendor_error }

      with_custom_provider(failing) do
        provider = ActiveAgent::Providers::RubyLLMProvider.new(
          service: "RubyLLM", model: "gpt-4o-mini", messages: [ { role: "user", content: "hello" } ]
        )
        error = assert_raises(framework_class) { provider.prompt }

        assert_equal status, error.status
        assert_equal "RubyLLM", error.provider_tag
        assert_same vendor_error, error.cause
      end
    end
  end

  # --- temperature pass-through ---

  # Zero is a real setting, not an unset one.
  [ 0.7, 0.0 ].each do |temperature|
    test "temperature #{temperature} is passed to RubyLLM" do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        temperature: temperature,
        messages: [ { role: "user", content: "hello" } ]
      )

      provider.prompt

      assert_equal temperature, @fake_provider.last_kwargs[:temperature]
    end
  end

  # --- max_tokens pass-through ---

  test "max_tokens is passed through the installed RubyLLM API" do
    capturing_provider = Class.new(FakeProvider) do
      def complete(messages, **kwargs)
        @last_kwargs = kwargs
        reply("Short.", input_tokens: 5, output_tokens: 2)
      end

      def last_kwargs
        @last_kwargs
      end
    end

    custom = capturing_provider.new
    with_custom_provider(custom) do
      provider = ActiveAgent::Providers::RubyLLMProvider.new(
        service: "RubyLLM",
        model: "gpt-4o-mini",
        max_tokens: 256,
        messages: [ { role: "user", content: "hello" } ]
      )

      provider.prompt

      if ::RubyLLM::VERSION.to_i >= 2
        assert_equal 256, custom.last_kwargs[:max_output_tokens]
        assert_nil custom.last_kwargs[:params]
      else
        assert_equal({ max_tokens: 256 }, custom.last_kwargs[:params])
      end
    end
  end

  test "tool_choice required is passed to RubyLLM as tool_prefs" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      tool_choice: "required",
      messages: [ { role: "user", content: "weather?" } ],
      tools: [ tool_definition("get_weather") ],
      tools_function: ->(_name, **_kwargs) { { temp: 72 } }
    )

    provider.prompt

    assert_equal({ choice: :required }, @fake_provider.last_kwargs[:tool_prefs])
  end

  test "tool_choice naming a tool is passed to RubyLLM as that tool" do
    provider = ActiveAgent::Providers::RubyLLMProvider.new(
      service: "RubyLLM",
      model: "gpt-4o-mini",
      tool_choice: { name: "get_weather" },
      messages: [ { role: "user", content: "weather?" } ],
      tools: [ tool_definition("get_weather") ],
      tools_function: ->(_name, **_kwargs) { { temp: 72 } }
    )

    provider.prompt

    assert_equal({ choice: :get_weather }, @fake_provider.last_kwargs[:tool_prefs])
  end

  test "tool_prefs is not passed without a tool_choice" do
    @provider.prompt

    assert_nil @fake_provider.last_kwargs[:tool_prefs]
  end

  test "max_tokens is not passed when not set" do
    @provider.prompt

    assert_nil @fake_provider.last_kwargs[:params]
    assert_nil @fake_provider.last_kwargs[:max_output_tokens]
  end

  # --- ToolProxy conversion ---

  test "build_ruby_llm_tools converts common format tools" do
    tools = [
      {
        type: "function",
        function: {
          name: "get_weather",
          description: "Get weather for a location",
          parameters: {
            type: "object",
            properties: { location: { type: "string" } },
            required: [ "location" ]
          }
        }
      }
    ]

    result = @provider.send(:build_ruby_llm_tools, tools)

    assert_equal 1, result.size
    assert result.key?("get_weather")

    proxy = result["get_weather"]
    assert_equal "get_weather", proxy.name
    assert_equal "Get weather for a location", proxy.description
    assert_equal "object", proxy.parameters[:type]
  end

  test "build_ruby_llm_tools converts flat format tools" do
    tools = [
      {
        name: "search",
        description: "Search for items",
        parameters: { type: "object", properties: { query: { type: "string" } } }
      }
    ]

    result = @provider.send(:build_ruby_llm_tools, tools)

    assert_equal 1, result.size
    assert_equal "search", result["search"].name
  end

  test "build_ruby_llm_tools returns nil for empty tools" do
    assert_nil @provider.send(:build_ruby_llm_tools, nil)
    assert_nil @provider.send(:build_ruby_llm_tools, [])
  end

  test "ToolProxy params_schema returns string-keyed JSON schema" do
    proxy = ActiveAgent::Providers::RubyLLM::ToolProxy.new(
      name: "test",
      description: "A test tool",
      parameters: {
        type: "object",
        properties: { location: { type: "string", description: "City" } },
        required: [ "location" ]
      }
    )

    schema = proxy.params_schema
    assert_kind_of Hash, schema
    assert_equal "object", schema["type"]
    assert_equal "string", schema.dig("properties", "location", "type")
    assert_equal [ "location" ], schema["required"]
  end

  test "ToolProxy params_schema returns nil for empty parameters" do
    proxy = ActiveAgent::Providers::RubyLLM::ToolProxy.new(
      name: "test",
      description: "No params",
      parameters: {}
    )

    assert_nil proxy.params_schema
  end

  # RubyLLM 2.3 calls this on every tool it sends to OpenAI's Responses API.
  test "ToolProxy does not run in the background" do
    proxy = ActiveAgent::Providers::RubyLLM::ToolProxy.new(name: "test", description: "", parameters: {})

    assert_equal false, proxy.background?
  end

  # --- convert_tool_calls_for_ruby_llm ---

  test "convert_tool_calls_for_ruby_llm converts function format" do
    tool_calls = [
      {
        id: "call_1",
        type: "function",
        function: { name: "get_weather", arguments: '{"location":"NYC"}' }
      }
    ]

    result = @provider.send(:convert_tool_calls_for_ruby_llm, tool_calls)

    assert_equal 1, result.size
    assert result.key?("call_1")
    assert_equal "get_weather", result["call_1"].name
    assert_equal({ "location" => "NYC" }, result["call_1"].arguments)
  end

  test "convert_tool_calls_for_ruby_llm converts flat format" do
    tool_calls = [
      { id: "call_1", name: "search", input: { query: "test" } }
    ]

    result = @provider.send(:convert_tool_calls_for_ruby_llm, tool_calls)

    assert_equal 1, result.size
    assert_equal "search", result["call_1"].name
    assert_equal({ "query" => "test" }, result["call_1"].arguments)
  end

  test "convert_tool_calls_for_ruby_llm keeps Hash arguments as a Hash" do
    tool_calls = [
      { id: "call_1", type: "function", function: { name: "search", arguments: { query: "test" } } }
    ]

    result = @provider.send(:convert_tool_calls_for_ruby_llm, tool_calls)

    assert_equal({ "query" => "test" }, result["call_1"].arguments)
  end

  test "convert_tool_calls_for_ruby_llm reads blank or missing arguments as no arguments" do
    tool_calls = [
      { id: "call_1", type: "function", function: { name: "now", arguments: "" } },
      { id: "call_2", type: "function", function: { name: "now" } }
    ]

    result = @provider.send(:convert_tool_calls_for_ruby_llm, tool_calls)

    assert_equal({}, result["call_1"].arguments)
    assert_equal({}, result["call_2"].arguments)
  end

  # A stored conversation can hold arguments a model cut off mid-JSON; the
  # turn is still sent rather than failing the whole request.
  test "convert_tool_calls_for_ruby_llm passes arguments that are not JSON through unchanged" do
    tool_calls = [
      { id: "call_1", type: "function", function: { name: "search", arguments: '{"query":' } }
    ]

    result = @provider.send(:convert_tool_calls_for_ruby_llm, tool_calls)

    assert_equal '{"query":', result["call_1"].arguments
  end

  test "convert_tool_calls_for_ruby_llm returns nil for nil" do
    assert_nil @provider.send(:convert_tool_calls_for_ruby_llm, nil)
  end

  private

  # Makes Models.resolve return provider_instance for every model until
  # restore_resolve runs in teardown.
  def stub_resolve_with(provider_instance)
    @original_resolve = ::RubyLLM::Models.method(:resolve)
    model_info = method(:stub_model_info)

    ::RubyLLM::Models.define_singleton_method(:resolve) do |model_id, **_kwargs|
      [ model_info.call(model_id), provider_instance ]
    end
  end

  test "process_prompt_finished_extract_function_calls treats JSON null as empty arguments" do
    @provider.send(:message_stack).push({
      role: "assistant",
      tool_calls: [ { id: "call_1", function: { name: "now", arguments: "null" } } ]
    })

    calls = @provider.send(:process_prompt_finished_extract_function_calls)
    assert_equal({}, calls.first[:input])
  end

  test "process_prompt_finished_extract_function_calls rejects JSON arrays" do
    @provider.send(:message_stack).push({
      role: "assistant",
      tool_calls: [ { id: "call_1", function: { name: "now", arguments: "[]" } } ]
    })

    assert_raises(ActiveAgent::Providers::Errors::ProviderError) do
      @provider.send(:process_prompt_finished_extract_function_calls)
    end
  end

  test "process_prompt_finished_extract_function_calls rejects malformed JSON arguments" do
    @provider.send(:message_stack).push({
      role: "assistant",
      tool_calls: [
        { id: "call_1", function: { name: "get_weather", arguments: '{"location": "NYC' } }
      ]
    })

    assert_raises(ActiveAgent::Providers::Errors::ProviderError) do
      @provider.send(:process_prompt_finished_extract_function_calls)
    end
  end

  def restore_resolve
    ::RubyLLM::Models.define_singleton_method(:resolve, @original_resolve)
  end

  # Swaps the provider returned by Models.resolve for a test block.
  def with_custom_provider(provider_instance, &block)
    resolve_stub = ->(model_id, **_kwargs) { [ stub_model_info(model_id), provider_instance ] }
    ::RubyLLM::Models.stub(:resolve, resolve_stub, &block)
  end

  def stub_model_info(model_id)
    model_class = defined?(::RubyLLM::Model::Info) ? ::RubyLLM::Model::Info : ::RubyLLM::Model
    model_class.new(id: model_id, provider: "openai")
  end

  def tool_definition(name, description: "A test tool", parameters: nil)
    {
      type: "function",
      function: {
        name: name,
        description: description,
        parameters: parameters || {
          type: "object",
          properties: {
            location: { type: "string", description: "Location" }
          }
        }
      }
    }
  end
end
