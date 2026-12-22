# frozen_string_literal: true

require_relative "../open_ai/options"

module ActiveAgent
  module Providers
    module AimlApi
      # Configuration options for the AI/ML API provider.
      #
      # Extends OpenAI::Options, overriding the base URL to point at
      # AI/ML API's OpenAI-compatible API and resolving the API key from
      # AIMLAPI_API_KEY. AI/ML API does not use organization or project
      # identifiers.
      #
      # @example Basic configuration
      #   options = Options.new(api_key: ENV["AIMLAPI_API_KEY"])
      #
      # @see https://docs.aimlapi.com/
      # @see https://aimlapi.com/app/keys AI/ML API Keys
      class Options < ActiveAgent::Providers::OpenAI::Options
        # @!attribute base_url
        #   @return [String] API endpoint (default: "https://api.aimlapi.com/v1")
        attribute :base_url, :string, as: "https://api.aimlapi.com/v1"

        private

        def resolve_api_key(kwargs)
          kwargs[:api_key] ||
            kwargs[:access_token] ||
            ENV["AIMLAPI_API_KEY"]
        end

        # Not used as part of AI/ML API
        def resolve_organization_id(kwargs) = nil
        def resolve_project_id(kwargs)      = nil
      end
    end
  end
end
