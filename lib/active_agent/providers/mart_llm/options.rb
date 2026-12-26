# frozen_string_literal: true

require_relative "../open_ai/options"

module ActiveAgent
  module Providers
    module MartLLM
      # Configuration options for the MartLLM provider.
      #
      # Extends OpenAI::Options, overriding the base URL to point at
      # MartLLM's OpenAI-compatible inference API and resolving the API key
      # from MARTLLM_API_KEY. MartLLM does not use organization or project
      # identifiers.
      #
      # @example Basic configuration
      #   options = Options.new(api_key: ENV["MARTLLM_API_KEY"])
      #
      # @see https://martllm.com/docs
      # @see https://martllm.com/dashboard/keys MartLLM API Keys
      class Options < ActiveAgent::Providers::OpenAI::Options
        # @!attribute base_url
        #   @return [String] API endpoint (default: "https://api.martllm.com/v1")
        attribute :base_url, :string, as: "https://api.martllm.com/v1"

        private

        def resolve_api_key(kwargs)
          kwargs[:api_key] ||
            kwargs[:access_token] ||
            ENV["MARTLLM_API_KEY"]
        end

        # Not used as part of MartLLM
        def resolve_organization_id(kwargs) = nil
        def resolve_project_id(kwargs)      = nil
      end
    end
  end
end
