# frozen_string_literal: true

module ActionAgent
  module Herb
    class Railtie < Rails::Railtie
      # Added whatever `enabled` says: the app's own initializers, which set
      # it, run after this one. The middleware asks on every request.
      initializer "action_agent_herb.middleware" do |app|
        app.middleware.use Middleware
      end

      # After every other gem has registered its ERB handler, so the one
      # wrapped is the one the app renders with.
      config.after_initialize do
        TemplateHandler.install if Herb.enabled?
      end
    end
  end
end
