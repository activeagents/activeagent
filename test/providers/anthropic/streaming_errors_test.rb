# frozen_string_literal: true

require "test_helper"
require_relative "../../../lib/active_agent/providers/anthropic_provider"

module Providers
  module Anthropic
    class StreamingErrorsTest < ActiveSupport::TestCase
      include WebMock::API

      Errors = ActiveAgent::Providers::Errors

      test "an overloaded error event raises ServiceUnavailable" do
        assert_stream_error("overloaded_error", Errors::ServiceUnavailable)
      end

      test "a rate limit error event raises RateLimited" do
        assert_stream_error("rate_limit_error", Errors::RateLimited)
      end

      test "an unknown error event raises ProviderError" do
        assert_stream_error("some_new_error", Errors::ProviderError)
      end

      private

      def assert_stream_error(type, klass)
        body = "event: error\ndata: #{{ type: "error", error: { type: type, message: "Try later" } }.to_json}\n\n"
        stub_request(:post, "https://api.anthropic.com/v1/messages").to_return(
          status: 200, headers: { "Content-Type" => "text/event-stream" }, body:
        )
        provider = ActiveAgent::Providers::AnthropicProvider.new(
          service: "Anthropic", api_key: "test-key", model: "claude-sonnet-4-5", stream: true,
          messages: [ { role: "user", content: "Hello" } ],
          stream_broadcaster: ->(_message, _delta, _event_type) { }
        )

        error = assert_raises(Errors::ProviderError) { provider.prompt }
        assert_instance_of klass, error
        assert_instance_of ::Anthropic::Errors::APIStatusError, error.cause
      end
    end
  end
end
