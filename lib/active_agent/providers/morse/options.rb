# frozen_string_literal: true

require_relative "../open_ai/options"

module ActiveAgent
  module Providers
    module Morse
      # Configuration options for the Morse provider.
      #
      # Extends OpenAI::Options, overriding the base URL to point at Morse's
      # OpenAI-compatible inference API and resolving the API key from
      # MORSE_API_KEY. Morse does not use organization or project
      # identifiers.
      #
      # @example Basic configuration
      #   options = Options.new(api_key: ENV["MORSE_API_KEY"])
      #
      # @see https://trymorse.ai/inference/docs
      class Options < ActiveAgent::Providers::OpenAI::Options
        # @!attribute base_url
        #   @return [String] API endpoint (default: "https://inference.trymorse.ai/v1")
        attribute :base_url, :string, as: "https://inference.trymorse.ai/v1"

        private

        def resolve_api_key(kwargs)
          kwargs[:api_key] ||
            kwargs[:access_token] ||
            ENV["MORSE_API_KEY"]
        end

        # Not used as part of Morse
        def resolve_organization_id(kwargs) = nil
        def resolve_project_id(kwargs)      = nil
      end
    end
  end
end
