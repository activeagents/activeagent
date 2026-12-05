# frozen_string_literal: true

require_relative "anthropic_provider"
require_relative "bedrock/_types"

module ActiveAgent
  module Providers
    # Provider for Anthropic models hosted on AWS Bedrock.
    #
    # Inherits all functionality from AnthropicProvider (streaming, tool use,
    # multimodal, JSON format emulation) and overrides only the client
    # construction to use Anthropic::BedrockClient for AWS authentication.
    #
    # @example Configuration in active_agent.yml
    #   bedrock:
    #     service: "Bedrock"
    #     aws_region: "eu-west-2"
    #     model: "eu.anthropic.claude-sonnet-5-v1:0"
    #
    # @example Agent usage
    #   class SummaryAgent < ApplicationAgent
    #     generate_with :bedrock, model: "eu.anthropic.claude-sonnet-5-v1:0"
    #
    #     def summarize
    #       prompt(message: params[:message])
    #     end
    #   end
    #
    # @see AnthropicProvider
    class BedrockProvider < AnthropicProvider
      # @return [String]
      def self.service_name
        "Bedrock"
      end

      # @return [Class]
      def self.options_klass
        Bedrock::Options
      end

      # @return [ActiveModel::Type::Value]
      def self.prompt_request_type
        Anthropic::RequestType.new
      end

      # Returns a configured Bedrock client.
      #
      # When a bearer token is available (via +aws_bearer_token+ option or
      # +AWS_BEARER_TOKEN_BEDROCK+ env var), uses {Bedrock::BearerClient}
      # which sends an +Authorization: Bearer+ header.
      #
      # Otherwise, falls back to {Anthropic::BedrockClient} which handles
      # SigV4 signing, credential resolution, and Bedrock URL path rewriting.
      #
      # @return [Bedrock::BearerClient, Anthropic::Helpers::Bedrock::Client]
      def client
        @client ||= if options.aws_bearer_token.present?
          Bedrock::BearerClient.new(
            aws_region:          options.aws_region,
            bearer_token:        options.aws_bearer_token,
            base_url:            options.base_url.presence,
            max_retries:         options.max_retries,
            timeout:             options.timeout,
            initial_retry_delay: options.initial_retry_delay,
            max_retry_delay:     options.max_retry_delay
          )
        else
          ::Anthropic::BedrockClient.new(
            aws_region:          options.aws_region,
            aws_access_key:      options.aws_access_key,
            aws_secret_key:      options.aws_secret_key,
            aws_session_token:   options.aws_session_token,
            aws_profile:         options.aws_profile,
            base_url:            options.base_url.presence,
            max_retries:         options.max_retries,
            timeout:             options.timeout,
            initial_retry_delay: options.initial_retry_delay,
            max_retry_delay:     options.max_retry_delay
          )
        end
      end

      protected

      # InvokeModel expects beta flags in the body. The Anthropic Messages
      # resource normally sends its betas parameter as an HTTP header.
      def api_prompt_execute(parameters)
        if (betas = parameters.delete(:betas))
          parameters.deep_merge!(request_options: { extra_body: { anthropic_beta: betas } })
        end

        super
      end
    end
  end
end
