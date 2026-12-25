# frozen_string_literal: true

require "test_helper"

# tools/list is paginated: a result carrying nextCursor has more tools behind it.
class MCPClientPaginationTest < ActiveSupport::TestCase
  URL = "http://127.0.0.1:18192/mcp"

  # +pages+ maps the cursor a request carries to [ tool names, nextCursor ].
  def client_with_pages(pages)
    @cursors = []
    stub_request(:post, URL).to_return do |request|
      rpc = JSON.parse(request.body)
      case rpc.fetch("method")
      when "initialize" then { body: { id: rpc["id"], result: {} }.to_json }
      when "notifications/initialized" then { status: 202, body: "" }
      else
        cursor = rpc.dig("params", "cursor")
        @cursors << cursor
        names, next_cursor = pages.call(cursor)
        result = { tools: names.map { |name| { name: name } }, nextCursor: next_cursor }.compact
        { body: { id: rpc["id"], result: result }.to_json }
      end
    end
    ActionAgent::MCPClient.new(url: URL)
  end

  test "list_tools follows nextCursor through every page" do
    pages = { nil => [ [ "first" ], "p2" ], "p2" => [ [ "second" ], "p3" ], "p3" => [ [ "third" ], nil ] }
    client = client_with_pages(->(cursor) { pages.fetch(cursor) })

    assert_equal %w[first second third], client.list_tools.pluck(:name)
    assert_equal [ nil, "p2", "p3" ], @cursors
  end

  test "list_tools stops at a repeated cursor without repeating tools" do
    client = client_with_pages(->(_cursor) { [ [ "only" ], "again" ] })

    assert_equal %w[only], client.list_tools.pluck(:name)
    assert_equal [ nil, "again" ], @cursors
  end

  test "list_tools stops after a bounded number of pages" do
    client = client_with_pages(->(cursor) { [ [ "tool_#{cursor.to_i}" ], (cursor.to_i + 1).to_s ] })

    assert_equal ActionAgent::MCPClient::MAX_TOOL_PAGES, client.list_tools.size
    assert_equal ActionAgent::MCPClient::MAX_TOOL_PAGES, @cursors.size
  end

  test "list_tools raises when a later page returns a JSON-RPC error" do
    stub_request(:post, URL).to_return do |request|
      rpc = JSON.parse(request.body)
      case rpc.fetch("method")
      when "initialize" then { body: { id: rpc["id"], result: {} }.to_json }
      when "notifications/initialized" then { status: 202, body: "" }
      else
        if rpc.dig("params", "cursor").nil?
          { body: { id: rpc["id"], result: { tools: [ { name: "first" } ], nextCursor: "p2" } }.to_json }
        else
          { body: { id: rpc["id"], error: { code: -32001, message: "Expired cursor", data: "secret" } }.to_json }
        end
      end
    end

    client = ActionAgent::MCPClient.new(url: URL, label: "Tickets")
    error = assert_raises(ActionAgent::MCPClient::Error) { client.list_tools }
    assert_match(/-32001/, error.message)
    assert_includes error.message, "Expired cursor"
    refute_includes error.message, "secret"

    catalog = ActionAgent.mcp_catalog
    ActionAgent.mcp_catalog = [ { key: "tickets", name: "Tickets", transport: "http", url: URL } ]
    agent = ActionAgent::Agent.new(name: "Probe", status: :draft, provider: "openai", model: "gpt-4o-mini",
                                   mcp_servers: [ { "key" => "tickets", "name" => "Tickets" } ])
    dispatcher = ActionAgent::MCPToolDispatcher.new(agent)

    assert_empty dispatcher.tool_definitions
    assert dispatcher.all_servers_failed?
    assert_includes dispatcher.discovery_errors["tickets"], "Expired cursor"
  ensure
    ActionAgent.mcp_catalog = catalog if defined?(catalog) && catalog
  end

  # On the first page "method not found" means the server has no tools. After
  # a page of tools it is a failure like any other.
  test "list_tools raises when a later page answers method not found" do
    stub_request(:post, URL).to_return do |request|
      rpc = JSON.parse(request.body)
      case rpc.fetch("method")
      when "initialize" then { body: { id: rpc["id"], result: {} }.to_json }
      when "notifications/initialized" then { status: 202, body: "" }
      else
        if rpc.dig("params", "cursor").nil?
          { body: { id: rpc["id"], result: { tools: [ { name: "first" } ], nextCursor: "p2" } }.to_json }
        else
          { body: { id: rpc["id"], error: { code: -32601, message: "Method not found" } }.to_json }
        end
      end
    end

    client = ActionAgent::MCPClient.new(url: URL)
    error = assert_raises(ActionAgent::MCPClient::Error) { client.list_tools }
    assert_match(/-32601/, error.message)
  end

  test "list_tools raises when a later page omits the tools array" do
    stub_request(:post, URL).to_return do |request|
      rpc = JSON.parse(request.body)
      case rpc.fetch("method")
      when "initialize" then { body: { id: rpc["id"], result: {} }.to_json }
      when "notifications/initialized" then { status: 202, body: "" }
      else
        result = rpc.dig("params", "cursor").nil? ? { tools: [ { name: "first" } ], nextCursor: "p2" } : {}
        { body: { id: rpc["id"], result: result }.to_json }
      end
    end

    client = ActionAgent::MCPClient.new(url: URL)
    assert_raises(ActionAgent::MCPClient::Error) { client.list_tools }
  end
end
