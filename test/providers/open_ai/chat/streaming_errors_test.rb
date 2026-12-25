# frozen_string_literal: true

require "test_helper"
require_relative "../../../../lib/active_agent/providers/open_ai/chat_provider"

module Providers
  module OpenAI
    module Chat
      class StreamingErrorsTest < ActiveSupport::TestCase
        include WebMock::API

        test "an error chunk raises a provider error" do
          body = "data: #{{ error: { type: "server_error", message: "Try later" } }.to_json}\n\n"
          stub_request(:post, "https://api.openai.com/v1/chat/completions").to_return(
            status: 200, headers: { "Content-Type" => "text/event-stream" }, body:
          )
          provider = ActiveAgent::Providers::OpenAI::ChatProvider.new(
            service: "OpenAI", api_key: "test-key", model: "gpt-5", stream: true,
            messages: [ { role: "user", content: "Hello" } ],
            stream_broadcaster: ->(_message, _delta, _event_type) { }
          )

          error = assert_raises(ActiveAgent::Providers::Errors::ProviderError) { provider.prompt }
          assert_instance_of ::OpenAI::Errors::APIStatusError, error.cause
        end
      end
    end
  end
end
