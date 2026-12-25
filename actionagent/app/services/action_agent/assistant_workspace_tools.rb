# frozen_string_literal: true

module ActionAgent
  # Model calls can propose typed UI, never pass component props, routes,
  # credentials or actions. The normal dashboard forms own all writes.
  module AssistantWorkspaceTools
    SETUP_PANELS = %w[provider_keys mcp github codex claude_code].freeze
    CHECKS = %w[contains not_contains tools].freeze
    SCENARIO_FIELDS = CHECKS.index_with do
      { type: "array", items: { type: "string", minLength: 1, maxLength: 200 }, maxItems: 8 }
    end.merge("prompt" => { type: "string", minLength: 1, maxLength: 2000 }).freeze

    DEFINITIONS = [
      {
        name: "find_agents", description: "Look for existing workspace agents before designing a suite. Optional literal name or description fragment.",
        parameters: { type: "object", properties: { query: { type: "string", maxLength: 100 } }, additionalProperties: false }
      },
      {
        name: "prepare_evaluation_draft",
        description: "Show editable cases for review. Select a matching agent_id from find_agents. Omit the ID when the user needs a new agent. Each case needs a prompt and at least one check.",
        parameters: {
          type: "object", additionalProperties: false, required: %w[name scenarios],
          properties: {
            name: { type: "string", minLength: 2, maxLength: 100 }, agent_id: { type: "integer" },
            scenarios: { type: "array", minItems: 1, maxItems: 12,
              items: { type: "object", required: [ "prompt" ], properties: SCENARIO_FIELDS, additionalProperties: false } }
          }
        }
      },
      {
        name: "show_setup", description: "Offer a dashboard setup panel. The user enters credentials there and decides whether to connect.",
        parameters: { type: "object", properties: { panel: { type: "string", enum: SETUP_PANELS } },
          required: [ "panel" ], additionalProperties: false }
      }
    ].freeze

    private

    def find_agents(query: "")
      validate_text!(query, "Search", 0, 100)
      scope = ActionAgent.agents_for(@owner)
      if query.present?
        pattern = "%#{Agent.sanitize_sql_like(query.strip.downcase, "!")}%"
        scope = scope.where("LOWER(name) LIKE ? ESCAPE '!' OR LOWER(description) LIKE ? ESCAPE '!'", pattern, pattern)
      end
      rows = scope.reorder(:id).limit(13).select(:id, :name, :description, :status).to_a
      agents = rows.first(12).map do |agent|
        { id: agent.id, name: agent.name, description: agent.description.to_s.first(240), observed: agent.observed? }
      end
      @candidate_ids ||= []
      @candidate_ids |= agents.pluck(:id)
      { agents: agents, truncated: rows.size > 12 }
    end

    def prepare_evaluation_draft(name:, scenarios:, agent_id: nil)
      raise DashboardAssistantService::InvalidInput, "Call find_agents first" unless @candidate_ids
      raise DashboardAssistantService::InvalidInput, "One suite per turn" if @evaluation_draft
      if agent_id
        raise DashboardAssistantService::InvalidInput, "Choose a returned agent" unless @candidate_ids.include?(agent_id)
        ActionAgent.agents_for(@owner).find(agent_id)
      end
      validate_text!(name, "Suite name", 2, 100)
      raise DashboardAssistantService::InvalidInput, "Supply 1–12 scenarios" unless scenarios.is_a?(Array) && scenarios.size.between?(1, 12)
      cases = scenarios.map do |item|
        raise DashboardAssistantService::InvalidInput, "Expected scenario fields" unless item.is_a?(Hash)
        fields = item.stringify_keys
        raise DashboardAssistantService::InvalidInput, "Unknown scenario field" unless (fields.keys - SCENARIO_FIELDS.keys).empty?
        validate_text!(fields["prompt"], "Prompt", 1, 2000)
        checks = fields.slice(*CHECKS)
        checks.each do |key, list|
          raise DashboardAssistantService::InvalidInput, "Supply at most 8 #{key} checks" unless list.is_a?(Array) && list.size <= 8
          list.each { |value| validate_text!(value, key, 1, 200) }
        end
        raise DashboardAssistantService::InvalidInput, "Include expected content, forbidden content or a tool" unless checks.values.any?(&:any?)
        fields
      end
      raise DashboardAssistantService::InvalidInput, "Shorten the suite" if cases.to_json.bytesize > self.class::MAX_TOOL_RESULT_BYTES
      @evaluation_draft = { name: name.strip, scenarios: cases, agent_id: agent_id, agent_draft_id: agent_id ? nil : @drafts.last&.dig(:id) }
      { proposed: cases.length, saved: false, executed: false }
    end

    def show_setup(panel:)
      raise DashboardAssistantService::InvalidInput, "Choose an available setup panel" unless SETUP_PANELS.include?(panel)
      @setup_panels |= [ panel ]
      { panel: panel, requested: true, connected_by_assistant: false }
    end
  end
end
