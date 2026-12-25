# frozen_string_literal: true

module ActiveAgent
  module Providers
    module RubyLLM
      # Bridges ActiveAgent tool definitions to RubyLLM's expected tool interface.
      # RubyLLM expects tools as { "name" => tool } where each tool responds to
      # #name, #description, #parameters, #params_schema, and #provider_params.
      class ToolProxy
        attr_reader :name, :description, :parameters

        def initialize(name:, description:, parameters:)
          @name = name
          @description = description
          @parameters = parameters
        end

        # RubyLLM checks this first; returns the JSON Schema directly so
        # RubyLLM doesn't try to interpret our parameters as Parameter objects.
        # Deep-stringifies keys to match RubyLLM's internal schema format.
        def params_schema
          deep_stringify(@parameters) if @parameters.is_a?(Hash) && @parameters.any?
        end

        # RubyLLM merges this into the tool definition
        def provider_params
          {}
        end

        # RubyLLM 2 names for the same tool interface.
        alias_method :parameters_schema, :params_schema
        alias_method :declared_parameters, :parameters
        alias_method :provider_options, :provider_params

        # RubyLLM 2.2 registers a tool under its qualified name (namespace
        # plus name) and asks each tool whether it defers. ActiveAgent's
        # tools have no namespace and run when called.
        def namespace
          nil
        end

        def qualified_name
          name
        end

        def deferred?
          false
        end

        # RubyLLM 2.3 asks each tool whether the model keeps working while a
        # call to it runs (RubyLLM::Tool.background). That is RubyLLM::Chat's
        # machinery: it holds the call as a Task and resumes it on a later
        # round. ActiveAgent runs its own tool loop and hands the model each
        # result before the next request, so none of its tools is one.
        def background?
          false
        end

        # Whether a call to the tool runs by itself in a round RubyLLM::Chat
        # runs concurrently. The same holds: ActiveAgent runs the calls.
        def exclusive?
          false
        end

        private

        def deep_stringify(obj)
          case obj
          when Hash
            obj.each_with_object({}) { |(k, v), h| h[k.to_s] = deep_stringify(v) }
          when Array
            obj.map { |v| deep_stringify(v) }
          else
            obj
          end
        end
      end
    end
  end
end
