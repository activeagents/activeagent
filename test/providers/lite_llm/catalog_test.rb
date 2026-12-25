# frozen_string_literal: true

require "test_helper"

begin
  require "openai"
rescue LoadError
  puts "OpenAI gem not available, skipping LiteLLM catalog tests"
  return
end

require_relative "../../../lib/active_agent/providers/litellm_provider"

module Providers
  module LiteLLM
    class CatalogTest < ActiveSupport::TestCase
      include WebMock::API

      Catalog = ActiveAgent::Providers::LiteLLM::Catalog

      test "lists chat and embedding aliases once each from /model/info" do
        stub_request(:get, "http://localhost:4000/model/info").to_return(json(data: [
          { model_name: "gpt-4.1-mini", model_info: { mode: "chat", max_input_tokens: 1_047_576, supports_function_calling: true } },
          { model_name: "gpt-4.1-mini", model_info: { mode: "chat" } },
          { model_name: "emb-small", model_info: { mode: "embedding" } },
          { model_name: "dall-e", model_info: { mode: "image_generation" } },
          { model_name: "local-llama" }
        ]))

        catalog = Catalog.new(base_url: "http://localhost:4000/v1")
        models = catalog.models

        assert_equal %w[emb-small gpt-4.1-mini local-llama], models.map(&:name)
        assert_equal %w[gpt-4.1-mini local-llama], models.select(&:chat?).map(&:name)
        assert_equal %w[emb-small], models.select(&:embedding?).map(&:name)
        assert_equal [ 1_047_576, true ], models[1].to_h.values_at(:max_input_tokens, :supports_function_calling)
        assert_requested(:get, "http://localhost:4000/model/info") { |request| !request.headers.key?("Authorization") }
      end

      test "falls back to /v1/models for a key that may not read model info" do
        stub_request(:get, "https://litellm.example.com/model/info").to_return(status: 403, body: "{}")
        stub_request(:get, "https://litellm.example.com/v1/models")
          .with(headers: { "Authorization" => "Bearer sk-virtual" })
          .to_return(json(data: [ { id: "gpt-4.1-mini" }, { id: "claude" } ]))

        models = Catalog.new(base_url: "https://litellm.example.com/v1", api_key: "sk-virtual").models

        assert_equal %w[claude gpt-4.1-mini], models.map(&:name)
        assert models.all?(&:chat?)
      end

      test "names an alias the proxy does not serve, a failing proxy and an unreachable one" do
        stub_request(:get, "http://localhost:4000/model/info").to_return(json(data: [ { model_name: "gpt-4.1-mini" } ]))
        error = assert_raises(Catalog::NotFoundError) { Catalog.new(base_url: "http://localhost:4000/v1").model_info("gpt-9") }
        assert_includes error.message, "does not serve gpt-9"

        stub_request(:get, "http://broken.local:4000/model/info").to_return(status: 500, body: "{}")
        error = assert_raises(Catalog::Error) { Catalog.new(base_url: "http://broken.local:4000/v1").models }
        assert_includes error.message, "responded 500"

        stub_request(:get, "http://down.local:4000/model/info").to_raise(Errno::ECONNREFUSED)
        error = assert_raises(Catalog::Error) { Catalog.new(base_url: "http://down.local:4000/v1").models }
        assert_includes error.message, "Could not reach the LiteLLM proxy at http://down.local:4000"
      end

      private

      def json(body)
        { status: 200, headers: { "Content-Type" => "application/json" }, body: body.to_json }
      end
    end
  end
end
