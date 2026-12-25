# frozen_string_literal: true

require_relative "_base_provider"

require_gem!(:openai, __FILE__)

require_relative "open_ai_provider"
require_relative "sidehop/options"

module ActiveAgent
  module Providers
    # Provides access to Sidehop's OpenAI-compatible Chat Completions API.
    #
    # Sidehop uses plain model identifiers such as +glm-5.3+.
    # Request and response handling is shared with the OpenAI Chat provider;
    # only the endpoint and API-key resolution are provider-specific.
    class SidehopProvider < OpenAI::ChatProvider
      # @return [String]
      def self.service_name
        "Sidehop"
      end

      # @return [Class]
      def self.options_klass
        Sidehop::Options
      end

      # @return [ActiveModel::Type::Value]
      def self.prompt_request_type
        OpenAI::Chat::RequestType.new
      end

      protected

      # @see BaseProvider#api_response_normalize
      # @param api_response [OpenAI::Models::ChatCompletion]
      # @return [Hash]
      def api_response_normalize(api_response)
        return api_response unless api_response

        OpenAI::Chat::Transforms.gem_to_hash(api_response)
      end
    end
  end
end
