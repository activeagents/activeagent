# frozen_string_literal: true

require "active_support/core_ext/hash/except"
require "active_support/core_ext/module/anonymous"
require "active_support/core_ext/string/inflections"

require "active_agent/concerns/authorization"
require "active_agent/concerns/callbacks"
require "active_agent/concerns/delegation"
require "active_agent/concerns/input_requests"
require "active_agent/concerns/observers"
require "active_agent/concerns/parameterized"
require "active_agent/concerns/preview"
require "active_agent/concerns/provider"
require "active_agent/concerns/queueing"
require "active_agent/concerns/release"
require "active_agent/concerns/rescue"
require "active_agent/concerns/streaming"
require "active_agent/concerns/tooling"
require "active_agent/concerns/view"
require "active_agent/concerns/voice"

require "active_agent/providers/log_subscriber"

module ActiveAgent
  # Provides AI-powered agents with prompt generation, tool calling, and conversation management.
  #
  # @example Basic agent
  #   class MyAgent < ActiveAgent::Base
  #     generate_with :openai, model: "gpt-5"
  #
  #     def greet
  #       prompt instructions: "Greet the user warmly"
  #     end
  #   end
  #
  # @abstract
  class Base < AbstractController::Base
    abstract!

    include AbstractController::Rendering
    include AbstractController::Logger
    include AbstractController::Helpers
    include AbstractController::Translation
    include AbstractController::AssetPaths
    include AbstractController::Callbacks
    include AbstractController::Caching

    include Callbacks
    # After Rescue: the refusal handler is registered with rescue_from.
    include Delegation
    include InputRequests
    include Parameterized
    include Provider
    include Queueing
    include Release
    include Rescue
    include Streaming
    include Tooling
    include View
    include Voice

    # Last of the behaviour concerns: its rescue_from must sit on top of the
    # handlers an agent registers for its own authorization gem, so a host
    # mapping Pundit::NotAuthorizedError keeps deciding what a refusal means.
    include Authorization

    include Observers
    include Previews

    PROTECTED_OPTIONS = %i[exception_handler stream_broadcaster tools_function]
    PROTECTED_IVARS = AbstractController::Rendering::DEFAULT_PROTECTED_INSTANCE_VARIABLES + [ :@_action_has_layout ]

    # Logger instance for agent operations.
    #
    # Defaults to Rails.logger when used in Rails applications.
    # Must conform to Log4r or Ruby Logger interface.
    #
    # @return [Logger, nil]
    cattr_accessor :logger

    class_attribute :prompt_options
    class_attribute :embed_options

    class << self
      class_attribute :default_params, default: {
        mime_version: "1.0",
        charset: "UTF-8",
        content_type: "text/plain",
        parts_order: [ "text/markdown", "text/plain", "text/enriched", "text/html" ]
      }.freeze

      # Sets default parameters applied to all actions unless overridden.
      #
      # @param value [Hash, nil] parameters to merge, or nil to return current defaults
      # @return [Hash]
      #
      # @example
      #   default temperature: 0.7, max_tokens: 1000
      def default(value = nil)
        self.default_params = default_params.merge(value).freeze if value
        default_params
      end
      alias_method :default_params=, :default
    end

    # Configures generation provider and options for prompt generation.
    #
    # Options are merged with global provider config and inherited parent class options.
    # Instructions are never inherited from parent classes.
    #
    # @param provider_reference [Symbol, String] generation provider (:openai, :anthropic, etc.)
    # @param agent_options [Hash] configuration options shared across actions
    # @return [void]
    #
    # @example
    #   generate_with :openai, model: "gpt-5"
    def self.generate_with(provider_reference, **agent_options)
      previous_provider = prompt_provider_klass
      self.prompt_provider = provider_reference

      global_options    = provider_config_load(provider_reference)
      inherited_options = previous_provider == prompt_provider_klass ? (prompt_options || {}).except(:instructions) : {}
      inherited_options = scope_connection_options(inherited_options, global_options)

      self.prompt_options = global_options.merge(inherited_options).merge(agent_options)
    end

    # Configures embedding provider and options for embedding generation.
    #
    # @param provider_reference [Symbol, String] embedding provider (:openai, :anthropic, etc.)
    # @param agent_options [Hash] configuration options for embedding generation
    # @return [void]
    #
    # @example
    #   embed_with :openai, model: "text-embedding-3-large"
    def self.embed_with(provider_reference, **agent_options)
      previous_provider = embed_provider_klass
      self.embed_provider = provider_reference

      global_options    = provider_config_load(provider_reference)
      inherited_options = previous_provider == embed_provider_klass ? (embed_options || {}) : {}
      inherited_options = scope_connection_options(inherited_options, global_options)

      self.embed_options = global_options.merge(inherited_options).merge(agent_options)
    end

    # Options that bind credentials to a specific endpoint. When a subclass
    # selects a configured connection that defines any of these, inherited
    # values must not override or pair with them: a parent's inline API key
    # must never be sent to the selected connection's endpoint.
    CONNECTION_OPTION_KEYS = %i[
      api_key access_token base_url host uri_base
      organization organization_id project project_id
      api_version azure_resource deployment_id
      aws_access_key aws_secret_key aws_session_token
      aws_bearer_token aws_profile aws_region
    ].freeze

    # Drops inherited connection options when the selected connection
    # defines any of its own, so credentials stay scoped to the endpoint
    # they were configured for.
    def self.scope_connection_options(inherited_options, global_options)
      return inherited_options unless global_options.keys.map(&:to_sym).intersect?(CONNECTION_OPTION_KEYS)

      inherited_options.except(*CONNECTION_OPTION_KEYS, *CONNECTION_OPTION_KEYS.map(&:to_s))
    end
    private_class_method :scope_connection_options

    # @api private
    def self.method_missing(method_name, ...)
      if action_methods.include?(method_name.name)
        Generation.new(self, method_name, ...)
      else
        super
      end
    end
    private_class_method :method_missing

    # @api private
    def self.respond_to_missing?(method, include_all = false)
      action_methods.include?(method.name) || super
    end
    private_class_method :respond_to_missing?

    delegate :agent_name, to: :class

    # @!attribute [w] agent_name
    # Agent name override for custom view lookup paths.
    # @return [String]
    attr_writer :agent_name
    alias_method :controller_path, :agent_name

    # @!attribute [rw] prompt_options
    # Action-level prompt options merged with agent prompt options.
    # @return [Hash]
    attr_internal :prompt_options

    # @!attribute [rw] embed_options
    # Action-level embed options merged with agent embed options.
    # @return [Hash]
    attr_internal :embed_options

    # @api private
    def initialize # :nodoc:
      super
      self.prompt_options = (self.class.prompt_options&.deep_dup || {}).except(:trace_id)
      self.embed_options  = (self.class.embed_options&.deep_dup  || {}).except(:trace_id)
    end

    # Agent name used as a path for view lookup.
    #
    # @return [String] agent name or "anonymous" for anonymous agents
    def agent_name
      @agent_name ||= self.class.anonymous? ? "anonymous" : self.class.name.underscore
    end

    # Processes an agent action with ActiveSupport::Notifications instrumentation.
    #
    # Actions are triggered externally via Agent.action_name.generate_now or internally
    # through tool calls during AI generation workflows.
    #
    # @param method_name [Symbol, String] action method to process
    # @param args [Array]
    # @param kwargs [Hash]
    # @return [void]
    # @api private
    def process(method_name, *args, **kwargs)
      payload = { agent: self.class.name, action: method_name, args:, kwargs: }

      ActiveSupport::Notifications.instrument("process.active_agent", payload) do
        super
      end
    end

    # Merges action-level parameters into prompt context.
    #
    # Processing is deferred until execution to allow local overrides.
    #
    # @param messages [Array<String, Hash>] message strings or hashes to add to conversation
    # @param options [Hash] parameters to merge into prompt context
    # @return [void]
    #
    # @example
    #   def my_action
    #     prompt "User message", temperature: 0.8, instructions: "Be creative"
    #   end
    def prompt(*messages, **options)
      # Extract message/messages from options and add to messages array
      messages += options.extract!(:message, :messages).values.flatten.compact

      # Extract image and document attachments
      messages += options.extract!(:image, :document).map { |k, v| { k => v } }

      prompt_options.merge!({ messages: }.compact_blank.merge!(options))
    end

    # Merges action-level parameters into embedding context.
    #
    # @param input [String, Array<String>, nil] text to embed
    # @param options [Hash] parameters to merge into embedding context
    # @return [void]
    #
    # @example With direct input
    #   embed "Text to embed", model: "text-embedding-3-large"
    #
    # @example With template
    #   embed locals: { text: "Custom text" }
    def embed(input = nil, **options)
      new_options = { input: }.compact_blank.merge!(options)
      embed_options.merge!(new_options)
    end

    # Executes prompt generation using configured provider and options.
    #
    # Triggered by generate_now or generate_later workflows. Templates are
    # rendered as late as possible to allow local overrides.
    #
    # @return [ActiveAgent::Providers::Response]
    # @raise [RuntimeError] if no prompt provider is configured
    def process_prompt
      fail "Prompt Provider not Configured" unless prompt_provider_klass

      run_callbacks(:generation) do
        run_callbacks(:prompting) do
          parameters = prepare_prompt_parameters

          prompt_provider_klass.new(**parameters).prompt.tap do |response|
            run_input_request_callbacks(response)
          end
        end
      end
    end

    alias_method :process_prompt!, :process_prompt

    # Generates a preview of the prompt without executing generation.
    #
    # Useful for debugging and inspecting the final prompt that would be
    # sent to the provider, including rendered templates and merged parameters.
    #
    # @return [String, Hash] preview format depends on provider implementation
    # @raise [RuntimeError] if no prompt provider is configured
    def preview_prompt
      fail "Prompt Provider not Configured" unless prompt_provider_klass

      parameters = prepare_prompt_parameters

      prompt_provider_klass.new(**parameters).preview
    end

    # Executes embedding generation using configured provider and options.
    #
    # Templates are rendered as late as possible to allow local overrides.
    #
    # @return [ActiveAgent::Providers::Response]
    # @raise [RuntimeError] if no embed provider is configured
    def process_embed
      fail "Embed Provider not Configured" unless embed_provider_klass

      run_callbacks(:generation) do
        run_callbacks(:embedding) do
          parameters = prepare_embed_parameters

          embed_provider_klass.new(**parameters).embed
        end
      end
    end

    # @api private
    def action_methods
      super - ActiveAgent::Base.public_instance_methods(false).map(&:to_s) - [ action_name ]
    end

    private

    # @api private
    def prepare_prompt_parameters
      parameters = prompt_options.deep_dup.except(:locals, :delegations, *PROTECTED_OPTIONS)

      # Render out proc/lamda attributes before rendering templates
      parameters.deep_transform_values! { _1.respond_to?(:call) ? _1.call : _1 }

      # Expose declared sub-agents (agent-as-tool) alongside the action's own tools
      parameters = apply_delegated_tools(parameters, prompt_options)

      # Strip parameters the target model rejects (e.g. temperature/top_p
      # on thinking-first models) before they reach the provider.
      ModelCapabilities.sanitize!(parameters)

      # Apply Callbacks
      #
      # The trace id is written back so it stays stable for the generation and
      # readable from prompt_options — delegated sub-agents inherit it, which
      # is what lets a delegation tree show up as one trace.
      parameters.merge!(
        trace_id: prompt_options[:trace_id] ||= SecureRandom.uuid,
        exception_handler:,
        stream_broadcaster:,
        tools_function:,
        tool_observer:,
        action_name: generation_action_name,
        input_request_resume: @_input_request_resume,
        announce_input_requests: !input_requests_silenced?
      )

      # Apply Templates
      parameters = process_prompt_templates(parameters, prompt_options)

      parameters.compact
    end

    # @api private
    def prepare_embed_parameters
      parameters = embed_options.deep_dup.except(:locals, *PROTECTED_OPTIONS)

      # Render out proc/lamda attributes before rendering templates
      parameters.deep_transform_values! { _1.respond_to?(:call) ? _1.call : _1 }

      # Apply Callbacks
      parameters.merge!(
        trace_id: prompt_options[:trace_id] || SecureRandom.uuid,
        exception_handler:
      ).compact!

      # Fallback to input from template if no input provided, rendered as late as
      # possible to allow local overrides.
      if parameters[:input].blank?
        template_input = embed_view_input(action_name, strict: true, **(embed_options[:locals] || {}))
        parameters[:input] = template_input if template_input.present?
      end

      parameters.compact
    end

    # @api private
    def process_prompt_templates(parameters, prompt_options)
      # Resolve Instructions
      parameters[:instructions] = prompt_view_instructions(parameters[:instructions])

      # Resolve Message Template as fallback
      if (parameters[:messages] || parameters[:input]).blank?
        template_message = prompt_view_message(action_name, strict: parameters[:instructions].blank?, **(prompt_options[:locals] || {}))
        parameters[:messages] = [ template_message ] if template_message.present?
      end

      # Resolve Response Format
      if parameters[:response_format]
        parameters[:response_format] = process_prompt_templates_response_format(parameters[:response_format])
      end

      parameters
    end

    # Accepts a format with string keys too, as one read from JSON or YAML has.
    #
    # @api private
    def process_prompt_templates_response_format(response_format)
      if response_format.is_a?(Symbol) || response_format.is_a?(String)
        response_format = { type: response_format.to_s }
      end
      response_format = response_format.symbolize_keys

      if response_format[:type].to_sym == :json_schema
        response_format = nest_flat_json_schema(response_format)
        response_format[:json_schema] = normalize_json_schema(prompt_view_schema(response_format[:json_schema]))
      end

      response_format
    end

    # Convert Ruby-style schema keywords without changing property names,
    # definition names, references or literal data (default, const, enum,
    # examples). Only schema-valued keywords are traversed. Named maps keep
    # their keys, so required entries and $ref paths still address them.
    #
    # @api private
    def normalize_json_schema(schema)
      return schema.map { |item| normalize_json_schema(item) } if schema.is_a?(Array)
      return schema unless schema.is_a?(Hash)

      schema.to_h do |key, value|
        keyword = key.to_s.camelize(:lower)
        normalized = case keyword
        when "properties", "patternProperties", "$defs", "definitions", "dependentSchemas", "dependencies"
          value.is_a?(Hash) ? value.transform_values { |definition| normalize_json_schema(definition) } : value
        when "schema", "items", "prefixItems", "additionalItems", "contains", "additionalProperties",
             "unevaluatedItems", "unevaluatedProperties", "propertyNames", "contentSchema",
             "allOf", "anyOf", "oneOf", "not", "if", "then", "else"
          normalize_json_schema(value)
        else
          value
        end
        [ keyword, normalized ]
      end
    end

    # Moves a json_schema given flat, with its name, schema and strict flag
    # beside +type+, under +json_schema+, so it is not mistaken for a
    # json_schema that names a view. Without a top-level schema, or with a
    # +json_schema+ already, the format is returned as it came.
    #
    # @api private
    def nest_flat_json_schema(response_format)
      return response_format if response_format.key?(:json_schema) || response_format[:schema].nil?

      flat_keys = %i[name schema strict]
      response_format.except(*flat_keys).merge(json_schema: response_format.slice(*flat_keys))
    end

    # @api private
    def instrument_payload(key)
      {
        agent: agent_name,
        key: key
      }
    end

    # @api private
    def instrument_name
      "active_agent"
    end

    # @api private
    def _protected_ivars
      PROTECTED_IVARS
    end

    ActiveSupport.run_load_hooks(:active_agent, self)
  end
end
