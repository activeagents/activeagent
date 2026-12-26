require_relative "_base_provider"

require_gem!(:openai, __FILE__)

require_relative "open_ai_provider"
require_relative "mart_llm/_types"

module ActiveAgent
  module Providers
    # Provides access to MartLLM's OpenAI-compatible inference API for
    # open-weight models.
    #
    # Extends the OpenAI provider to work with MartLLM's OpenAI-compatible
    # API. Model ids are the vendor-prefixed names MartLLM lists at
    # +/v1/models+ (e.g. +deepseek/deepseek-v4.1-flash+).
    #
    # MartLLM is a plain OpenAI-compatible API: requests, responses and
    # transforms are identical to the OpenAI Chat API, so this provider
    # reuses OpenAI::Chat::RequestType and OpenAI::Chat::Transforms directly.
    # The only MartLLM-specific configuration is the base URL and API key,
    # which live in MartLLM::Options.
    #
    # @example Configuration in active_agent.yml
    #   mart_llm:
    #     service: "MartLLM"
    #     api_key: <%= ENV["MARTLLM_API_KEY"] %>
    #     model: "deepseek/deepseek-v4.1-flash"
    #
    # @see OpenAI::ChatProvider
    # @see https://martllm.com/docs
    class MartLLMProvider < OpenAI::ChatProvider
      # @return [String]
      def self.service_name
        "MartLLM"
      end

      # @return [Class]
      def self.options_klass
        MartLLM::Options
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

      # Executes an embedding request via MartLLM's OpenAI-compatible API.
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
