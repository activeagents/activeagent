# frozen_string_literal: true

require "test_helper"

class MCPClientDiscoveryTest < ActiveSupport::TestCase
  def client_with_server(session: "S1", &response)
    stub_request(:post, "http://127.0.0.1:18191/mcp").to_return do |request|
      rpc = JSON.parse(request.body)
      case rpc.fetch("method")
      when "initialize"
        { headers: { "Mcp-Session-Id" => session }.compact, body: { id: rpc["id"], result: {} }.to_json }
      when "notifications/initialized"
        { status: 202, body: "" }
      else
        response.call(rpc, request)
      end
    end
    ActionAgent::MCPClient.new(url: "http://127.0.0.1:18191/mcp")
  end

  test "tool discovery surfaces RPC errors and accepts an empty result list" do
    client = client_with_server do |rpc|
      { body: { id: rpc["id"], error: { code: -32603, message: "Fixture problem", data: "private detail" } }.to_json }
    end
    error = assert_raises(ActionAgent::MCPClient::Error) { client.list_tools }
    assert_match(/-32603/, error.message)
    refute_includes error.message, "private detail"

    client = client_with_server { |rpc| { body: { id: rpc["id"], result: { tools: [] } }.to_json } }
    assert_empty client.list_tools
  end

  test "a missing result list is reported as an invalid discovery reply" do
    client = client_with_server { |rpc| { body: { id: rpc["id"], result: {} }.to_json } }
    assert_raises(ActionAgent::MCPClient::Error) { client.list_tools }
  end
end
