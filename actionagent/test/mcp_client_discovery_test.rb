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
    assert_includes error.message, "Fixture problem"
    refute_includes error.message, "private detail"

    client = client_with_server { |rpc| { body: { id: rpc["id"], result: { tools: [] } }.to_json } }
    assert_empty client.list_tools
  end

  test "a null error beside a valid result is no error" do
    client = client_with_server do |rpc|
      { body: { jsonrpc: "2.0", id: rpc["id"], result: { tools: [ { name: "lookup", description: "Find a ticket" } ] }, error: nil }.to_json }
    end

    assert_equal [ "lookup" ], client.list_tools.map { |tool| tool[:name] }
  end

  test "a missing result list is reported as an invalid discovery reply" do
    client = client_with_server { |rpc| { body: { id: rpc["id"], result: {} }.to_json } }
    assert_raises(ActionAgent::MCPClient::Error) { client.list_tools }
  end

  # #425: a run whose every server failed discovery fails loudly rather than
  # letting the model answer without its tools. A JSON-RPC error must count.
  test "a server answering tools/list with a JSON-RPC error has failed discovery" do
    catalog = ActionAgent.mcp_catalog
    ActionAgent.mcp_catalog = [ { key: "tickets", name: "Tickets", transport: "http", url: "http://127.0.0.1:18191/mcp" } ]
    client_with_server { |rpc| { body: { id: rpc["id"], error: { code: -32001, message: "Unauthorized" } }.to_json } }
    agent = ActionAgent::Agent.new(name: "Probe", status: :draft, provider: "openai", model: "gpt-4o-mini",
                                   mcp_servers: [ { "key" => "tickets", "name" => "Tickets" } ])
    dispatcher = ActionAgent::MCPToolDispatcher.new(agent)

    assert_empty dispatcher.tool_definitions
    assert dispatcher.all_servers_failed?
    assert_includes dispatcher.discovery_errors["tickets"], "Unauthorized"
  ensure
    ActionAgent.mcp_catalog = catalog
  end

  # A server without the tools capability answers tools/list with "method not
  # found". It serves no tools, as an empty list says, and has not failed.
  test "a server that does not implement tools/list serves no tools and has not failed discovery" do
    catalog = ActionAgent.mcp_catalog
    ActionAgent.mcp_catalog = [ { key: "notes", name: "Notes", transport: "http", url: "http://127.0.0.1:18191/mcp" } ]
    client = client_with_server { |rpc| { body: { id: rpc["id"], error: { code: -32601, message: "Method not found" } }.to_json } }
    assert_empty client.list_tools

    agent = ActionAgent::Agent.new(name: "Probe", status: :draft, provider: "openai", model: "gpt-4o-mini",
                                   mcp_servers: [ { "key" => "notes", "name" => "Notes" } ])
    dispatcher = ActionAgent::MCPToolDispatcher.new(agent)

    assert_empty dispatcher.tool_definitions
    refute dispatcher.all_servers_failed?
    assert_empty dispatcher.discovery_errors
  ensure
    ActionAgent.mcp_catalog = catalog
  end
end
