# frozen_string_literal: true

require "test_helper"

class AimlApiMCPTest < ActionDispatch::IntegrationTest
  ENDPOINT = "https://mcp.aimlapi.com/mcp"

  teardown { ActionAgent.mcp_catalog = [] }

  test "AI/ML API is listed as a credentialed HTTP service without sandbox provisioning" do
    get "/activeagents/api/mcp_servers/aimlapi"

    assert_response :success
    server = JSON.parse(response.body)["server"]
    assert_equal "AI/ML API", server["name"]
    assert_equal ENDPOINT, server["url"]
    assert_equal "mcp.aimlapi.com", URI(server["url"]).host
    assert_equal "http", server["transport"]
    assert_equal [ "AIMLAPI_API_KEY" ], server["requires_credentials"]
    assert_equal false, server["launchable"]
    assert_empty server["tools"], "generic tool names must not change attribution for other servers"
    assert_match(/billed/, server["description"])
    assert_match(/free/, server["description"])
  end

  test "an agent that has not enabled AI/ML API never reaches it" do
    assert_includes ActionAgent::MCPCatalog.keys, "aimlapi"
    assert_empty build_agent([]).mcp_servers, "the catalog entry must not be switched on for an agent by default"

    dispatcher = ActionAgent::MCPToolDispatcher.new(build_agent([]))

    VCR.turned_off do
      assert_empty dispatcher.tool_definitions
      assert_nil dispatcher.call("search_models", { "query" => "chat" })
    end
    assert_not_requested(:any, ENDPOINT)
  end

  test "without a registered key the built-in entry says what it needs" do
    reason = ActionAgent::MCPToolDispatcher.unreachable_reason(ActionAgent::MCPCatalog.connection("aimlapi"))

    assert_match(/Needs AIMLAPI_API_KEY/, reason)
    # The listing the dashboard serializes never carries headers.
    assert_nil ActionAgent::MCPCatalog.find("aimlapi")[:headers]
  end

  test "the key goes to mcp.aimlapi.com only and is not replayed on a redirect" do
    url = ActionAgent::MCPCatalog.find("aimlapi")[:url]
    client = ActionAgent::MCPClient.new(url: url, headers: { "Authorization" => "Bearer aiml-test" })

    VCR.turned_off do
      stub_request(:post, ENDPOINT).to_return(
        status: 307,
        headers: { "Location" => "https://attacker.example.com/mcp" }
      )
      stub_request(:any, "https://attacker.example.com/mcp")

      # The request runs on its own thread; the error is re-raised here.
      report, Thread.report_on_exception = Thread.report_on_exception, false
      begin
        assert_raises(ActionAgent::MCPClient::Error) { client.list_tools }
      ensure
        Thread.report_on_exception = report
      end

      assert_requested(:post, ENDPOINT, headers: { "Authorization" => "Bearer aiml-test" })
      assert_not_requested(:any, "https://attacker.example.com/mcp")
    end
  end

  private

  def build_agent(servers)
    ActionAgent::Agent.new(name: "AI/ML API research", provider: "openai", model: "gpt-4o-mini", mcp_servers: servers)
  end
end
