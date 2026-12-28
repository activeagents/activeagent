require "active_support/delegation"

require_relative "common/response"
require_relative "concerns/exception_handler"
require_relative "concerns/input_requests"
require_relative "concerns/instrumentation"
require_relative "concerns/mcp_serving"
require_relative "concerns/previewable"
require_relative "concerns/tool_choice_clearing"

# @private
GEM_LOADERS = {
  anthropic: [ "anthropic", [ ">= 1.12", "< 3" ], "anthropic" ],
  openai:    [ "openai",    [ ">= 0.34", "< 2" ], "openai" ],
  # Keep a tested floor: 1.2 lacks the provider APIs this adapter uses.
  ruby_llm:  [ "ruby_llm",  [ ">= 1.16", "< 3" ], "ruby_llm" ]
}

# Gems that define the same top-level constant as the client a provider asks
# for. A bundle can then look like it already satisfies the provider while the
# gem it actually needs is missing.
#
# `openai` and `ruby-openai` both define `OpenAI`, and only the former carries
# the typed request models every OpenAI-family provider is written against — so
# "add the openai gem" reads as nonsense to someone whose bundle already has an
# `OpenAI` constant.
#
# @private
GEM_CONFLICTS = {
  openai: { gem: "ruby-openai", constant: "OpenAI" }
}.freeze

# Requires a provider's gem dependency.
#
# @param type [Symbol] provider type (:anthropic, :openai)
# @param file_name [String] for error context
# @return [void]
# @raise [LoadError] when the gem is not installed, when the loaded version is
#   outside the supported range, or when something else already defines the
#   client constant
def require_gem!(type, file_name)
  gem_name, requirement, package_name = GEM_LOADERS.fetch(type)
  requirements = Array(requirement)
  provider_name = file_name.split("/").last.delete_suffix(".rb").camelize

  begin
    gem(gem_name, *requirements)
    require(package_name)
  rescue LoadError
    loaded = Gem.loaded_specs[gem_name]
    if loaded && !Gem::Requirement.new(requirement).satisfied_by?(loaded.version)
      raise LoadError, "#{provider_name} supports the '#{gem_name}' gem #{requirements.join(', ')}, but #{loaded.version} is loaded. " \
                       "Add `gem \"#{gem_name}\", #{requirements.map(&:inspect).join(', ')}` to your Gemfile and run `bundle update #{gem_name}`."
    end

    if (conflict = gem_conflict_for(type))
      if conflict[:gem]
        raise LoadError, "#{provider_name} needs the '#{gem_name}' gem, but this bundle has '#{conflict[:gem]}'. " \
                         "Both define #{conflict[:constant]}, so the two cannot be installed together — " \
                         "replace `gem \"#{conflict[:gem]}\"` with `gem \"#{gem_name}\"` in your Gemfile and run `bundle install`."
      end

      where = conflict[:file] ? "in #{conflict[:file]}" : "elsewhere"
      raise LoadError, "#{provider_name} needs the '#{gem_name}' gem, which defines #{conflict[:constant]}, " \
                       "but #{conflict[:constant]} is already defined #{where}. " \
                       "Rename or remove that definition, then add `gem \"#{gem_name}\"` to your Gemfile and run `bundle install`."
    end

    raise LoadError, "The '#{gem_name}' gem is required for #{provider_name}. Please add it to your Gemfile and run `bundle install`."
  end
end

