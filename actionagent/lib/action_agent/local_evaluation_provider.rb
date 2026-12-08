# frozen_string_literal: true

require "active_agent/providers/open_ai/chat_provider"

module ActionAgent
  # The framework's chat protocol handles tool calls, pauses and token
  # accumulation. Only the transport changes: each turn uses the local CLI.
  class LocalEvaluationProvider < ActiveAgent::Providers::OpenAI::ChatProvider
    class Options < ActiveAgent::Providers::Common::BaseModel
      def extra_headers = {}
    end

    def self.options_klass = Options

    class Codex < LocalEvaluationProvider
      def self.service_name = "codex"
    end

    class ClaudeCode < LocalEvaluationProvider
      def self.service_name = "claude_code"
    end

    def self.for(runner)
      { "codex" => Codex, "claude_code" => ClaudeCode }.fetch(runner.to_s)
    end

    private

    def api_prompt_execute(parameters)
      LocalEvaluationRunner.turn(service_name, parameters)
    end
  end
end
