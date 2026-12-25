# frozen_string_literal: true

require "test_helper"

begin
  require "openai"
rescue LoadError
  puts "OpenAI gem not available, skipping LiteLLM request tests"
  return
end

require_relative "../../../lib/active_agent/providers/litellm_provider"

module Providers
  module LiteLLM
    class RequestTest < ActiveSupport::TestCase
      include WebMock::API

      CHAT_ENDPOINT = "http://localhost:4000/v1/chat/completions"
      EMBEDDINGS_ENDPOINT = "http://localhost:4000/v1/embeddings"

      # Cleared around every test so a key in the developer's or the CI
      # environment cannot decide the outcome.
      KEY_ENV = %w[
        LITELLM_API_KEY
        OPENAI_API_KEY
        OPEN_AI_API_KEY
      ].freeze

      Options = ActiveAgent::Providers::LiteLLM::Options

      # =====================================================================
      # Options
      # =====================================================================

      test "defaults to the local proxy with a placeholder key, never OPENAI_API_KEY" do
        with_key_env("OPENAI_API_KEY" => "sk-openai-env") do
          options = Options.new

          assert_equal "http://localhost:4000/v1", options.base_url
          assert_equal "litellm", options.api_key
          assert_nil options.proxy_api_key
        end
      end

      test "takes the key from LITELLM_API_KEY, an explicit key first" do
        with_key_env("LITELLM_API_KEY" => "sk-litellm-env") do
          assert_equal "sk-litellm-env", Options.new.proxy_api_key
          assert_equal "sk-explicit", Options.new(api_key: "sk-explicit").proxy_api_key
          assert_equal "sk-token", Options.new(access_token: "sk-token").api_key
        end
      end

      # =====================================================================
      # Prompt
      # =====================================================================

      test "sends a prompt to the local proxy" do
        stub_chat_completion

        with_key_env do
          prompt_provider.prompt
        end

        assert_requested(:post, CHAT_ENDPOINT) { |request| JSON.parse(request.body)["model"] == "gpt-4.1-mini" }
      end

      test "signs a prompt with the proxy key, not an upstream provider's" do
        stub_chat_completion

        with_key_env("LITELLM_API_KEY" => "sk-litellm-env", "OPENAI_API_KEY" => "sk-openai-env") do
          prompt_provider.prompt
        end

        assert_requested(:post, CHAT_ENDPOINT, headers: { "Authorization" => "Bearer sk-litellm-env" })
      end

      test "sends a prompt to a proxy at another address" do
        endpoint = "https://litellm.internal.example.com/v1/chat/completions"
        stub_request(:post, endpoint).to_return(
          status: 200, headers: { "Content-Type" => "application/json" }, body: chat_completion.to_json
        )

        with_key_env do
          prompt_provider(base_url: "https://litellm.internal.example.com/v1", api_key: "sk-virtual").prompt
        end

        assert_requested(:post, endpoint, headers: { "Authorization" => "Bearer sk-virtual" })
      end

      # =====================================================================
      # Embeddings
      # =====================================================================

      test "sends an embedding request to the proxy's embeddings endpoint" do
        stub_request(:post, EMBEDDINGS_ENDPOINT).to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: embedding_response.to_json
        )

        response = with_key_env("LITELLM_API_KEY" => "sk-litellm-env") do
          ActiveAgent::Providers::LiteLLMProvider.new(service: "LiteLLM", model: "emb-small", input: "hello").embed
        end

        assert_equal [ 0.1, 0.2 ], response.data.first[:embedding]
        assert_requested(:post, EMBEDDINGS_ENDPOINT, headers: { "Authorization" => "Bearer sk-litellm-env" }) do |request|
          JSON.parse(request.body)["model"] == "emb-small"
        end
      end

      # =====================================================================
      # Catalog
      # =====================================================================

      test "lists and describes the configured proxy's aliases" do
        stub_request(:get, "http://localhost:4000/model/info")
          .with(headers: { "Authorization" => "Bearer sk-litellm-env" })
          .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: {
            data: [ { model_name: "claude", model_info: { mode: "chat", max_input_tokens: 1_000_000 } } ]
          }.to_json)

        provider = with_key_env("LITELLM_API_KEY" => "sk-litellm-env") { prompt_provider }

        assert_equal %w[claude], provider.models.map(&:name)
        assert_equal 1_000_000, provider.model_info("claude").max_input_tokens
      end

      private

      def prompt_provider(model: "gpt-4.1-mini", **options)
        ActiveAgent::Providers::LiteLLMProvider.new(
          service: "LiteLLM",
          model: model,
          messages: [ { role: "user", content: "hi" } ],
          **options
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
          id: "chatcmpl-litellm-request",
          object: "chat.completion",
          created: 1_700_000_000,
          model: "gpt-4.1-mini",
          choices: [ { index: 0, message: { role: "assistant", content: "Hello." }, finish_reason: "stop" } ],
          usage: { prompt_tokens: 3, completion_tokens: 2, total_tokens: 5 }
        }
      end

      def embedding_response
        {
          object: "list",
          model: "emb-small",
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