# Finds what already defines the constant the provider's client gem needs,
# when that is not the gem itself.
#
# @param type [Symbol] provider type
# @return [Hash, nil] `{ gem:, constant: }` when the conflicting gem in
#   GEM_CONFLICTS is present, `{ constant:, file: }` when something else
#   defines the constant (`file` is nil when Ruby cannot tell where), or nil
# @api private
def gem_conflict_for(type)
  conflict = GEM_CONFLICTS[type]
  return unless conflict
  return conflict if Gem.loaded_specs.key?(conflict[:gem])

  # With the provider's own gem activated, requiring it is what failed. The
  # gem may have defined the constant itself before failing, and a clash with
  # a definition from anywhere else raises TypeError, not LoadError.
  return if Gem.loaded_specs.key?(GEM_LOADERS.fetch(type).first)

  constant = conflict[:constant]
  location = Object.const_source_location(constant)
  return unless location

  # `const_source_location` places a pending autoload, which is how Zeitwerk
  # defines an application's constants, at the line that registered it rather
  # than in the file that will define the constant.
  file = Object.autoload?(constant) || location.first

  # RubyGems installs a gem into a directory named `<name>-<version>`
  # (`ruby-openai-8.3.0`), so the path identifies the gem even when its files
  # were loaded without activating it.
  return conflict if file&.match?(%r{/#{Regexp.escape(conflict[:gem])}-\d[^/]*/})

  { constant: constant, file: file }
end

module ActiveAgent
  module Providers
    # Orchestrates LLM provider API requests, streaming, and multi-turn tool calling.
    #
    # Each provider (OpenAI, Anthropic, etc.) subclasses this to implement
    # provider-specific API interactions.
    #
    # @abstract Subclasses must implement {#api_prompt_execute},
    #   {#process_stream_chunk}, {#process_prompt_finished_extract_messages},
    #   and {#process_prompt_finished_extract_function_calls}
    class BaseProvider
      extend ActiveSupport::Delegation

      include ExceptionHandler
      include InputRequests
      include Instrumentation
      include MCPServing
      include Previewable
      include ToolChoiceClearing

      class ProvidersError < StandardError; end

      attr_internal :options, :context, :trace_id,      # Setup
                    :request, :message_stack,          # Runtime
                    :stream_broadcaster, :streaming,   # Callback (Streams)
                    :stream_completion_pending,        # Callback (Streams)
                    :stream_completion_result,         # Callback (Streams)
                    :stream_finish_reason,             # Callback (Streams)
                    :tools_function,                   # Callback (Tools)
                    :tool_observer,                    # Callback (Tools, MCP-served calls)
                    :usage_stack,                      # Usage Tracking
                    :stream_usage_index,               # Usage Tracking (Streams)
                    :max_tool_turns, :tool_turns,      # Tool-loop safety
                    :instrumentation_enabled          # Per-generation privacy

      # Upper bound on tool-calling round-trips within one generation. A
      # model that keeps emitting tool calls otherwise recurses until the
      # provider stops it — override per agent/prompt with max_tool_turns:.
      DEFAULT_MAX_TOOL_TURNS = 25

      # @return [String] e.g., "Anthropic", "OpenAI"
      def self.service_name
        name.split("::").last.delete_suffix("Provider")
      end

      # @return [String] e.g., "Anthropic", "OpenAI::Chat"
      def self.tag_name
        name.delete_prefix("ActiveAgent::Providers::").delete_suffix("Provider")
      end

      # @return [Module] e.g., ActiveAgent::Providers::OpenAI
      def self.namespace
        "#{name.deconstantize}::#{service_name}".safe_constantize
      end

      # @return [Class]
      def self.options_klass
        namespace::Options
      end

      # @return [ActiveModel::Type::Value] for prompt casting/serialization
      def self.prompt_request_type
        namespace::RequestType.new
      end

      # @return [ActiveModel::Type::Value] for embedding casting/serialization
      # @raise [NotImplementedError] when provider doesn't support embeddings
      def self.embed_request_type
        fail(NotImplementedError)
      end

      delegate :service_name, :tag_name, :namespace, :options_klass, :prompt_request_type, :embed_request_type, to: :class

      # @param kwargs [Hash] configuration and callbacks
      # @option kwargs [Symbol] :service validates against provider's service name
      # @option kwargs [Proc] :stream_broadcaster for streaming events (:open, :update, :close)
      # @option kwargs [Proc] :tools_function to execute tool/function calls
      # @raise [RuntimeError] when service name doesn't match provider
      def initialize(kwargs = {})
        assert_service!(kwargs.delete(:service))

        configure_exception_handler(
          exception_handler: kwargs.delete(:exception_handler)
        )

        self.trace_id           = kwargs[:trace_id]
        self.stream_broadcaster = kwargs.delete(:stream_broadcaster)
        self.streaming          = false
        self.tools_function     = kwargs.delete(:tools_function)
        self.tool_observer      = kwargs.delete(:tool_observer)
        self.max_tool_turns     = kwargs.delete(:max_tool_turns) || DEFAULT_MAX_TOOL_TURNS
        self.tool_turns         = 0
        self.instrumentation_enabled = kwargs.delete(:instrumentation) != false
        self.generation_action_name  = kwargs.delete(:action_name)
        self.tool_approvals          = normalize_tool_approvals(kwargs.delete(:requires_approval))
        self.input_request_resume    = kwargs.delete(:input_request_resume)
        self.announce_input_requests = kwargs.delete(:announce_input_requests) != false
        self.options            = options_klass.new(kwargs.extract!(*options_klass.keys))
        self.context            = kwargs
        self.message_stack      = []
        self.usage_stack        = []
        self.stream_completion_pending = false
        self.stream_completion_result  = nil
        self.stream_usage_index        = nil
      end

      # Generates prompt preview without executing the API call.
      #
      # @return [String] markdown-formatted preview
      def preview
        self.request = prompt_request_type.cast(preview_context.except(:trace_id))
        preview_prompt
      end

      # Executes prompt request with error handling and instrumentation.
      #
      # The generation is wrapped so that a client-side MCP bridge is released
      # however it ends. A bridged server holds a live connection — for a
      # `command:` server, a process — and the tool loop that uses it finishes
      # here, inside `resolve_prompt`, streaming included.
      #
      # @return [ActiveAgent::Providers::Common::PromptResponse]
      def prompt
        self.request = prompt_request_type.cast(prompt_context.except(:trace_id))

        instrument("prompt.active_agent") do |payload|
          response = input_request_resume ? resume_prompt : resolve_prompt
          instrumentation_prompt_payload(payload, request, response)

          response
        end
      ensure
        mcp_release_bridge!
      end

      # Executes embedding request with error handling and instrumentation.
      #
      # @return [ActiveAgent::Providers::Common::EmbedResponse]
      def embed
        self.request = embed_request_type.cast(context.except(:trace_id))

        instrument("embed.active_agent") do |payload|
          response = resolve_embed
          instrumentation_embed_payload(payload, request, response)

          response
        end
      end

      protected

      # Request parameters for a real prompt, with `mcps:` resolved.
      #
      # Declarations the provider can serve itself are left in `mcps:` for it to
      # translate; the rest are served client-side by {MCPServing}, which exposes
      # their tools as ordinary tools the provider can already call.
      #
      # @return [Hash]
      def prompt_context = mcp_resolved_context

      # Request parameters for a preview, which resolves no client-side server:
      # discovering a server's tools means connecting to it, and a preview must
      # not perform I/O.
      #
      # @return [Hash]
      def preview_context = mcp_preview_context

      # Invokes a tool, on an MCP server when one provides it and on the agent's
      # own tool function otherwise.
      #
      # A call served by an MCP server never reaches the agent's tool function,
      # so it runs inside the `tool_observer`, when the agent has one, which sees
      # the call and its result without changing either.
      #
      # @param name [String] tool name
      # @param kwargs [Hash] tool arguments
      # @return [Object] the tool's result, or an {MCPBridge::ErrorResult} for
      #   a call that failed on an MCP server
      # @raise [ActiveAgent::InputRequest::UnsupportedProviderError] when the
      #   tool needs approval and the provider's tool loop never asked for it
      def call_tool_function(name, **kwargs)
        assert_approval_gate_reached!(name)
        return observe_mcp_tool_call(name, kwargs) { mcp_call_tool(name, **kwargs) } if mcp_owns_tool?(name)

        result = isolate_undispatched_tool_call { tools_function.call(name, **kwargs) }
        assert_input_request_supported!(result)
        result
      end

      # @param name [String]
      # @param arguments [Hash]
      # @yieldreturn [Object] the tool's result
      # @return [Object] the block's result
      def observe_mcp_tool_call(name, arguments, &call)
        return yield unless tool_observer

        tool_observer.call(name, arguments, &call)
      end

      # @param name [String, nil]
      # @raise [RuntimeError] when service name doesn't match provider
      def assert_service!(name)
        fail "Unexpected Service Name: #{name} != #{service_name}" if name && name != service_name
      end

      # @param name [String]
      # @param payload [Hash]
      # @yield block to instrument
      # @return [Object] block result
      def instrument(name, payload = {}, &block)
        return block&.call(payload) unless instrumentation_enabled

        full_payload = { provider: service_name, provider_module: tag_name, trace_id: }.merge(payload)
        ActiveSupport::Notifications.instrument(name, full_payload, &block)
      end

      # Orchestrates complete prompt request lifecycle.
      #
      # Handles recursive tool/function calling until completion.
      #
      # @return [ActiveAgent::Providers::Common::PromptResponse]
      def resolve_prompt
        # Each turn streams its own usage; see record_stream_usage.
        self.stream_usage_index = nil

        api_parameters = api_request_build(prepare_prompt_request, prompt_request_type)
        api_response = instrument("prompt.provider.active_agent") do |payload|
          raw_response = with_exception_handling { api_prompt_execute(api_parameters) }

          # Instrumentation Context Building
          # Normalize response for instrumentation (providers may return gem objects)
          normalized_response = api_response_normalize(raw_response)
          common_response = Common::PromptResponse.new(raw_response: normalized_response)
          instrumentation_prompt_payload(payload, self.request, common_response)
          usage_stack.push(common_response.usage) if common_response&.usage

          raw_response
        end

        return failed_prompt_response if handled_error

        # A stream that deferred its completion has already run
        # process_prompt_finished (including any tool-call recursion) from
        # stream_finished!, and holds the response it produced. Calling it a
        # second time here would re-run that work.
        return stream_completion_result if stream_completion_result

        begin
          process_prompt_finished(api_response)
        rescue Errors::ProviderError => exception
          rescue_with_handler(exception) || raise
          self.handled_error = exception
          failed_prompt_response
        end
      end

      # Orchestrates complete embedding request lifecycle.
      #
      # @return [ActiveAgent::Providers::Common::EmbedResponse]
      def resolve_embed
        api_parameters = api_request_build(self.request, embed_request_type)
        api_response = instrument("embed.provider.active_agent") do |payload|
          raw_response = with_exception_handling { api_embed_execute(api_parameters) }

          # Instrumentation Context Building
          common_response = Common::EmbedResponse.new(raw_response:)
          instrumentation_embed_payload(payload, self.request, common_response)

          raw_response
        end

        return failed_embed_response if handled_error

        process_embed_finished(api_response)
      end

      # Ends a generation whose error a rescue_from handler took. The failed
      # turn is dropped: its message may be cut short, and its tool calls must
      # not run.
      #
      # @return [Common::PromptResponse]
      def failed_prompt_response
        self.message_stack = []
        broadcast_stream_close

        build_prompt_response(nil, error: handled_error)
      end

      # @return [Common::EmbedResponse]
      def failed_embed_response
        Common::EmbedResponse.new(context:, raw_request: embed_request_type.serialize(request), data: [], error: handled_error)
      end

      # Prepares request for next iteration in multi-turn conversation.
      #
      # Appends accumulated messages and resets buffer for next cycle.
      #
      # @return [Request]
      def prepare_prompt_request
        self.request.messages = [ *request.messages, *message_stack ]
        self.message_stack    = []

        self.request
      end

      # @param request [Request]
      # @param request_type [ActiveModel::Type::Value] for serialization
      # @return [Hash] API request parameters
      def api_request_build(request, request_type)
        parameters          = request_type.serialize(request)

        if request.try(:stream)
          parameters[:stream] = process_stream
          parameters.deep_merge!(api_stream_usage_parameters)
        end

        if options.extra_headers.present?
          parameters[:request_options] = { extra_headers: options.extra_headers }.deep_merge(parameters[:request_options] || {})
        end

        parameters
      end

      # Extra request parameters needed to make the provider report token usage
      # while streaming.
      #
      # A streaming request returns its usage on a final chunk rather than in a
      # response body, and several providers only send that chunk when the
      # request asks for it. Providers that need such a flag override this;
      # the default asks for nothing, so a provider that reports usage
      # unconditionally — or not at all — is unaffected.
      #
      # @return [Hash]
      def api_stream_usage_parameters
        {}
      end

      # @return [Proc] for each response chunk
      def process_stream
        proc do |api_response_chunk|
          process_stream_chunk(api_response_chunk)
        end
      end

      # Executes prompt request against provider's API.
      #
      # @abstract
      # @param parameters [Hash]
      # @return [Object] provider-specific API response
      # @raise [NotImplementedError]
      def api_prompt_execute(parameters)
        unless parameters[:stream]
          api_prompt_executer.create(**parameters)
        else
          api_prompt_executer.stream(**parameters.except(:stream)).each(&parameters[:stream])
          stream_finished!
          nil
        end
      end

      # Runs the deferred end-of-generation work once a stream has drained.
      #
      # A chunk handler that completed the message marks the generation
      # pending rather than finishing inline, because providers emit their
      # usage chunk after the content is done — finishing inline would build
      # the response before usage is recorded. Handlers that finish inline
      # leave the flag unset and this is a no-op.
      #
      # @return [Object, nil] result of process_prompt_finished, if deferred
      def stream_finished!
        return unless stream_completion_pending

        self.stream_completion_pending = false
        self.stream_completion_result  = process_prompt_finished
      end

      # Returns provider-specific API executer for prompt requests.
      #
      # Since all currently implemented providers use stainless gems, subclasses
      # only need to override endpoint selection.
      #
      # @abstract
      # @return [Object] provider-specific API client
      # @raise [NotImplementedError]
      def api_prompt_executer
        fail NotImplementedError, "Subclass expected to implement"
      end

      # Normalizes API response for instrumentation.
      #
      # Providers that return gem objects (like Anthropic::Models::Message) should
      # override this to convert to a hash so usage data can be extracted.
      # By default, returns the response as-is (for providers returning hashes).
      #
      # @param api_response [Object] provider-specific API response
      # @return [Hash, Object] normalized response (preferably hash)
      def api_response_normalize(api_response)
        api_response
      end

      # Executes embedding request against provider's API.
      #
      # @abstract
      # @param request_parameters [Hash]
      # @return [Object] provider-specific embedding response
      # @raise [NotImplementedError]
      def api_embed_execute(request_parameters)
        fail NotImplementedError, "Subclass expected to implement"
      end

      # Processes a single streaming response chunk.
      #
      # @abstract
      # @param api_response_chunk [Object] provider-specific chunk format
      # @raise [NotImplementedError]
      def process_stream_chunk(api_response_chunk)
        fail NotImplementedError, "Subclass expected to implement"
      end

      # Records token usage carried on a streaming chunk.
      #
      # The non-streaming path pushes onto usage_stack in resolve_prompt, from
      # the response body. A streaming request has no response body — the
      # provider streams chunks and api_prompt_execute returns nil — so usage
      # would otherwise be lost, and every streamed generation reports zero
      # tokens and zero cost. Chunk handlers call this when they see usage so
      # the two paths converge on the same usage_stack.
      #
      # Ignores blank and all-zero payloads: providers send `usage: null` on
      # ordinary content chunks, and pushing those would add empty entries to
      # a stack that is summed with reduce(:+).
      #
      # A streamed usage payload is a running total for the turn, not a delta,
      # so the turn keeps a single entry that later payloads replace. Chat
      # Completions sends exactly one, on a final chunk, but Gemini's
      # OpenAI-compatible endpoint repeats a cumulative usage on every chunk —
      # summing those would report a turn's tokens many times over. Tool
      # calling still accumulates across turns: each turn enters resolve_prompt
      # and starts a fresh entry.
      #
      # @param raw_usage [Hash, Object, nil] provider-shaped usage payload
      # @return [void]
      def record_stream_usage(raw_usage)
        return if raw_usage.blank?

        # from_provider_usage only reads hashes, and the stainless gems hand
        # back model objects (e.g. OpenAI::Models::CompletionUsage), so an
        # unconverted object is silently dropped.
        raw_usage = raw_usage.deep_to_h if raw_usage.respond_to?(:deep_to_h)
        raw_usage = raw_usage.to_h if !raw_usage.is_a?(Hash) && raw_usage.respond_to?(:to_h)

        usage = Common::Usage.from_provider_usage(raw_usage)
        return if usage.blank?
        return if usage.total_tokens.to_i.zero? &&
                  usage.input_tokens.to_i.zero? &&
                  usage.output_tokens.to_i.zero?

        if stream_usage_index
          usage_stack[stream_usage_index] = usage
        else
          self.stream_usage_index = usage_stack.length
          usage_stack.push(usage)
        end
      end

      # Broadcasts stream open event.
      #
      # Fires once per request cycle, even during multi-turn tool calling.
      #
      # @return [void]
      def broadcast_stream_open
        return if streaming
        self.streaming = true

        instrument("stream_open.active_agent")
        stream_broadcaster.call(nil, nil, :open)
      end

      # Broadcasts stream update with message content delta.
      #
      # @param message [Hash, Object]
      # @param delta [String, nil]
      # @return [void]
      def broadcast_stream_update(message, delta = nil)
        stream_broadcaster.call(message, delta, :update)
      end

      # Broadcasts stream close event.
      #
      # Fires once per request cycle, even during multi-turn tool calling.
      #
      # @return [void]
      def broadcast_stream_close
        return unless streaming
        self.streaming = false

        instrument("stream_close.active_agent")
        stream_broadcaster.call(message_stack.last, nil, :close)
      end

      # Processes completed API response and handles tool calling recursion.
      #
      # Extracts messages and function calls. If tools were invoked,
      # executes them and recursively continues until completion.
      #
      # @param api_response [Object, nil] provider-specific response
      # @return [Common::PromptResponse, nil]
      def process_prompt_finished(api_response = nil)
        if (api_messages = process_prompt_finished_extract_messages(api_response))
          message_stack.push(*api_messages)
        end

        if (tool_calls = process_prompt_finished_extract_function_calls)&.any? && tool_turn_allowed?
          process_function_calls(tool_calls)
          return paused_prompt_response(api_response) if awaiting_input?

          resolve_prompt
        else

          # During a multi iteration process, we will internally open/close the stream
          # with the provider, but this should all look like one big stream to the agents
          # as they continue to work.
          broadcast_stream_close

          build_prompt_response(api_response)
        end
      end

      # @param api_response [Object, nil] provider-specific response
      # @param attributes [Hash] further response attributes
      # @return [Common::PromptResponse]
      def build_prompt_response(api_response, **attributes)
        # To convert the messages into common format we first need to merge the current
        # stack and then cast them to the provider type, so we can cast them out to common.
        messages = prompt_request_type.cast(
          messages: [ *request.messages, *message_stack ]
        ).messages

        # Create response object with usage_stack array for multi-turn cumulative tracking.
        # This will returned as it closes up the recursive stack
        Common::PromptResponse.new(
          context:,
          format: request.response_format,
          messages:,
          raw_request:  prompt_request_type.serialize(request),
          raw_response: api_response,
          streamed_finish_reason: stream_finish_reason,
          usages: usage_stack,
          **attributes
        )
      end

      # Counts a tool round-trip against the per-generation cap. When the
      # cap is hit the loop finishes cleanly with the messages gathered so
      # far (a partial result) instead of recursing indefinitely.
      #
      # @return [Boolean] whether another tool round-trip may run
      def tool_turn_allowed?
        self.tool_turns += 1
        return true if max_tool_turns.nil? || tool_turns <= max_tool_turns

        instrument("tool_turns_exceeded.active_agent", limit: max_tool_turns)
        false
      end

      # @abstract
      # @param api_response [Object]
      # @return [Array<Message>, nil]
      # @raise [NotImplementedError]
      def process_prompt_finished_extract_messages(api_response)
        fail NotImplementedError, "Subclass expected to implement"
      end

      # @abstract
      # @return [Array<Hash>, nil]
      # @raise [NotImplementedError]
      def process_prompt_finished_extract_function_calls
        fail NotImplementedError, "Subclass expected to implement"
      end

      # Never dispatch a tool with missing filters after a truncated response.
      def parse_tool_argument_object(json)
        parsed = JSON.parse(json, symbolize_names: true)
        return {} if parsed.nil?
        return parsed if parsed.is_a?(Hash)

        raise Errors::ProviderError.new("Expected a JSON object for tool arguments", provider_tag: tag_name)
      rescue JSON::ParserError
        raise Errors::ProviderError.new("Malformed JSON in tool arguments", provider_tag: tag_name)
      end

      # @param api_response [Hash]
      # @return [Common::EmbedResponse]
      def process_embed_finished(api_response)
        Common::EmbedResponse.new(
          context:,
          raw_request:  embed_request_type.serialize(request),
          raw_response: api_response,
          data: process_embed_finished_data(api_response)
        )
      end

      # Extracts embedding vectors from API response.
      #
      # Handles both list and single embedding response formats:
      # - List: `{ "data": [{ "embedding": [...] }] }`
      # - Single: `{ "embedding": [...] }`
      #
      # @param api_response [Hash]
      # @return [Array<Hash>] embedding objects with :index, :object, :embedding keys
      # @raise [RuntimeError] when response format is unexpected
      def process_embed_finished_data(api_response)
        case (type = api_response[:object].to_sym)
        when :list
          api_response[:data]
        when :embedding
          [ { index: 0 }.merge(api_response.slice(:index, :object, :embedding)) ]
        else
          fail "Unexpected Embed Object Type: #{type}"
        end
      end
    end
  end
end
