# frozen_string_literal: true

require_relative "../open_ai/options"

module ActiveAgent
  module Providers
    module LiteLLM
      # Configuration options for the LiteLLM provider.
      #
      # A LiteLLM proxy is self-hosted, so the base URL defaults to the local
      # proxy `litellm --config` starts. The key is the proxy's master or
      # virtual key from LITELLM_API_KEY, never an upstream provider's key.
      # A proxy without a master key takes requests without one, so a
      # placeholder satisfies the OpenAI client and OPENAI_API_KEY is never
      # borrowed.
      #
      # @example A shared proxy
      #   options = Options.new(base_url: "https://litellm.example.com/v1", api_key: ENV["LITELLM_API_KEY"])
      class Options < ActiveAgent::Providers::OpenAI::Options
        PLACEHOLDER_API_KEY = "litellm"

        attribute :base_url, :string, fallback: "http://localhost:4000/v1"
        attribute :api_key,  :string, fallback: PLACEHOLDER_API_KEY

        # @return [String, nil] the proxy key, or nil when none is configured
        def proxy_api_key
          api_key unless api_key == PLACEHOLDER_API_KEY
        end

        private

        def resolve_api_key(kwargs)
          kwargs[:api_key] ||
            kwargs[:access_token] ||
            ENV["LITELLM_API_KEY"]
        end

        # Not used as part of LiteLLM
        def resolve_organization_id(kwargs) = nil
        def resolve_project_id(kwargs)      = nil
      end
    end
  end
end
