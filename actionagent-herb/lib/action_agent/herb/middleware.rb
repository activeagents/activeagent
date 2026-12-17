# frozen_string_literal: true

require "json"

module ActionAgent
  module Herb
    # Marks the pages Herb.show_to accepts, adds the feedback tool to the
    # marked ones, and serves the tool's scripts.
    class Middleware
      ASSET_PREFIX = "/action_agent_herb/"
      ASSET_ROOT = File.expand_path("../../../app/assets/javascripts/action_agent/herb", __dir__)
      ASSETS = %w[client.js source.js prompt.js].freeze

      def initialize(app)
        @app = app
      end

      def call(env)
        return @app.call(env) unless Herb.enabled?

        request = ActionDispatch::Request.new(env)
        return asset(request) if request.get? && request.path.start_with?(ASSET_PREFIX)
        return @app.call(env) unless Herb.show_to.call(request)

        status, headers, body = Herb.marking { @app.call(env) }
        return [ status, headers, body ] unless page?(status, headers, body)

        html = +""
        body.each { |part| html << part }
        body.close if body.respond_to?(:close)

        html = with_tool(html, request)
        headers = headers.merge("content-length" => html.bytesize.to_s) if headers["content-length"]
        [ status, headers, [ html ] ]
      end

      private

      # A whole HTML page: a streamed body is passed through as it is.
      def page?(status, headers, body)
        status == 200 && headers["content-type"].to_s.start_with?("text/html") &&
          headers["content-encoding"].blank? && body.respond_to?(:to_ary)
      end

      def with_tool(html, request)
        return html unless html.include?(MARKER)

        index = html.index(%r{</head>}i) || html.rindex(%r{</body>}i)
        return html unless index

        html.dup.insert(index, tags(request))
      end

      def tags(request)
        settings = { dashboard: Herb.dashboard_mount_path }
        nonce = request.content_security_policy_nonce
        %(<meta name="action-agent-herb" content="#{ERB::Util.html_escape(settings.to_json)}">) +
          %(<script type="module" src="#{ASSET_PREFIX}client.js"#{%( nonce="#{nonce}") if nonce}></script>)
      end

      def asset(request)
        name = request.path.delete_prefix(ASSET_PREFIX)
        return [ 404, { "content-type" => "text/plain" }, [ "Not found" ] ] unless ASSETS.include?(name)

        [ 200, { "content-type" => "text/javascript; charset=utf-8", "cache-control" => "no-cache" },
          [ File.read(File.join(ASSET_ROOT, name)) ] ]
      end
    end
  end
end
