require_relative "_base_provider"

require_gem!(:openai, __FILE__)

require_relative "open_ai_provider"
require_relative "lite_llm/_types"

module ActiveAgent
  module Providers
    # Connects to a LiteLLM proxy, one OpenAI-compatible endpoint in front of
    # the providers its operator configured. Provides chat completion and
    # embeddings, and lists the aliases the proxy serves ({#models},
    # {#model_info}), which no registry knows.
    #
    # @example config/active_agent.yml
    #   litellm:
    #     service: "LiteLLM"
    #     base_url: "http://localhost:4000/v1"
    #     api_key: <%= ENV["LITELLM_API_KEY"] %>   # only when the proxy has a master key
    #     model: "gpt-4.1-mini"
    #
    # @see OpenAI::ChatProvider
    class LiteLLMProvider < OpenAI::ChatProvider
      # @return [String]
      def self.service_name
        "LiteLLM"
      end

      # @return [Class]
      def self.options_klass
        namespace::Options
      end

      # @return [ActiveModel::Type::Value]
      def self.prompt_request_type
        OpenAI::Chat::RequestType.new
      end

      # @return [ActiveModel::Type::Value]
      def self.embed_request_type
        OpenAI::Embedding::RequestType.new
      end

      # The aliases the configured proxy serves, from the proxy's own API.
      #
      # @return [LiteLLM::Catalog]
      def catalog
        namespace::Catalog.new(base_url: options.base_url, api_key: options.proxy_api_key)
      end

      # The chat and embedding aliases the configured proxy serves.
      #
      # @return [Array<LiteLLM::Catalog::Model>]
      # @raise [LiteLLM::Catalog::Error] when the proxy cannot be read
      def models
        catalog.models
      end

      # Describes one alias: its mode, context window and tool support.
      #
      # @param name [String]
      # @return [LiteLLM::Catalog::Model]
      # @raise [LiteLLM::Catalog::NotFoundError] when the proxy does not serve it
      def model_info(name)
        catalog.model_info(name)
      end

      protected

      # Executes an embedding request via the proxy's OpenAI-compatible API.
      #
      # @param parameters [Hash]
      # @return [Hash] symbolized API response
      def api_embed_execute(parameters)
        client.embeddings.create(**parameters).as_json.deep_symbolize_keys
      end

      # @see BaseProvider#api_response_normalize
      # @param api_response [OpenAI::Models::ChatCompletion]
      # @return [Hash] normalized response hash
      def api_response_normalize(api_response)
        return api_response unless api_response

        OpenAI::Chat::Transforms.gem_to_hash(api_response)
      end
    end
  end
end
