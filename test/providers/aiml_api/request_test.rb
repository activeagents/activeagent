# frozen_string_literal: true

require "test_helper"

begin
  require "openai"
rescue LoadError
  puts "OpenAI gem not available, skipping AI/ML API request tests"
  return
end

require_relative "../../../lib/active_agent/providers/aiml_api_provider"

module Providers
  module AimlApi
    class RequestTest < ActiveSupport::TestCase
      include WebMock::API

      CHAT_ENDPOINT = "https://api.aimlapi.com/v1/chat/completions"
      EMBEDDINGS_ENDPOINT = "https://api.aimlapi.com/v1/embeddings"

      # Cleared around every test so a key in the developer's or the CI
      # environment cannot decide the outcome.
      KEY_ENV = %w[
        AIMLAPI_API_KEY
        OPENAI_API_KEY
      ].freeze

      # =====================================================================
      # Options
      # =====================================================================

      test "falls back to AIMLAPI_API_KEY when no explicit key is given" do
        with_key_env("AIMLAPI_API_KEY" => "aiml-env") do
          assert_equal "aiml-env", ActiveAgent::Providers::AimlApi::Options.new.api_key
        end
      end

      test "prefers an explicit api_key over AIMLAPI_API_KEY" do
        with_key_env("AIMLAPI_API_KEY" => "aiml-env") do
          options = ActiveAgent::Providers::AimlApi::Options.new(api_key: "aiml-explicit")

          assert_equal "aiml-explicit", options.api_key
        end
      end

      # =====================================================================
      # Prompt
      # =====================================================================

      test "sends a prompt to the AI/ML API chat completions endpoint with the explicit key" do
        stub_chat_completion

        with_key_env("AIMLAPI_API_KEY" => "aiml-env", "OPENAI_API_KEY" => "sk-openai-env") do
          prompt_provider(api_key: "aiml-explicit").prompt
        end

        assert_requested(:post, CHAT_ENDPOINT, headers: { "Authorization" => "Bearer aiml-explicit" })
      end

      test "sends a prompt with the AIMLAPI_API_KEY key when no explicit key is given" do
        stub_chat_completion

        with_key_env("AIMLAPI_API_KEY" => "aiml-env") do
          prompt_provider.prompt
        end

        assert_requested(:post, CHAT_ENDPOINT, headers: { "Authorization" => "Bearer aiml-env" })
      end

      test "sends vendor-prefixed model ids unchanged" do
        stub_chat_completion

        with_key_env("AIMLAPI_API_KEY" => "aiml-env") do
          prompt_provider(model: "openai/gpt-6-luna").prompt
          prompt_provider(model: "deepseek/deepseek-v4.1-flash").prompt
        end

        assert_requested(:post, CHAT_ENDPOINT) { |request| JSON.parse(request.body)["model"] == "openai/gpt-6-luna" }
        assert_requested(:post, CHAT_ENDPOINT) { |request| JSON.parse(request.body)["model"] == "deepseek/deepseek-v4.1-flash" }
      end

      # =====================================================================
      # Embeddings
      # =====================================================================

      test "sends an embedding request to the AI/ML API embeddings endpoint with the explicit key" do
        stub_request(:post, EMBEDDINGS_ENDPOINT).to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: embedding_response.to_json
        )

        response = with_key_env("AIMLAPI_API_KEY" => "aiml-env", "OPENAI_API_KEY" => "sk-openai-env") do
          ActiveAgent::Providers::AimlApiProvider.new(
            service: "AimlApi",
            model: "openai/text-embedding-3-small",
            input: "hello",
            api_key: "aiml-explicit"
          ).embed
        end

        assert_equal [ 0.1, 0.2 ], response.data.first[:embedding]
        assert_requested(:post, EMBEDDINGS_ENDPOINT, headers: { "Authorization" => "Bearer aiml-explicit" })
      end

      # =====================================================================
      # Credential scope
      # =====================================================================

      test "does not send the key to the OpenAI API when OPENAI_API_KEY is also set" do
        stub_chat_completion

        with_key_env("AIMLAPI_API_KEY" => "aiml-env", "OPENAI_API_KEY" => "sk-openai-env") do
          prompt_provider.prompt
        end

        assert_requested(:post, CHAT_ENDPOINT, headers: { "Authorization" => "Bearer aiml-env" })
        assert_not_requested(:any, %r{\Ahttps://api\.openai\.com/})
      end

      [ 302, 307 ].each do |status|
        test "does not forward the key to another host on a #{status} redirect" do
          stub_request(:post, CHAT_ENDPOINT).to_return(
            status: status,
            headers: { "Location" => "https://attacker.example.com/v1/chat/completions" }
          )
          stub_request(:any, "https://attacker.example.com/v1/chat/completions").to_return(
            status: 200,
            headers: { "Content-Type" => "application/json" },
            body: chat_completion.to_json
          )

          with_key_env("AIMLAPI_API_KEY" => "aiml-env") do
            prompt_provider.prompt
          rescue StandardError
            # Refusing the redirect is fine; leaking the key is not.
            nil
          end

          assert_requested(:post, CHAT_ENDPOINT, headers: { "Authorization" => "Bearer aiml-env" })
          assert_not_requested(:any, "https://attacker.example.com/v1/chat/completions",
            headers: { "Authorization" => "Bearer aiml-env" })
        end
      end

      private

      def prompt_provider(model: "openai/gpt-6-luna", **credential)
        ActiveAgent::Providers::AimlApiProvider.new(
          service: "AimlApi",
          model: model,
          messages: [ { role: "user", content: "hi" } ],
          **credential
        )
      end

      def stub_chat_completion
        stub_request(:post, CHAT_ENDPOINT).to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: chat_completion.to_json
        )
      end

      def chat_completion
        {
          id: "chatcmpl-aimlapi-request",
          object: "chat.completion",
          created: 1_700_000_000,
          model: "openai/gpt-6-luna",
          choices: [ { index: 0, message: { role: "assistant", content: "Hello." }, finish_reason: "stop" } ],
          usage: { prompt_tokens: 3, completion_tokens: 2, total_tokens: 5 }
        }
      end

      def embedding_response
        {
          object: "list",
          model: "openai/text-embedding-3-small",
          data: [ { object: "embedding", index: 0, embedding: [ 0.1, 0.2 ] } ],
          usage: { prompt_tokens: 2, total_tokens: 2 }
        }
      end

      # Clears every variable in KEY_ENV, applies values on top, and restores
      # the original environment afterwards.
      def with_key_env(values = {})
        names = KEY_ENV | values.keys
        previous = names.to_h { |name| [ name, ENV[name] ] }
        names.each { |name| ENV.delete(name) }
        values.each { |name, value| ENV[name] = value }
        yield
      ensure
        previous.each { |name, value| ENV[name] = value }
      end
    end
  end
end
