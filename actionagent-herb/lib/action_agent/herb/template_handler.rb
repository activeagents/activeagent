# frozen_string_literal: true

require "herb"
require "herb/engine"
require "herb/engine/visitors/debug_visitor"

module ActionAgent
  module Herb
    # The ERB handler of an app using the gem. Action View compiles a
    # template once and keeps the method, so a template cannot be compiled
    # differently for one request. Each of the app's HTML templates is
    # therefore compiled twice: as the app's own handler compiles it, and
    # with Herb's DebugVisitor writing where each element came from.
    # Herb.marking? picks one when the template renders.
    class TemplateHandler
      # Compiles with the markers, through Action View's ERB handler so the
      # encoding and filename annotations are handled as they are for every
      # other template.
      class Marked < ActionView::Template::Handlers::ERB
        # The Herb engine that writes to Action View's output buffer: Action
        # View's own from Rails 8.2, ReActionView's before that.
        def self.base_engine
          require "action_view/template/handlers/erb/herb"
          ActionView::Template::Handlers::ERB::Herb
        rescue LoadError
          defined?(::ReActionView) ? ::ReActionView::Template::Handlers::Herb::Herb : nil
        end

        # Read by Action View's handler where it picks its ERB implementation.
        def self.erb_implementation
          @erb_implementation ||= Class.new(base_engine) do
            def initialize(input, properties = {})
              super(input, properties.to_h.merge(
                # Rails before 8.2 does not tell the engine which file it compiles.
                filename: ActiveSupport::IsolatedExecutionState[:action_agent_herb_template],
                project_path: Rails.root.to_s,
                visitors: [ ::Herb::Engine::DebugVisitor.new ],
                validate_ruby: true
              ))
            end
          end
        end

        def call(template, source)
          ActiveSupport::IsolatedExecutionState[:action_agent_herb_template] = template.identifier.to_s
          super
        ensure
          ActiveSupport::IsolatedExecutionState[:action_agent_herb_template] = nil
        end
      end

      def self.install
        unless Marked.base_engine
          Rails.logger&.warn("[actionagent-herb] Needs Rails 8.2 or the reactionview gem to mark templates; page feedback is off")
          return
        end

        current = ActionView::Template.registered_template_handler(:erb)
        return if current.is_a?(self)

        ActionView::Template.register_template_handler(:erb, new(current))
      end

      def initialize(handler)
        @handler = handler
      end

      def call(template, source)
        plain = @handler.call(template, source)
        # A handler that already marks its templates needs no second copy.
        return plain if !mark?(template) || plain.include?(MARKER)

        marked = Marked.new.call(template, source)
        # The app's own compilation stays the method's body, from its first
        # line. The marked one is evaluated under the template's name when
        # it renders, so an error in either names the template's line.
        "if !::ActionAgent::Herb.marking?;#{plain}\n" \
          "else\neval(#{marked.dump}, binding, #{template.identifier.to_s.dump}, 1)\nend"
      rescue ::Herb::Engine::CompilationError => e
        Rails.logger&.warn("[actionagent-herb] #{template.short_identifier} is not marked: #{e.message.lines.first&.strip}")
        plain
      end

      def respond_to_missing?(name, include_private = false)
        @handler.respond_to?(name, include_private) || super
      end

      def method_missing(name, ...)
        @handler.respond_to?(name) ? @handler.public_send(name, ...) : super
      end

      private

      # The app's own HTML templates; a gem's views are not the app's to edit.
      def mark?(template)
        return false unless template.format == :html

        path = template.identifier.to_s
        root = "#{Rails.root}/"
        path.start_with?(root) && !path.start_with?("#{root}vendor/")
      end
    end
  end
end
