# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"
require "base64"
require "aws-eventstream"
require_relative "../../../lib/active_agent/providers/bedrock_provider"

# Bedrock streams binary AWS event-stream frames, each wrapping one Anthropic
# event, rather than the server-sent events Anthropic's own API streams.
class BedrockStreamingTest < ActiveSupport::TestCase
  MODEL = "eu.anthropic.claude-sonnet-5-v1:0"
  MODEL_URL = "https://bedrock-runtime.eu-west-2.amazonaws.com/model/#{URI.encode_www_form_component(MODEL)}"

  BEARER_TOKEN    = { aws_bearer_token: "test-bearer-token" }.freeze
  AWS_CREDENTIALS = { aws_access_key: "test-access-key", aws_secret_key: "test-secret-key" }.freeze

  { "a bearer token" => BEARER_TOKEN, "AWS credentials" => AWS_CREDENTIALS }.each do |label, credentials|
    test "streams a reply with #{label}" do
      skip_unless_sdk_streams_bedrock
      stub_stream(*text_events("Hello", " from Bedrock").map { |event| event_frame(event) })

      response, updates = stream_with(credentials)

      assert_equal "Hello from Bedrock", response.message.content
      assert_equal [ "Hello", " from Bedrock" ], updates
      assert_equal 14, response.usage.total_tokens
    end

    test "raises an error Bedrock sends inside the stream with #{label}" do
      skip_unless_sdk_streams_bedrock
      stub_stream(
        event_frame(text_events("Hel").first),
        frame({ message: "Too many requests" }.to_json, ":message-type" => "exception", ":exception-type" => "throttlingException")
      )

      assert_raises(ActiveAgent::Providers::Errors::ProviderError) { stream_with(credentials) }
    end
  end

  test "reads a reply that is not streamed with a bearer token" do
    stub_request(:post, "#{MODEL_URL}/invoke").to_return(
      headers: { "Content-Type" => "application/json" },
      body: { id: "msg_1", type: "message", role: "assistant", model: MODEL, content: [ { type: "text", text: "Hello" } ],
              stop_reason: "end_turn", stop_sequence: nil, usage: { input_tokens: 10, output_tokens: 4 } }.to_json
    )

    assert_equal "Hello", provider(BEARER_TOKEN).prompt.message.content
  end

  private

  def skip_unless_sdk_streams_bedrock
    skip "this anthropic gem cannot decode Bedrock's streams" unless defined?(::Anthropic::Helpers::Bedrock::EventStream)
  end

  def provider(credentials, **options)
    ActiveAgent::Providers::BedrockProvider.new(
      service: "Bedrock", aws_region: "eu-west-2", model: MODEL, max_retries: 0,
      messages: [ { role: "user", content: "Say hello" } ], **credentials, **options
    )
  end

  # @return [Array(ActiveAgent::Providers::Common::PromptResponse, Array<String>)]
  #   the response and the text deltas broadcast
  def stream_with(credentials)
    updates     = []
    broadcaster = ->(_message, delta, type) { updates << delta if type == :update && delta }

    [ provider(credentials, stream: true, stream_broadcaster: broadcaster).prompt, updates.compact_blank ]
  end

  def stub_stream(*frames)
    stub_request(:post, "#{MODEL_URL}/invoke-with-response-stream").to_return(
      headers: { "Content-Type" => "application/vnd.amazon.eventstream" }, body: frames.join
    )
  end

  def event_frame(event)
    frame({ bytes: Base64.strict_encode64(event.to_json) }.to_json, ":message-type" => "event", ":event-type" => "chunk")
  end

  def frame(payload, headers)
    Aws::EventStream::Encoder.new.encode(Aws::EventStream::Message.new(
      headers: headers.transform_values { |value| Aws::EventStream::HeaderValue.new(value: value, type: "string") },
      payload: StringIO.new(payload)
    ))
  end

  def text_events(*deltas)
    [
      { type: "message_start", message: { id: "msg_1", type: "message", role: "assistant", model: MODEL, content: [],
                                          stop_reason: nil, stop_sequence: nil, usage: { input_tokens: 10, output_tokens: 0 } } },
      { type: "content_block_start", index: 0, content_block: { type: "text", text: "" } },
      *deltas.map { |text| { type: "content_block_delta", index: 0, delta: { type: "text_delta", text: text } } },
      { type: "content_block_stop", index: 0 },
      { type: "message_delta", delta: { stop_reason: "end_turn", stop_sequence: nil }, usage: { output_tokens: 4 } },
      { type: "message_stop" }
    ]
  end
end
