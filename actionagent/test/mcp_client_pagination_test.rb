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
end
