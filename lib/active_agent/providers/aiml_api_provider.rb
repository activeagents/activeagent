require_relative "_base_provider"

require_gem!(:openai, __FILE__)

require_relative "open_ai_provider"
require_relative "aiml_api/_types"

module ActiveAgent
  module Providers
    # Provides access to AI/ML API's OpenAI-compatible API.
    #
    # Extends the OpenAI provider to work with AI/ML API's OpenAI-compatible
    # API. Model ids are the vendor-prefixed names AI/ML API lists at
    # +/v1/models+ (e.g. +openai/gpt-6-luna+, +deepseek/deepseek-v4.1-flash+);
    # models served through the Chat Completions API are the ones with
    # +type: "openai/chat-completions"+.
    #
    # AI/ML API is a plain OpenAI-compatible API: requests, responses and
    # transforms are identical to the OpenAI Chat API, so this provider
    # reuses OpenAI::Chat::RequestType and OpenAI::Chat::Transforms directly.
    # The only AI/ML API-specific configuration is the base URL and API key,
    # which live in AimlApi::Options.
    #
    # @example Configuration in active_agent.yml
    #   aiml_api:
    #     service: "AimlApi"
    #     api_key: <%= ENV["AIMLAPI_API_KEY"] %>
    #     model: "openai/gpt-6-luna"
    #
    # @see OpenAI::ChatProvider
    # @see https://docs.aimlapi.com/
    class AimlApiProvider < OpenAI::ChatProvider
      # @return [String]
      def self.service_name
        "AimlApi"
      end

      # @return [Class]
      def self.options_klass
        AimlApi::Options
      end

      # @return [ActiveModel::Type::Value]
      def self.prompt_request_type
        OpenAI::Chat::RequestType.new
      end

      # @return [ActiveModel::Type::Value]
      def self.embed_request_type
        OpenAI::Embedding::RequestType.new
      end

      protected

      # Executes an embedding request via AI/ML API's OpenAI-compatible API.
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
