# frozen_string_literal: true

require "test_helper"
require_relative "../../../lib/active_agent/providers/bedrock_provider"

class AnthropicBetaOptionTest < ActiveSupport::TestCase
  include WebMock::API

  MODEL = "claude-sonnet-4-5"
  BETA = "context-1m-2025-08-07"
  OPTIONS = { model: MODEL, messages: [ { role: "user", content: "Hello" } ] }.freeze

  test "a configured beta reaches the Messages API" do
    provider = ActiveAgent::Providers::AnthropicProvider.new(**OPTIONS, anthropic_beta: BETA)
    endpoint = %r{\Ahttps://api\.anthropic\.com/v1/messages(?:\?beta=true)?\z}
    stub_request(:post, endpoint).to_return(response)

    provider.prompt

    assert_requested :post, endpoint, headers: { "anthropic-beta" => BETA }
  end

  test "a configured beta reaches the Bedrock InvokeModel body" do
    flags = [ BETA, "output-128k-2025-02-19" ]
    provider = ActiveAgent::Providers::BedrockProvider.new(**OPTIONS, anthropic_beta: flags.join(", "),
      aws_region: "us-east-1", aws_access_key: "example", aws_secret_key: "example")
    endpoint = %r{\Ahttps://bedrock-runtime\.us-east-1\.amazonaws\.com/model/.+/invoke\z}
    stub_request(:post, endpoint).to_return(response)

    provider.prompt

    assert_requested(:post, endpoint) { |request| JSON.parse(request.body)["anthropic_beta"] == flags }
  end

  test "MCP servers keep the default MCP beta next to a configured one" do
    betas = mcp_request(anthropic_beta: BETA).betas.map(&:to_s)

    assert_equal [ BETA, "mcp-client-2025-04-04" ], betas
    assert_equal [ "mcp-client-2025-04-04" ], mcp_request.betas.map(&:to_s)
  end

  test "a configured mcp-client beta replaces the default one" do
    betas = mcp_request(anthropic_beta: "mcp-client-2025-11-20").betas.map(&:to_s)

    assert_equal [ "mcp-client-2025-11-20" ], betas
  end

  test "a configured beta appears in a preview" do
    assert_includes ActiveAgent::Providers::AnthropicProvider.new(**OPTIONS, anthropic_beta: BETA).preview, BETA
  end

  private

  def mcp_request(**options)
    ActiveAgent::Providers::Anthropic::Request.new(
      **OPTIONS, mcp_servers: [ { type: "url", name: "example", url: "https://example.org/mcp" } ], **options
    )
  end

  def response
    { status: 200, headers: { "Content-Type" => "application/json" }, body: {
      id: "msg_example", type: "message", model: MODEL, role: "assistant", stop_reason: "end_turn",
      content: [ { type: "text", text: "Hello" } ], usage: { input_tokens: 2, output_tokens: 1 }
    }.to_json }
  end
end
