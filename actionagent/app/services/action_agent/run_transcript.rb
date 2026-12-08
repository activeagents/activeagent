# frozen_string_literal: true

module ActionAgent
  class RunTranscript
    # The run's slice of its agent's conversation stream, for the shared
    # InteractionStream UI. User messages carry the run's trace_id in
    # provenance (SolidAgent::HasContext); the slice spans from this run's
    # user message up to the next user message with a different trace_id.
    # Prepended with the system instructions the run executed under
    # (captured in output_metadata; falls back to the agent's current ones).
    def self.messages(run, current_instructions: true)
      return [] if run.trace_id.blank?

      messages, start_index = run_slice_start(run)
      return [] unless start_index

      slice = [ messages[start_index] ]
      messages[(start_index + 1)..].each do |message|
        trace = message.provenance&.dig("trace_id")
        break if message.role == "user" && trace.present? && trace != run.trace_id

        slice << message
      end

      serialized = slice.map { |message| AgentMessageSerializer.call(message) }
      instructions = run.output_metadata&.dig("instructions").presence
      instructions ||= run.agent.instructions if current_instructions
      if instructions.present?
        serialized.unshift(
          id: "run-#{run.id}-system",
          role: "system",
          content: instructions,
          created_at: (run.started_at || run.created_at).iso8601(3)
        )
      end
      serialized
    end

    # solid_agent keys the persisted context by action_name, so each action
    # has its own stream. The run's own action is searched first; a run
    # whose action is blank or legacy (or whose trace landed in another
    # stream) falls back to every context of the agent, newest first.
    # Picking only the newest context regardless of action left the
    # conversation empty for every run of any other action.
    def self.run_slice_start(run)
      contexts = AgentContext.for_agents(Agent.where(id: run.agent_id)).order(created_at: :desc)
      action = run.action_name.presence || run.output_metadata&.dig("action").presence || Agent::DEFAULT_ACTION

      candidates = contexts.for_action(action).to_a
      candidates += contexts.to_a.reject { |context| candidates.include?(context) }

      candidates.each do |context|
        messages = context.messages.chronological.to_a
        start_index = messages.index do |message|
          message.role == "user" && message.provenance&.dig("trace_id") == run.trace_id
        end
        return [ messages, start_index ] if start_index
      end

      [ [], nil ]
    end
    private_class_method :run_slice_start
  end
end
