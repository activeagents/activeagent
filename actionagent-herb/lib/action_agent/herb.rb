# frozen_string_literal: true

require "action_agent"
require "action_agent/herb/version"

module ActionAgent
  # Page feedback for coding agents. Views the host app renders with Herb can
  # say which template and ERB tag wrote each element; this gem turns that
  # on for the requests it is shown to and adds a tool to those pages that
  # sends notes about their elements to a dashboard code session.
  #
  #   ActionAgent::Herb.enabled = Rails.env.local?
  #   ActionAgent::Herb.show_to = ->(request) { request.session[:staff] }
  module Herb
    # Herb's DebugVisitor writes attributes with this prefix.
    MARKER = "data-herb-debug-"

    autoload :Middleware, "action_agent/herb/middleware"
    autoload :TemplateHandler, "action_agent/herb/template_handler"

    # Whether the gem does anything in this process. Unset, it is on in
    # development only: a marked page names the app's files and ERB source.
    mattr_accessor :enabled

    # Called with each request; a true answer marks that page and adds the
    # tool to it. Every other request renders exactly as it would without
    # the gem.
    mattr_accessor :show_to, default: ->(_request) { true }

    # Where the dashboard engine is mounted, when the routes do not say.
    mattr_accessor :dashboard_path

    class << self
      def enabled?
        enabled.nil? ? Rails.env.development? : enabled
      end

      def configure
        yield self
      end

      # Whether the templates rendering now write their markers.
      def marking?
        ActiveSupport::IsolatedExecutionState[:action_agent_herb_marking] == true
      end

      def marking
        previous = ActiveSupport::IsolatedExecutionState[:action_agent_herb_marking]
        ActiveSupport::IsolatedExecutionState[:action_agent_herb_marking] = true
        yield
      ensure
        ActiveSupport::IsolatedExecutionState[:action_agent_herb_marking] = previous
      end

      def dashboard_mount_path
        return dashboard_path if dashboard_path

        route = Rails.application.routes.routes.find do |candidate|
          app = candidate.app
          app = app.app while app.respond_to?(:app) && app != ActionAgent::Engine
          app == ActionAgent::Engine
        end
        route && route.path.spec.to_s.sub(/\(.*\z/, "").chomp("/")
      end
    end
  end
end

require "action_agent/herb/railtie"
