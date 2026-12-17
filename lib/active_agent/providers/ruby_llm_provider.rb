# frozen_string_literal: true

require_relative "_base_provider"
require_relative "../prompt_caching"

require_gem!(:ruby_llm, __FILE__)

require_relative "ruby_llm/_types"
require_relative "ruby_llm/tool_proxy"

module ActiveAgent
  module Providers
    # Provider for RubyLLM's unified API, supporting 15+ LLM providers
    # (OpenAI, Anthropic, Gemini, Bedrock, Azure, Ollama, etc.).
    #
    # RubyLLM resolves which backend serves a request from the model ID; the
    # platform option pins it when a model ID is served by more than one
    # (e.g. Gemini models on the Gemini API vs Vertex AI).
    #
    # Uses RubyLLM's provider-level API (provider.complete()) rather than
    # the high-level Chat object to avoid conflicts with ActiveAgent's own
    # conversation management and tool execution loop.
    #
    # @see BaseProvider
    class RubyLLMProvider < BaseProvider
      # @return [RubyLLM::EmbeddingRequestType] embedding request type
      def self.embed_request_type
        RubyLLM::EmbeddingRequestType.new
      end

      protected

      # Clears tool_choice between turns to prevent infinite tool-calling loops.
      def prepare_prompt_request
        prepare_prompt_request_tools
        super
      end

      # Executes a prompt request via RubyLLM's provider-level API.
      #
      # Resolves the appropriate provider from the model ID, converts
      # ActiveAgent messages/tools to RubyLLM format, and calls
      # provider.complete().
      #
      # @param parameters [Hash] serialized request parameters
      # @return [Hash] normalized API response, or metadata for a streamed turn
      def api_prompt_execute(parameters)
        @resolved_model_id = parameters[:model] || options.model
        resolve_ruby_llm_provider!(@resolved_model_id)

        # Convert messages to RubyLLM format
        messages = build_ruby_llm_messages(parameters)

        # Convert tools to RubyLLM format
        tools = build_ruby_llm_tools(parameters[:tools])

        # Build kwargs for provider.complete (tools, temperature, model are required)
        kwargs = {
          model: @ruby_llm_model,
          tools: tools || {},
          temperature: parameters[:temperature] || options.temperature
        }
        schema = ruby_llm_schema(parameters[:response_format])
        kwargs[:schema] = schema if schema

        tool_prefs = ruby_llm_tool_prefs(tools)
        kwargs[:tool_prefs] = tool_prefs if tool_prefs

        # RubyLLM 2 renamed params: and exposes a provider-neutral token limit.
        max_tokens = parameters[:max_tokens] || options.max_tokens
        if max_tokens
          if ruby_llm_v2?
            kwargs[:max_output_tokens] = max_tokens
          else
            kwargs[:params] = { max_tokens: max_tokens }
          end
        end

        # Blank means unset, as from an ERB value whose variable is unset.
        if (protocol = options.protocol.presence)
          raise ArgumentError, "The protocol option needs ruby_llm 2.0 or newer, and #{::RubyLLM::VERSION} is loaded" unless ruby_llm_v2?

          kwargs[:protocol] = protocol.to_sym
        end

        if parameters[:stream]
          stream_proc = parameters[:stream]
          @stream_tool_calls = {}
          @stream_response = { model: @resolved_model_id, stop_reason: "end_turn" }

          # For streaming, pass a block that forwards chunks
          @ruby_llm_provider.complete(messages, **kwargs) do |chunk|
            stream_proc.call(chunk)
          end

          @stream_response
        else
          response = @ruby_llm_provider.complete(messages, **kwargs)
          normalize_ruby_llm_response(response, @resolved_model_id)
        end
      end

      # Executes an embedding request via RubyLLM.
      #
      # @param parameters [Hash] serialized embedding request parameters
      # @return [Hash] normalized embedding response with symbol keys
      def api_embed_execute(parameters)
        model_id = parameters[:model] || options.model
        resolve_ruby_llm_provider!(model_id)

        input = parameters[:input]
        inputs = input.is_a?(Array) ? input : [ input ]
        input_tokens = nil

        data = inputs.map.with_index do |text, index|
          embedding_model = ruby_llm_v2? ? @ruby_llm_model : model_id
          embedding = @ruby_llm_provider.embed(text, model: embedding_model, dimensions: parameters[:dimensions])
          count = if ruby_llm_v2?
            embedding.tokens&.input
          else
            # RubyLLM 1.x also uses zero when the provider omitted usage.
            embedding.input_tokens if embedding.input_tokens&.positive?
          end
          input_tokens = (input_tokens || 0) + count if count

          {
            object: "embedding",
            index: index,
            embedding: embedding.vectors
          }
        end

        response = {
          object: :list,
          data: data,
          model: model_id
        }
        response[:usage] = { input_tokens: input_tokens, total_tokens: input_tokens } if input_tokens
        response
      end

      # Processes streaming chunks from RubyLLM.
      #
      # Handles RubyLLM::Chunk objects, building up the message in message_stack.
      #
      # @param chunk [RubyLLM::Chunk] streaming chunk
      # @return [void]
      def process_stream_chunk(chunk)
        instrument("stream_chunk.active_agent")

        broadcast_stream_open

        if message_stack.empty? || !message_stack.last.is_a?(Hash) || message_stack.last[:role] != "assistant"
          message_stack.push({ role: "assistant", content: "" })
        end

        message = message_stack.last

        # Append content delta
        if chunk.content
          message[:content] ||= ""
          message[:content] += chunk.content
          broadcast_stream_update(message, chunk.content)
        end

        # Handle tool calls in chunk
        if chunk.tool_calls&.any?
          message[:tool_calls] ||= []
          each_tool_call(chunk.tool_calls) do |key, tool_call|
            # Only the first delta of a call has its ID and name; the rest
            # are fragments of its arguments. A fragment belongs to the call
            # that shares its stream key (the index RubyLLM 2 numbers calls
            # by), or, without one as RubyLLM 1.16 leaves it for OpenAI, to
            # the latest call. RubyLLM 1.16 cannot preserve interleaved
            # OpenAI calls: its parser drops their indices and fragments.
            call_id = streamed_tool_call_id(tool_call)
            existing = if call_id
              message[:tool_calls].find { |tc| tc[:id] == call_id }
            else
              @stream_tool_calls[key] || message[:tool_calls].last
            end
            fragment = streamed_tool_arguments(tool_call.arguments)
            if existing
              existing[:function][:arguments] += fragment
            else
              existing = {
                id: call_id,
                type: "function",
                function: {
                  name: tool_call.name,
                  arguments: fragment
                }
              }
              message[:tool_calls] << existing
            end
            @stream_tool_calls[key] = existing unless key.nil?
          end
        end

        # Counts arrive in separate chunks (Anthropic sends input at the start
        # and output at the end). They are cumulative for this turn, so merge
        # reported fields rather than adding each chunk's counts. The total is
        # stamped after the merge: a later chunk often carries only output, and
        # its own total would drop the cache already counted.
        if (usage = ruby_llm_usage(chunk))
          merged = (@stream_response[:usage] ||= {})
          merged.merge!(usage) do |field, previous, current|
            # Chat Completions synthesizes zero when cache writes are omitted.
            # That cannot erase writes already counted in this turn.
            field == :cache_creation_tokens && current == 0 ? previous : current
          end
          merged[:total_tokens] = ruby_llm_total_tokens(merged)
        end
        if chunk.respond_to?(:finish_reason) && chunk.finish_reason
          @stream_response[:stop_reason] = ruby_llm_stop_reason(chunk, tool_calls: message[:tool_calls])
        elsif message[:tool_calls]&.any? && @stream_response[:stop_reason] == "end_turn"
          @stream_response[:stop_reason] = "tool_use"
        end

        # The base provider finishes the turn after api_prompt_execute returns
        # its metadata, once every chunk has been consumed.
      end

      # Extracts messages from the completed API response.
      #
      # @param api_response [Hash, nil] normalized response or stream metadata
      # @return [Array<Hash>, nil]
      def process_prompt_finished_extract_messages(api_response)
        return nil unless api_response
        return nil if request.stream

        [ api_response ]
      end

      # Extracts tool/function calls from the last message in the stack.
      #
      # Converts RubyLLM's tool_calls format to ActiveAgent's expected format
      # with parsed JSON arguments.
      #
      # @return [Array<Hash>, nil] tool calls or nil
      def process_prompt_finished_extract_function_calls
        last_message = message_stack.last
        return nil unless last_message.is_a?(Hash)

        tool_calls = last_message[:tool_calls]
        return nil unless tool_calls&.any?

        tool_calls.map do |tc|
          args = tc.dig(:function, :arguments)
          parsed_args = if args.is_a?(String) && args.present?
            JSON.parse(args, symbolize_names: true)
          elsif args.is_a?(Hash)
            args.deep_symbolize_keys
          else
            {}
          end

          {
            id: tc[:id],
            name: tc.dig(:function, :name),
            input: parsed_args
          }
        end
      end

      # Extracts function names from tool_calls in assistant messages on the stack.
      #
      # @return [Array<String>]
      def extract_used_function_names
        message_stack
          .select { |msg| msg[:role] == "assistant" && msg[:tool_calls] }
          .flat_map { |msg| msg[:tool_calls] }
          .map { |tc| tc.dig(:function, :name) }
          .compact
      end

      # Returns true if tool_choice forces any tool to be used.
      #
      # Accepts "required" or :required, as ruby_llm_tool_prefs does.
      #
      # @return [Boolean]
      def tool_choice_forces_required?
        request.tool_choice.to_s == "required"
      end

      # Returns [true, name] if tool_choice forces a specific tool. The name
      # is a String, like the names extract_used_function_names returns,
      # whether the choice gave it as a String or a Symbol.
      #
      # @return [Array<Boolean, String|nil>]
      def tool_choice_forces_specific?
        if request.tool_choice.is_a?(Hash)
          [ true, request.tool_choice[:name]&.to_s ]
        else
          [ false, nil ]
        end
      end

      # Executes tool calls and pushes results to message_stack. Pushes
      # nothing when a call paused for the user.
      #
      # @param tool_calls [Array<Hash>] with :id, :name, :input keys
      # @return [void]
      def process_function_calls(tool_calls)
        results = dispatch_tool_calls(tool_calls) do |tool_call|
          instrument("tool_call.active_agent", tool_name: tool_call[:name]) do
            call_tool_function(tool_call[:name], **tool_call[:input])
          end
        end
        return unless results

        tool_calls.zip(results).each do |tool_call, content|
          message_stack.push({
            role: "tool",
            tool_call_id: tool_call[:id],
            content: content.to_json
          })
        end
      end

      # api_prompt_execute always returns a normalized Hash (stream metadata
      # carries the final usage and stop reason without another message),
      # so no additional normalization is needed for instrumentation.
      # Inherits default api_response_normalize from BaseProvider.

      private

      # Maps the request's tool_choice to RubyLLM's tool_prefs. Without it
      # the model is free to answer without calling a tool even when the
      # caller requires one. Nil once ToolChoiceClearing has cleared it, so
      # a follow-up turn is not forced into another call.
      #
      # @param tools [Hash, nil] RubyLLM tools sent with this request
      # @return [Hash, nil]
      def ruby_llm_tool_prefs(tools)
        return nil if tools.blank?

        choice = request.tool_choice
        choice = (choice[:name] || choice["name"]) if choice.is_a?(Hash)
        return nil if choice.blank?

        { choice: choice.to_sym }
      end

      def ruby_llm_v2?
        Gem.loaded_specs.fetch("ruby_llm").version.segments.first >= 2
      end

      # Resolves and caches the RubyLLM provider for the given model.
      #
      # Reuses the cached provider if the model hasn't changed (e.g., during
      # multi-turn tool calling loops).
      #
      # The platform option is forwarded as RubyLLM's provider: so a model ID
      # served by several backends (e.g. gemini-2.5-flash on the Gemini API
      # and Vertex AI) can be pinned instead of resolving by RubyLLM's
      # registry preference.
      #
      # @param model_id [String] model identifier
      # @return [void]
      def resolve_ruby_llm_provider!(model_id)
        return if @ruby_llm_provider && @cached_model_id == model_id

        @cached_model_id = model_id
        @ruby_llm_model, @ruby_llm_provider = ::RubyLLM::Models.resolve(
          model_id,
          provider: options.platform&.to_sym,
          config: ::RubyLLM.config
        )
      end

      # Converts ActiveAgent messages to RubyLLM message format.
      #
      # Prepends system instructions as the first message if present.
      #
      # @param parameters [Hash] request parameters
      # @return [Array<Hash>] RubyLLM-formatted messages
      def build_ruby_llm_messages(parameters)
        messages = []

        # Add system instructions, one message each: instructions may be an
        # Array, and a text block among them keeps its cache breakpoint
        Array.wrap(parameters[:instructions]).compact_blank.each do |instruction|
          messages << ::RubyLLM::Message.new(role: :system, **ruby_llm_instruction(instruction))
        end

        # Convert each message
        (parameters[:messages] || []).each do |msg|
          ruby_llm_msg = if msg[:tool_call_id]
            ::RubyLLM::Message.new(
              role: :tool,
              content: msg[:content].to_s,
              tool_call_id: msg[:tool_call_id]
            )
          else
            attrs = {
              role: msg[:role].to_sym,
              content: extract_content_text(msg[:content])
            }
            attrs[:tool_calls] = convert_tool_calls_for_ruby_llm(msg[:tool_calls]) if msg[:tool_calls]
            ::RubyLLM::Message.new(**attrs)
          end

          messages << ruby_llm_msg
        end

        messages
      end

      # The Message keywords for one instruction. A String is sent as it is.
      # A text block (`{ type: "text", text:, cache_control: }`, as
      # ActiveAgent::PromptCaching.blocks returns them) keeps its breakpoint:
      #
      # - ruby_llm 2.x content is always a String, so the block becomes its
      #   text with `cache_until_here`, which ruby_llm renders as the
      #   backend's own cache boundary;
      # - ruby_llm 1.x sends an Anthropic model, on Anthropic's API or
      #   through OpenRouter, the block itself as raw content. Its other
      #   backends have no shape for a breakpoint and get the text.
      #
      # @param instruction [String, Hash]
      # @return [Hash]
      # @raise [Errors::InvalidRequest] for a block that is not text
      def ruby_llm_instruction(instruction)
        return { content: instruction } unless instruction.is_a?(Hash)

        block = instruction.deep_symbolize_keys
        unless block[:type].to_s == "text" && block[:text].is_a?(String)
          raise Errors::InvalidRequest.new(
            "The RubyLLM provider takes instructions as Strings or text blocks ({ type: \"text\", text: ... }), " \
            "not #{block[:type].inspect} content.",
            provider_tag: "RubyLLM"
          )
        end

        cache_control = block[:cache_control]
        if cache_control.blank?
          { content: block[:text] }
        elsif ruby_llm_v2?
          { content: block[:text], cache_until_here: true, cache_ttl: cache_control[:ttl] }.compact
        elsif ruby_llm_anthropic_model?
          { content: ::RubyLLM::Content::Raw.new([ block ]) }
        else
          { content: block[:text] }
        end
      end

      # Whether the resolved model takes Anthropic's cache_control blocks.
      def ruby_llm_anthropic_model?
        slug = @ruby_llm_provider.slug if @ruby_llm_provider.respond_to?(:slug)

        ActiveAgent::PromptCaching.anthropic_model?(provider: slug || options.platform, model: @resolved_model_id)
      end

      # Extracts plain text from various content formats.
      #
      # @param content [String, Array, Object] message content
      # @return [String]
      def extract_content_text(content)
        case content
        when String
          content
        when Array
          refuse_media_blocks!(content)
          content.select { |block| block.is_a?(Hash) && block[:type] == "text" }
                 .map { |block| block[:text] }
                 .join("\n")
        else
          content.to_s
        end
      end

      # Content block types that carry media rather than text, in the shapes
      # the OpenAI (Chat and Responses) and Anthropic transforms write.
      MEDIA_BLOCK_TYPES = %w[image image_url input_image audio input_audio file input_file document video].freeze

      # This provider sends RubyLLM text only, so an image, audio clip or
      # file would be dropped while the model answered as if it had seen
      # it. Such a request is refused before any provider call. Other
      # blocks that are not text (an earlier turn's reasoning) are still
      # left out.
      def refuse_media_blocks!(content)
        types = content.filter_map { |block| block[:type].to_s if block.is_a?(Hash) && MEDIA_BLOCK_TYPES.include?(block[:type].to_s) }.uniq
        return if types.empty?

        raise Errors::InvalidRequest.new(
          "The RubyLLM provider sends text only; this message has #{types.join(', ')} content, which it would drop. " \
          "Send it through a provider that accepts it, or as text.",
          provider_tag: "RubyLLM"
        )
      end

      # Converts ActiveAgent tool_calls to RubyLLM's ToolCall format.
      #
      # @param tool_calls [Array<Hash>] ActiveAgent format tool calls
      # @return [Hash] RubyLLM format { id => ToolCall }
      def convert_tool_calls_for_ruby_llm(tool_calls)
        return nil unless tool_calls

        tool_calls.each_with_object({}) do |tc, hash|
          id = tc[:id]
          call = ::RubyLLM::ToolCall.new(
            id: id,
            name: tc.dig(:function, :name) || tc[:name],
            arguments: ruby_llm_tool_arguments(tc.dig(:function, :arguments) || tc[:input])
          )
          hash[id] = call
        end
      end

      # ActiveAgent keeps a tool call's arguments as the JSON string the
      # model sent; RubyLLM takes them as a Hash and renders them itself
      # (JSON-encoded for OpenAI, as the input object for Anthropic).
      #
      # A string that is not valid JSON, such as arguments a model cut off
      # mid-way in a stored conversation, is passed through unchanged.
      #
      # @param arguments [String, Hash, nil]
      # @return [Hash, String]
      def ruby_llm_tool_arguments(arguments)
        case arguments
        when Hash
          arguments.deep_stringify_keys
        when String
          arguments.blank? ? {} : JSON.parse(arguments)
        else
          {}
        end
      rescue JSON::ParserError
        arguments
      end

      # Converts ActiveAgent's response_format to the schema RubyLLM's
      # complete takes, { name:, schema:, strict: }, filling the name and
      # strict flag in the way RubyLLM::Chat#with_schema does.
      #
      # A json_schema takes its name, schema and strict flag nested under
      # +json_schema+ or beside +type+, the two shapes the OpenAI providers
      # accept; a field given beside +type+ wins, as it does there.
      #
      # @param response_format [Hash, Symbol, String, nil] ActiveAgent common format
      # @return [Hash, nil] nil when the response is plain text
      # @raise [ArgumentError] for json_schema without a schema, and for any
      #   other type, including json_object, which RubyLLM has no mode for
      def ruby_llm_schema(response_format)
        return nil if response_format.nil?

        format = response_format.is_a?(Hash) ? response_format : { type: response_format.to_s }

        case format[:type].to_s
        when "text"
          nil
        when "json_schema"
          nested = format[:json_schema] || {}
          schema = format[:schema] || nested[:schema]
          raise ArgumentError, "RubyLLMProvider needs a schema for a json_schema response_format" unless schema

          strict = format.fetch(:strict) { nested[:strict] }
          { name: format[:name] || nested[:name] || "response", schema: schema, strict: strict != false }
        else
          raise ArgumentError, "RubyLLMProvider supports a json_schema or text response_format, not #{format[:type].inspect}; " \
                               "ruby_llm has no JSON object mode, so give json_schema a schema instead"
        end
      end

      # Converts ActiveAgent tool definitions to RubyLLM ToolProxy objects.
      #
      # @param tools [Array<Hash>, nil] ActiveAgent tool definitions
      # @return [Hash, nil] { "name" => ToolProxy }
      def build_ruby_llm_tools(tools)
        return nil unless tools&.any?

        tools.each_with_object({}) do |tool, hash|
          func = tool[:function] || tool
          proxy = RubyLLM::ToolProxy.new(
            name: func[:name],
            description: func[:description] || "",
            parameters: func[:parameters] || func[:input_schema] || {}
          )
          hash[proxy.name] = proxy
        end
      end

      # Converts a RubyLLM::Message response to a normalized hash.
      #
      # @param response [RubyLLM::Message] the response message
      # @param model_id [String, nil] the model used
      # @return [Hash] normalized response hash
      def normalize_ruby_llm_response(response, model_id)
        hash = {
          role: "assistant",
          content: response.content.to_s
        }

        # Handle tool calls
        if response.tool_calls&.any?
          hash[:tool_calls] = each_tool_call(response.tool_calls).map do |id, tc|
            {
              id: id,
              type: "function",
              function: {
                name: tc.name,
                arguments: tc.arguments.is_a?(String) ? tc.arguments : tc.arguments.to_json
              }
            }
          end
        end

        # Add stop_reason if available
        if response.respond_to?(:stop_reason) && response.stop_reason
          hash[:stop_reason] = response.stop_reason
        elsif response.respond_to?(:finish_reason) && response.finish_reason
          hash[:stop_reason] = ruby_llm_stop_reason(response)
        elsif response.tool_calls&.any?
          hash[:stop_reason] = "tool_use"
        else
          hash[:stop_reason] = "end_turn"
        end

        usage = ruby_llm_usage(response)
        if usage
          usage[:total_tokens] = ruby_llm_total_tokens(usage)
          hash[:usage] = usage
        end

        hash[:model] = model_id if model_id

        hash
      end

      # Yields each of a message's tool calls with its key. RubyLLM 1.x and
      # 2.0 to 2.1 keep them in a Hash keyed by call ID (or, on a streamed
      # chunk, by stream index), so iterating yields pairs. RubyLLM 2.2's
      # `ToolCall::Collection` yields the calls themselves and keeps the
      # keys behind `each_key`, in the same order.
      #
      # @param calls [Hash, #each_key, nil]
      # @return [Enumerator, Array] key and call pairs
      def each_tool_call(calls, &block)
        pairs = if calls.nil?
          []
        elsif calls.is_a?(Hash)
          calls.to_a
        elsif calls.respond_to?(:each_key)
          calls.each_key.to_a.zip(calls.each.to_a)
        else
          calls.each.to_a.map { |call| [ call.id, call ] }
        end
        block ? pairs.each(&block) : pairs
      end

      # The provider's ID for a streamed tool call, present on its first
      # delta and nil on the fragments. RubyLLM 2.2 keeps it in
      # `provider_call_id` and leaves `id` (its own identifier, assigned when
      # the message completes) nil on a chunk; earlier releases put the
      # provider's ID in `id`.
      #
      # @param tool_call [RubyLLM::ToolCall]
      # @return [String, nil]
      def streamed_tool_call_id(tool_call)
        provider_id = tool_call.provider_call_id if tool_call.respond_to?(:provider_call_id)
        provider_id = nil if provider_id.to_s.empty?
        provider_id || tool_call.id
      end

      # A streamed tool call's arguments as the text they add to the JSON
      # string the call builds up. Most APIs stream that string; Anthropic
      # opens a call with an empty Hash for its input, and Gemini sends the
      # arguments whole as a Hash.
      #
      # @param arguments [String, Hash, nil]
      # @return [String]
      def streamed_tool_arguments(arguments)
        case arguments
        when String then arguments
        when Hash then arguments.empty? ? "" : arguments.to_json
        else ""
        end
      end

      # ruby_llm's normalized finish reason as the stop reason ActiveAgent
      # reports. A response that asks for tools is tool_use however the API
      # ends it: OpenAI's Responses API ends one with :stop. A reason
      # ActiveAgent has no name for, such as Anthropic's :pause_turn, is kept
      # as the provider spelled it.
      #
      # @param response [RubyLLM::Message] carrying a finish_reason
      # @return [String]
      def ruby_llm_stop_reason(response, tool_calls: response.tool_calls)
        return "tool_use" if response.finish_reason == :stop && tool_calls&.any?

        { stop: "end_turn", tool_calls: "tool_use" }.fetch(response.finish_reason, response.finish_reason.to_s)
      end

      # The tokens ruby_llm counted for the response, or nil when it counted
      # none: the message has no Tokens then in ruby_llm 1.x. RubyLLM counts
      # cached tokens apart from the input, so input_tokens leaves them out.
      # A count the provider left out is left out here too, and Usage reads it
      # as zero. Total is not set here: a stream merges these hashes field by
      # field and stamps the total once the merge is done.
      #
      # @param response [RubyLLM::Message]
      # @return [Hash, nil] Common::Usage attributes
      def ruby_llm_usage(response)
        if response.respond_to?(:tokens)
          tokens = response.tokens
          return unless tokens

          usage = {
            input_tokens: tokens.input,
            output_tokens: tokens.output,
            cached_tokens: tokens.cache_read,
            cache_creation_tokens: tokens.cache_write,
            reasoning_tokens: tokens.thinking
          }.compact
          # ruby_llm's OpenAI parser reports cache_write: 0 for a response or
          # chunk that carries no usage at all, so a zero cache or thinking
          # count is not a count. Input and output are, even at zero.
          usage if usage[:input_tokens] || usage[:output_tokens] || usage.values.any?(&:positive?)
        elsif response.respond_to?(:input_tokens) && response.input_tokens
          {
            input_tokens: response.input_tokens,
            output_tokens: response.output_tokens
          }.compact
        end
      end

      # Every token the response processed. ruby_llm's input excludes cache
      # reads and writes: OpenAI and Gemini subtract them from the prompt
      # count, and Anthropic already reports them apart from input_tokens.
      # Output already includes thinking when that is billed as output, so
      # reasoning_tokens is not added again.
      #
      # @param usage [Hash] fields from {#ruby_llm_usage}, after a stream merge
      # @return [Integer]
      def ruby_llm_total_tokens(usage)
        %i[input_tokens output_tokens cached_tokens cache_creation_tokens].sum { |key| usage[key] || 0 }
      end
    end
  end
end
