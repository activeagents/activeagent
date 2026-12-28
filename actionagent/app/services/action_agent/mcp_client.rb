# frozen_string_literal: true

require "net/http"
require "openssl"
require "resolv"
require "uri"
require "json"

module ActionAgent
  # Speaks Streamable HTTP MCP: initialize once per client, then call tools
  # under the session id the server hands back. One instance per server url.
  #
  # A server answers as plain JSON or as an SSE stream whose data: lines carry
  # the JSON-RPC response; both are accepted.
  class MCPClient
    OPEN_TIMEOUT_SECONDS = 5
    READ_TIMEOUT_SECONDS = 60
    # The most tools/list pages read from one server.
    MAX_TOOL_PAGES = 100

    # JSON-RPC's code for a method the server does not implement.
    METHOD_NOT_FOUND = -32601

    class Error < StandardError; end

    # Failures to reach the server at all, raised as Error so a caller
    # handles one exception for a server that cannot be called.
    NETWORK_ERRORS = [
      Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::EHOSTUNREACH, Errno::ENETUNREACH,
      Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError, SocketError
    ].freeze

    # +headers+ are sent with every request: a checkout sandbox's runtime
    # authenticates its MCP facade with a bearer token.
    #
    # +public_only+ refuses a host that resolves to anything but public
    # addresses (MCPHostGuard#public_addresses!), and connects to the address
    # that was checked. A URL a dashboard user supplied is called this way.
    def initialize(url:, label: nil, headers: {}, public_only: false)
      @uri = URI(url)
      @label = label.presence || @uri.host
      @headers = headers.to_h
      @public_only = public_only
      @mutex = Mutex.new
    end

    # The server's own tool definitions, as the provider expects them:
    # { name:, description:, parameters: }. An MCP server describes its tools
    # in tools/list, so the model is told about them in the server's words
    # rather than a copy kept in the dashboard.
    def list_tools
      ensure_session!
      listed_tools.map do |tool|
        {
          name: tool["name"],
          description: tool["description"].to_s,
          parameters: tool["inputSchema"] || { type: "object", properties: {} }
        }
      end
    rescue *NETWORK_ERRORS => e
      raise Error, "MCP server #{@label} unreachable at #{@uri} (#{e.class})"
    end

    # Returns { text:, is_error: } — the tool result's text content.
    # +log_arguments+ false keeps the argument values out of the debug log,
    # which then names only their keys: for a call that carries a
    # credential.
    def call_tool(name, arguments = {}, log_arguments: true)
      logged = log_arguments ? arguments.inspect[0, 200] : "[FILTERED] #{arguments.to_h.keys.inspect}"
      Rails.logger.debug("[MCPClient] call #{name} args=#{logged}")
      ensure_session!
      response = post(
        { jsonrpc: "2.0", id: next_id, method: "tools/call",
          params: { name: name, arguments: arguments } },
        session: @session_id
      )
      result = response["result"]
      unless result
        Rails.logger.warn("[MCPClient] #{name} unexpected response: #{response.inspect[0, 500]}")
        raise Error, (response.dig("error", "message") || "empty MCP response")
      end

      text = Array(result["content"]).filter_map { |block| block["text"] }.join("\n")
      { text: text, is_error: result["isError"] ? true : false }
    rescue *NETWORK_ERRORS => e
      raise Error, "MCP server #{@label} unreachable at #{@uri} (#{e.class})"
    end

    private

    # Every page of tools/list: a result with a nextCursor has more behind it.
    # A cursor already followed ends the listing, as does MAX_TOOL_PAGES, so a
    # server cannot keep the client asking.
    def listed_tools
      tools = []
      followed = Set.new
      params = {}

      MAX_TOOL_PAGES.times do
        response = post({ jsonrpc: "2.0", id: next_id, method: "tools/list", params: params }, session: @session_id)
        page_tools, cursor = tools_page_from(response, first_page: params.empty?)
        tools.concat(page_tools)
        break unless cursor && followed.add?(cursor)

        params = { cursor: cursor }
      end

      tools.uniq { |tool| tool["name"] }
    end

    # One page's tools and its nextCursor. Every page is checked, so an error
    # or malformed reply on a later page fails discovery rather than returning
    # the tools of the pages before it.
    #
    # A JSON-RPC error arrives with HTTP 200. Read as "no tools", it hid a
    # failed server from MCPToolDispatcher#all_servers_failed?. The
    # message is kept, as call_tool keeps it; the error's data is not.
    # Some servers send "error": null beside a valid result, which is no
    # error. A server without the tools capability answers the first request
    # "method not found": it serves no tools, as an empty list would say, and
    # has not failed.
    def tools_page_from(response, first_page:)
      error = response["error"] if response.is_a?(Hash)
      if error
        error = {} unless error.is_a?(Hash)
        return [ [], nil ] if first_page && error["code"] == METHOD_NOT_FOUND

        code = " (#{error['code']})" if error["code"].is_a?(Integer)
        message = error["message"].presence || "JSON-RPC error"
        raise Error, "MCP server #{@label} tools/list failed#{code}: #{message.to_s[0, 200]}"
      end

      result = response["result"] if response.is_a?(Hash)
      tools = result["tools"] if result.is_a?(Hash)
      raise Error, "MCP tools/list expected a list of tools" unless tools.is_a?(Array)

      [ tools, result["nextCursor"].presence ]
    end

    # Opens the session once. A server that keeps per-session state answers
    # initialize with an Mcp-Session-Id and expects it on every later request;
    # a stateless server (the shape a multi-worker Rails host serves) returns
    # none, and later requests carry no session header. Both are the protocol's
    # own contract, so an absent id is not an error — @initialized records that
    # the handshake happened either way.
    def ensure_session!
      @mutex.synchronize do
        next if @initialized

        _body, response = post_raw(
          { jsonrpc: "2.0", id: next_id, method: "initialize",
            params: { protocolVersion: "2025-03-26", capabilities: {},
                      clientInfo: { name: "activeagents", version: "1.0" } } }
        )
        @session_id = response["mcp-session-id"].presence
        @initialized = true

        post({ jsonrpc: "2.0", method: "notifications/initialized" }, session: @session_id)
      end
    end

    def post(payload, session: nil)
      body, _response = post_raw(payload, session: session)
      body
    end

    def post_raw(payload, session: nil)
      # Tool calls run inside the provider SDK's streaming enumerator — a
      # fiber, where Net::HTTP reads of SSE bodies misbehave (headers arrive,
      # body comes back empty). A dedicated thread always does real blocking
      # IO outside any fiber/scheduler context.
      #
      # The address is resolved first, on the caller's thread, so a host the
      # guard refuses raises here rather than inside the thread.
      connect_address
      Thread.new { blocking_post_raw(payload, session: session) }.value
    end

    def blocking_post_raw(payload, session: nil)
      http = Net::HTTP.new(@uri.host, @uri.port)
      # Without this an https:// endpoint is sent as plaintext to port 443.
      http.use_ssl = @uri.scheme == "https"
      # Container->host bridge hostnames (host.orb.internal) publish an IPv6
      # address whose path doesn't reach the server; dual-stack connects then
      # fail intermittently. Pin to IPv4 while keeping the Host header.
      if (address = connect_address)
        http.ipaddr = address
      end
      http.open_timeout = OPEN_TIMEOUT_SECONDS
      http.read_timeout = READ_TIMEOUT_SECONDS
      request = Net::HTTP::Post.new(@uri.request_uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/json, text/event-stream"
      request["User-Agent"] = "ActionAgent/#{ActionAgent::VERSION}"
      request["Mcp-Session-Id"] = session if session
      @headers.each { |name, value| request[name.to_s] = value }
      request.body = payload.to_json

      response = http.request(request)
      Rails.logger.debug(
        "[MCPClient] #{payload[:method]} -> #{response.code} " \
        "ct=#{response['Content-Type']} bytes=#{response.body.to_s.bytesize} session=#{session ? 'yes' : 'no'}"
      )
      unless response.code.to_i.between?(200, 299)
        Rails.logger.warn("[MCPClient] HTTP #{response.code}: #{response.body.to_s[0, 300]}")
        raise Error, "MCP server returned HTTP #{response.code}"
      end

      parsed = parse_body(response)
      if parsed.empty? && payload[:id]
        Rails.logger.warn("[MCPClient] unparsed body (#{response['Content-Type']}): #{response.body.to_s[0, 500]}")
      end
      [ parsed, response ]
    end

    # Streamable HTTP answers as plain JSON or as an SSE stream whose data:
    # lines carry the JSON-RPC response — accept both.
    def parse_body(response)
      body = response.body.to_s
      return {} if body.empty?

      if response["Content-Type"].to_s.include?("text/event-stream")
        body.lines
            .select { |line| line.start_with?("data:") }
            .filter_map { |line| JSON.parse(line.delete_prefix("data:").strip) rescue nil }
            .find { |json| json["result"] || json["error"] } || {}
      else
        # A notification carries no id, and a server may answer it with a bare
        # `null` body — JSON, but not an object.
        JSON.parse(body) || {}
      end
    rescue JSON::ParserError
      {}
    end

    # The address to connect to. For a public-only client, a checked public
    # address (IPv4 first), resolved once so every request of this client
    # reaches the address that was checked; otherwise the host's IPv4
    # address when it has one.
    def connect_address
      return ipv4_address unless @public_only

      @checked_address ||= begin
        addresses = MCPHostGuard.public_addresses!(@uri.hostname)
        addresses.find { |address| address =~ Resolv::IPv4::Regex } || addresses.first
      end
    end

    def ipv4_address
      return @ipv4_address if defined?(@ipv4_address)

      @ipv4_address = Resolv.getaddresses(@uri.host).find { |address| address =~ Resolv::IPv4::Regex }
    rescue Resolv::ResolvError
      @ipv4_address = nil
    end

    def next_id
      @id = (@id || 0) + 1
    end
  end
end
