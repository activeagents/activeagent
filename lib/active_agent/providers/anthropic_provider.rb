# lib/active_agent/providers/anthropic_provider.rb

require_relative "_base_provider"

require_gem!(:anthropic, __FILE__)

require_relative "anthropic/_types"
require_relative "anthropic/transforms"

module ActiveAgent
  module Providers
    # Handles communication with Anthropic's Claude models.
    #
    # Supports message creation, streaming responses, tool calling, and Claude-specific
    # features like thinking mode and content blocks. Manages tool choice cleanup to
    # prevent endless looping when tools have been used in conversation history.
    #
    # @see BaseProvider
    class AnthropicProvider < BaseProvider
      # Lead-in message for JSON response format emulation
      JSON_RESPONSE_FORMAT_LEAD_IN = "Here is the JSON requested:\n{"

      # Models that accept a prefilled response: Claude Haiku 4.5, Sonnet 4.5,
      # Opus 4.5, Opus 4.1, Opus 4, Sonnet 4 and the Claude 3 family. Every model
      # from Claude Opus 4.6 and Sonnet 4.6 on refuses one, with or without
      # thinking, so a new model needs no entry here.
      #
      # An id matches in its Anthropic form (`claude-sonnet-4-5`, with a dated
      # snapshot or `-latest`), its Amazon Bedrock form (`anthropic.` or a region
      # prefix such as `us.anthropic.`, and a `-v1:0` suffix) and its Vertex AI
      # form (`claude-sonnet-4-5@20250929`). A family name must be followed by
      # the end of the id or one of those suffixes, so `claude-opus-4` matches
      # `claude-opus-4-20250514` but not `claude-opus-4-6`.
      PREFILL_MODELS = /
        \A(?:(?:[a-z-]+\.)?anthropic\.)?claude-
        (?:3-(?:haiku|sonnet|opus)|3-5-(?:haiku|sonnet)|3-7-sonnet|
           (?:opus|sonnet)-4(?:-0)?|opus-4-1|(?:haiku|sonnet|opus)-4-5)
        (?=\z|@|-(?:\d{8}|latest|v\d))
      /x

      attr_internal :json_format_retry_count

      def initialize(kwargs = {})
        super

        context[:anthropic_beta] = options.anthropic_beta if options.anthropic_beta.present?
        self.json_format_retry_count = options.max_retries
      end

      # @todo Add support for Anthropic::BedrockClient and Anthropic::VertexClient
      # @return [Anthropic::Client]
      def client
        ::Anthropic::Client.new(**options.serialize)
      end

      # Anthropic takes remote MCP servers through `mcp_servers`, so those are
      # served by the provider as they always were — its own tool loop, with no
      # tool schemas in the prompt. It cannot be handed a local process, so a
      # `command:` declaration runs client-side instead.
      #
      # @return [Array<Symbol>]
      def mcp_native_transports = [ :url ]

      protected

      # Removes forced tool choice after first use to prevent endless looping.
      #
      # Clears tool_choice when the specified tool has already been called in the
      # conversation, preventing the model from being forced to call it repeatedly.
      #
      # @see BaseProvider#prepare_prompt_request
      # @return [Request]
      def prepare_prompt_request
        prepare_prompt_request_tools
        prepare_prompt_request_response_format

        super
      end

      # Extracts function names from Anthropic's tool_use content blocks.
      #
      # @return [Array<String>]
      def extract_used_function_names
        message_stack.pluck(:content).flatten.select { _1[:type] == "tool_use" }.pluck(:name)
      end

      # Checks if tool_choice requires the model to call any tool.
      #
      # @return [Boolean] true if tool_choice type is :any
      def tool_choice_forces_required?
        return false unless request.tool_choice.respond_to?(:type)

        request.tool_choice.type == :any
      end

      # Checks if tool_choice requires a specific tool to be called.
      #
      # @return [Array<Boolean, String|nil>] [true, tool_name] if forcing a specific tool, [false, nil] otherwise
      def tool_choice_forces_specific?
        return [ false, nil ] unless request.tool_choice.respond_to?(:type)
        return [ false, nil ] unless request.tool_choice.type == :tool

        tool_name = request.tool_choice.respond_to?(:name) ? request.tool_choice.name : nil
        [ true, tool_name ]
      end

      # Emulates the json_object response format. When {#json_object_prefill?}
      # holds, the request ends on an assistant turn holding
      # {JSON_RESPONSE_FORMAT_LEAD_IN}, so the model continues an object that is
      # already open.
      #
      # Every other request is sent without the lead-in, and only its prompt
      # asks for JSON. {Common::Messages::Assistant#parsed_json} then finds the
      # object in the answer, inside a Markdown code fence or not.
      #
      # @api private
      def prepare_prompt_request_response_format
        return unless request.response_format&.dig(:type) == "json_object"
        return unless json_object_prefill?

        self.message_stack.push({
          role:    "assistant",
          content: JSON_RESPONSE_FORMAT_LEAD_IN
        })
      end

      # Whether the json_object emulation prefills the answer with the lead-in:
      # only for a model in {PREFILL_MODELS}, and only with thinking off, since
      # a prefill is refused while thinking is on. A missing or unrecognised
      # model id gets no prefill, because every model accepts a request without
      # one.
      #
      # @return [Boolean]
      def json_object_prefill?
        PREFILL_MODELS.match?(request.model.to_s) && !thinking_enabled?
      end

      # Whether the request turns thinking on, in any mode: a manual budget
      # (`enabled`), `adaptive`, or any other type but `disabled`.
      #
      # The type is read from the request as serialized. An anthropic gem older
      # than a thinking type coerces it into another variant, whose `type`
      # reader can then disagree with what is sent: anthropic 1.12 holds
      # `adaptive` in a `ThinkingConfigDisabled`.
      #
      # @return [Boolean]
      def thinking_enabled?
        return false unless request.thinking

        type = Anthropic::Transforms.gem_to_hash(request.thinking)[:type]
        type.present? && type.to_s != "disabled"
      end

      # Selects between Anthropic's stable and beta message APIs.
      #
      # Uses beta API when explicitly requested via anthropic_beta option or when
      # using MCP servers, which require beta features. Falls back to stable API
      # for standard message creation.
      #
      # @see BaseProvider#api_prompt_executer
      # @return [Anthropic::Messages, Anthropic::Resources::Beta::Messages]
      def api_prompt_executer
        # Use beta API when anthropic_beta option is set or when using MCP servers
        if options.anthropic_beta.present? || request.mcp_servers&.any?
          client.beta.messages
        else
          client.messages
        end
      end

      # @see BaseProvider#api_response_normalize
      # @param api_response [Anthropic::Models::Message]
      # @return [Hash]
      def api_response_normalize(api_response)
        return api_response unless api_response

        Anthropic::Transforms.gem_to_hash(api_response)
      end

      # Processes streaming chunks and builds message incrementally in message_stack.
      #
      # Handles chunk types: message_start, content_block_start, content_block_delta,
      # content_block_stop, message_delta, message_stop. Manages text deltas,
      # tool use inputs, and Claude's thinking/signature blocks.
      #
      # @see BaseProvider#process_stream_chunk
      # @param api_response_chunk [Anthropic::StreamEvent]
      # @return [void]
      def process_stream_chunk(api_response_chunk)
        chunk_type = api_response_chunk[:type]&.to_sym

        instrument("stream_chunk.active_agent", chunk_type:)

        broadcast_stream_open

        case chunk_type
        # Message Created
        when :message_start
          api_message = Anthropic::Transforms.gem_to_hash(api_response_chunk.message)
          self.message_stack.push(api_message)
          record_stream_usage(api_message[:usage])
          broadcast_stream_update(message_stack.last)

        # -> Content Block Create
        when :content_block_start
          api_content = Anthropic::Transforms.gem_to_hash(api_response_chunk.content_block)
          self.message_stack.last[:content].push(api_content)
          broadcast_stream_update(message_stack.last, api_content[:text])

        # -> -> Content Block Append
        when :content_block_delta
          index     = api_response_chunk.index
          content   = self.message_stack.last[:content][index]
          api_delta = api_response_chunk.delta

          case api_delta.type.to_sym
          # -> -> -> Content Text Append
          when :text_delta
            content[:text] += api_delta.text
            broadcast_stream_update(message_stack.last, api_delta.text)

          # -> -> -> Content Function Call Append
          when :input_json_delta
            # No-Op; Wait for Function call to be complete
          when :thinking_delta, :signature_delta
            # TODO: Add with thinking rendering support
          when :citations_delta
            # No-Op; the citations arrive with the full block at content_block_stop
          else
            raise "Unexpected delta type: #{api_delta.type}"
          end
        # -> Content Block Completed [Full Block]
        when :content_block_stop
          index       = api_response_chunk.index
          api_content = Anthropic::Transforms.gem_to_hash(api_response_chunk.content_block)
          self.message_stack.last[:content][index] = api_content

        # Message Delta
        when :message_delta
          delta = Anthropic::Transforms.gem_to_hash(api_response_chunk.delta)
          self.message_stack.last.merge!(delta)
          self.stream_finish_reason = delta[:stop_reason] if delta[:stop_reason]

          # message_delta carries the cumulative output tokens (and, on newer
          # API versions, refreshed input counts); layer them over the usage
          # message_start reported so the turn keeps a single running total.
          delta_usage = Anthropic::Transforms.gem_to_hash(api_response_chunk.usage)&.compact
          if delta_usage.present?
            message_stack.last[:usage] = (message_stack.last[:usage] || {}).merge(delta_usage)
            record_stream_usage(message_stack.last[:usage])
          end

        # Message Completed [Full Message]
        when :message_stop
          api_message = Anthropic::Transforms.gem_to_hash(api_response_chunk.message)

          # Handle _json_buf (gem >= 1.14.0)
          api_message[:content]&.each do |content_block|
            content_block.delete(:_json_buf) if content_block[:type] == "tool_use"
          end

          self.message_stack[-1] = api_message

          # Completion, tool loop included, runs from stream_finished! once
          # the stream has drained, so each turn's tool calls run once.
          self.stream_completion_pending = true if message_stack.last[:stop_reason]
        when :ping
          # No-Op Keep Awake
        when :overloaded_error
        # TODO: https://docs.claude.com/en/docs/build-with-claude/streaming#error-events

        # Higher-level convenience events from anthropic gem's MessageStream
        when :text, :input_json, :citation, :thinking, :signature
          # No-Op; Already handled via :content_block_delta

        else
          # No-Op; Internal tracking from gem wrapper
          return if api_response_chunk.respond_to?(:snapshot)
          raise "Unexpected chunk type: #{api_response_chunk.type}"
        end
      end

      # Executes tool calls and appends one user message holding every result
      # to message_stack. Pushes nothing when a tool asked the user for input.
      #
      # @param api_function_calls [Array<Hash>] with :name, :input, and :id keys
      # @return [void]
      def process_function_calls(api_function_calls)
        results = dispatch_tool_calls(api_function_calls) do |api_function_call|
          process_tool_call_function(api_function_call)
        end
        return unless results

        content = api_function_calls.zip(results).map do |api_function_call, result|
          ::Anthropic::Models::ToolResultBlockParam.new(
            type:        "tool_result",
            tool_use_id: api_function_call[:id],
            content:     result.to_json,
            is_error:    result.is_a?(MCPBridge::ErrorResult)
          )
        end

        api_message = ::Anthropic::Models::MessageParam.new(role: "user", content:)
        message     = Anthropic::Transforms.gem_to_hash(api_message)

        message_stack.push(message)
      end

      # Executes a single tool call via callback. A call that failed on a
      # bridged MCP server returns an +MCPBridge::ErrorResult+, which
      # {#process_function_calls} flags with `is_error` so the model reads its
      # content as the failure it describes.
      #
      # @param api_function_call [Hash] with :name, :input, and :id keys
      # @return [Object] the tool's result
      def process_tool_call_function(api_function_call)
        instrument("tool_call.active_agent", tool_name: api_function_call[:name]) do
          call_tool_function(api_function_call[:name], **api_function_call[:input])
        end
      end

      # Processes completed API response and handles JSON format retries.
      #
      # When response_format is json_object and the response fails JSON validation,
      # recursively retries the request to obtain well-formed JSON. With the
      # lead-in (see {#json_object_prefill?}), the unparseable answer stays in the
      # conversation and the retry ends on a new lead-in after it. Without it,
      # the answer is dropped and the same request is sent again.
      #
      # @see BaseProvider#process_prompt_finished
      # @param api_response [Anthropic::Models::Message]
      # @return [Common::PromptResponse, nil]
      def process_prompt_finished(api_response = nil)
        # Convert gem object to hash so that raw_response[:usage] works
        api_response_hash = api_response ? Anthropic::Transforms.gem_to_hash(api_response) : nil

        common_response = super(api_response_hash)
        return common_response if common_response.awaiting_input?

        # If we failed to get the expected well formed JSON Object Response, recursively try again
        if request.response_format&.dig(:type) == "json_object" && common_response.message.parsed_json.nil? && json_format_retry_count > 0
          self.json_format_retry_count -= 1

          # No lead-in follows the answer here, so keeping it would end the
          # retry on an assistant turn: a prefill.
          message_stack.pop unless json_object_prefill?

          resolve_prompt
        else
          common_response
        end
      end

      # Reconstructs JSON responses that were split due to Anthropic format constraints.
      #
      # Anthropic's API doesn't natively support json_object response format, so we
      # simulate it by having the assistant echo a JSON lead-in ("Here is the JSON requested:\n{"),
      # then send the response back for completion. This method detects and reverses
      # that workaround by stripping the lead-in message and prepending "{" to the response.
      #
      # The response to a request sent without the lead-in (see
      # {#json_object_prefill?}) is returned as is. The brace goes on the last
      # block that carries `text`. Blocks without it, such as `thinking`, are
      # skipped.
      #
      # @see BaseProvider#process_prompt_finished_extract_messages
      # @param api_response [Hash] API response with content blocks
      # @return [Array<Hash>, nil]
      def process_prompt_finished_extract_messages(api_response)
        return unless api_response

        # Get the last message (may be either Hash or gem object)
        last_message = request.messages.last
        last_role    = last_message.is_a?(Hash) ? last_message[:role]    : last_message&.role
        last_content = last_message.is_a?(Hash) ? last_message[:content] : last_message&.content

        # Check if the last message in request is the JSON lead-in prompt
        if last_role.to_sym == :assistant && last_content == JSON_RESPONSE_FORMAT_LEAD_IN
          # Remove the lead-in message from the request
          request.messages.pop

          # Prepend "{" to the response's JSON text block
          if (text_block = Array(api_response[:content]).reverse.find { |block| block.is_a?(Hash) && block[:text].is_a?(String) })
            text_block[:text] = "{#{text_block[:text]}"
          end
        end

        [ api_response ]
      end

      # Extracts tool_use blocks from message_stack and parses JSON inputs.
      #
      # Handles JSON buffer parsing for gem versions and string inputs for gem >= 1.14.0.
      #
      # @see BaseProvider#process_prompt_finished_extract_function_calls
      # @return [Array<Hash>] with :name, :input, and :id keys
      def process_prompt_finished_extract_function_calls
        message_stack.pluck(:content).flatten.select { _1 in { type: "tool_use" } }.map do |api_function_call|
          json_buf = api_function_call.delete(:json_buf)
          api_function_call[:input] = JSON.parse(json_buf, symbolize_names: true) if json_buf.present?

          # Handle case where :input is still a JSON string (gem >= 1.14.0)
          # For tools with no parameters, input may be an empty string
          if api_function_call[:input].is_a?(String)
            if api_function_call[:input].present?
              api_function_call[:input] = JSON.parse(api_function_call[:input], symbolize_names: true)
            else
              api_function_call[:input] = {}
            end
          end

          api_function_call
        end
      end
    end
  end
end
