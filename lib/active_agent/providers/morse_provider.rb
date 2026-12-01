require_relative "_base_provider"

require_gem!(:openai, __FILE__)

require_relative "open_ai_provider"
require_relative "morse/_types"

module ActiveAgent
  module Providers
    # Provides access to Morse's private, OpenAI-compatible inference API,
    # whose catalog includes uncensored open-weight models alongside
    # standard ones.
    #
    # Extends the OpenAI provider to work with Morse's OpenAI-compatible
    # API. Model ids are the vendor-prefixed names Morse lists at
    # +/v1/models+ (e.g. +z-ai/glm-5.3-flash-uncensored+).
    #
    # Morse is a plain OpenAI-compatible API: requests, responses and
    # transforms are identical to the OpenAI Chat API, so this provider
    # reuses OpenAI::Chat::RequestType and OpenAI::Chat::Transforms directly.
    # The only Morse-specific configuration is the base URL and API key,
    # which live in Morse::Options.
    #
    # @example Configuration in active_agent.yml
    #   morse:
    #     service: "Morse"
    #     api_key: <%= ENV["MORSE_API_KEY"] %>
    #     model: "z-ai/glm-5.3-flash-uncensored"
    #
    # @see OpenAI::ChatProvider
    # @see https://trymorse.ai/inference/docs
    class MorseProvider < OpenAI::ChatProvider
      # @return [String]
      def self.service_name
        "Morse"
      end

      # @return [Class]
      def self.options_klass
        Morse::Options
      end

      # @return [ActiveModel::Type::Value]
      def self.prompt_request_type
        OpenAI::Chat::RequestType.new
      end

      protected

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
