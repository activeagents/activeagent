# frozen_string_literal: true

module ActiveAgent
  module Evals
    # Proposes splitting one agent into an orchestrator and specialist
    # sub-agents, so the main agent stops carrying every tool definition in
    # its context on every request.
    #
    # The evidence is an evaluation Report: which tools each scenario called
    # or expected, and which group the scenario belongs to. A tool used
    # mostly by one group's scenarios is drafted into that group's
    # sub-agent; a tool used across groups, or by none, stays with the
    # orchestrator. A Judge, when given, turns that draft into named
    # sub-agents with a description for the orchestrator and instructions of
    # their own; its answer is checked against the roster, so it cannot
    # invent a tool or give one to two sub-agents.
    #
    #   proposal = ActiveAgent::Evals::DelegationProposal.new(
    #     tools: SupportAgent.tool_definitions,  # [{ name:, description:, parameters: }] or { name => description }
    #     report: report,
    #     instructions: SupportAgent.rendered_instructions,
    #     judge: judge
    #   ).call
    #
    #   proposal.worthwhile?                # => true
    #   proposal.agents.map(&:name)         # => ["orders", "billing"]
    #   proposal.orchestrator_tools         # => ["search_help"]
    #   proposal.orchestrator_instructions  # the section that tells the main agent what each specialist does
    #   proposal.context                    # => { "before" => 5210, "orchestrator" => 1480, "saved" => 3730, "saved_percent" => 71.6 }
    #
    # The proposal changes nothing. Build the sub-agents it names (with
    # ActiveAgent, `delegation` and `delegate_to`), then run the same suite
    # against the orchestrator to see whether the split holds up.
    class DelegationProposal
      # The share of a tool's use one group must account for before the tool
      # is drafted into that group's sub-agent.
      DEFAULT_SHARE = 0.6
      DEFAULT_MIN_TOOLS = 2
      # Characters per token, for sizing a tool definition without a tokenizer.
      CHARS_PER_TOKEN = 4.0

      # One proposed sub-agent.
      #
      # @!attribute name
      #   @return [String] snake_case; the tool name the orchestrator would call
      # @!attribute description
      #   @return [String] what the orchestrator reads to decide when to delegate
      # @!attribute tools
      #   @return [Array<String>] the tool names that move to this sub-agent
      # @!attribute instructions
      #   @return [String] a first draft of the sub-agent's system instructions
      # @!attribute scenario_keys
      #   @return [Array<String>] the scenarios that used or expected its tools
      # @!attribute context_tokens
      #   @return [Integer] the estimated size of its own tool definitions
      # @!attribute source
      #   @return [String] "usage" for a draft read off the report, "judge" when the judge wrote it
      Agent = Struct.new(:name, :description, :tools, :instructions, :scenario_keys, :context_tokens, :source,
                         keyword_init: true) do
        def class_name
          "#{name.camelize}Agent"
        end

        def to_h
          super.stringify_keys.merge("class_name" => class_name)
        end
      end

      # What was proposed.
      #
      # @!attribute agents
      #   @return [Array<Agent>] empty when no split is proposed
      # @!attribute orchestrator_tools
      #   @return [Array<String>] the tools the main agent keeps
      # @!attribute unused_tools
      #   @return [Array<String>] tools no scenario called or expected; empty without a report
      # @!attribute context
      #   @return [Hash] estimated tokens of tool definitions in the main
      #     agent's context: "before", "orchestrator" (the tools it keeps plus
      #     one delegation tool per sub-agent), "saved" and "saved_percent"
      # @!attribute usage
      #   @return [Hash] per tool name: "calls", "scenarios" and "groups"
      Proposal = Struct.new(:agents, :orchestrator_tools, :unused_tools, :context, :usage, :rationale, :tools,
                            keyword_init: true) do
        # Whether a split is proposed and shrinks the main agent's context.
        def worthwhile?
          agents.any? && context["saved"].positive?
        end

        # The section to add to the main agent's instructions: what each
        # specialist does, what it can do that the main agent cannot, and how
        # to hand work over. Empty when no split is proposed.
        def orchestrator_instructions
          return "" if agents.empty?

          lines = [
            "## Specialists",
            "",
            "You coordinate specialist agents. Each one has tools you do not. Delegate the part of a request a " \
            "specialist covers and write every detail it needs into the task: it sees only what you send, not this " \
            "conversation. Answer the user yourself from what the specialists return.",
            ""
          ]
          agents.each { |agent| lines << "- `#{agent.name}`: #{agent.description} It can use: #{agent.tools.join(', ')}." }
          if orchestrator_tools.any?
            lines << "" << "Use your own tools (#{orchestrator_tools.join(', ')}) for everything else."
          end
          lines.join("\n")
        end

        def to_h
          {
            "worthwhile" => worthwhile?,
            "agents" => agents.map(&:to_h),
            "orchestrator_tools" => orchestrator_tools,
            "unused_tools" => unused_tools,
            "orchestrator_instructions" => orchestrator_instructions,
            "context" => context,
            "rationale" => rationale
          }.compact
        end

        def to_markdown
          return "# Sub-agent proposal\n\nNo split is proposed: no group of tools is used apart from the rest." if agents.empty?

          lines = [ "# Sub-agent proposal", "" ]
          lines << "Tool definitions in the main agent's context: about #{context['before']} tokens now, " \
                   "#{context['orchestrator']} after the split (#{context['saved_percent']}% less). These are estimates."
          lines << "" << rationale if rationale.present?
          agents.each do |agent|
            lines << "" << "## #{agent.class_name}" << "" << agent.description << ""
            lines << "- Tools (about #{agent.context_tokens} tokens): #{agent.tools.join(', ')}"
            lines << "- Scenarios: #{agent.scenario_keys.join(', ')}" if agent.scenario_keys.any?
            lines << "" << "Instructions:" << "" << agent.instructions.lines.map { |line| "> #{line}".rstrip }.join("\n")
          end
          lines << "" << "## Main agent" << ""
          lines << "- Keeps: #{orchestrator_tools.join(', ').presence || '(no tools of its own)'}"
          lines << "- Never used in this evaluation: #{unused_tools.join(', ')}" if unused_tools.any?
          lines << "" << "Add to its instructions:" << "" << orchestrator_instructions
          lines.join("\n")
        end
      end

      # @param tools [Hash{String=>String}, Array<Hash>] the agent's roster:
      #   name => description, or tool definitions with `name`, `description`
      #   and `parameters`. The context estimate counts the parameters only
      #   when they are given.
      # @param report [Report, nil] the evaluation to read tool use from
      # @param results [Array<Result>, nil] results to read instead of a report
      # @param instructions [String, nil] the agent's instructions, for the judge
      # @param judge [Judge, nil] names and describes the sub-agents
      #   (`Judge#propose_delegations`). Without one the draft read off the
      #   report is the proposal; without a report either, nothing is proposed.
      # @param min_tools [Integer] the fewest tools a sub-agent may have
      # @param max_agents [Integer, nil] the most sub-agents to propose
      # @param share [Float] see DEFAULT_SHARE
      def initialize(tools:, report: nil, results: nil, instructions: nil, judge: nil, min_tools: DEFAULT_MIN_TOOLS,
                     max_agents: nil, share: DEFAULT_SHARE)
        @tools = normalize_tools(tools)
        @results = results || report&.results || []
        @instructions = instructions
        @judge = judge
        @min_tools = min_tools
        @max_agents = max_agents
        @share = share
      end

      # @return [Proposal]
      def call
        draft = drafted_agents
        judged = judged_agents(draft)
        agents = (judged ? judged["agents"] : draft).sort_by { |agent| -agent.context_tokens }
        agents = agents.first(@max_agents) if @max_agents
        moved = agents.flat_map(&:tools)
        kept = @tools.keys - moved

        Proposal.new(
          agents: agents,
          orchestrator_tools: kept,
          unused_tools: @results.any? ? @tools.keys.reject { |name| usage.key?(name) } : [],
          context: context(agents, kept),
          usage: usage,
          rationale: judged && judged["rationale"],
          tools: @tools.transform_values { |tool| tool["description"] }
        )
      end

      # Per tool name: how many times it was called, the scenarios that
      # called or expected it, and the groups of those scenarios.
      def usage
        @usage ||= @results.each_with_object({}) do |result, tally|
          called = result.replay.tool_names
          (called + result.scenario.expected_tools).uniq.each do |name|
            next unless @tools.key?(name)

            entry = tally[name] ||= { "calls" => 0, "scenarios" => [], "groups" => [], "uses" => Hash.new(0) }
            entry["calls"] += called.count(name)
            entry["scenarios"] |= [ result.scenario.key ]
            entry["groups"] |= [ result.scenario.group ].compact
            entry["uses"][result.scenario.group] += 1
          end
        end
      end

      private

      def normalize_tools(tools)
        entries =
          case tools
          when Hash then tools.map { |name, description| { "name" => name.to_s, "description" => description.to_s } }
          else
            Array(tools).map do |tool|
              tool = tool.respond_to?(:to_h) ? tool.to_h.deep_stringify_keys : { "name" => tool.to_s }
              { "name" => tool["name"].to_s, "description" => tool["description"].to_s, "parameters" => tool["parameters"] }.compact
            end
          end
        entries.reject { |tool| tool["name"].blank? }.index_by { |tool| tool["name"] }
      end

      # One sub-agent per scenario group, holding the tools that group
      # accounts for at least `share` of the use of.
      def drafted_agents
        homes = usage.each_with_object({}) do |(name, entry), by_group|
          group, uses = entry["uses"].max_by { |_, count| count }
          next if group.nil? || uses.to_f / entry["uses"].values.sum < @share

          (by_group[group] ||= []) << name
        end

        homes.select { |_, names| names.size >= @min_tools }.map do |group, names|
          label = group_names[group] || group.to_s.humanize
          build_agent(
            name: group, tools: names, source: "usage",
            description: "Handles #{label} requests and returns what it found.",
            instructions: "You are the #{label} specialist. Another agent sends you one task at a time. Do it with " \
                          "your tools (#{names.join(', ')}) and return the facts you found, or say plainly what you " \
                          "could not find. The calling agent writes the reply to the user."
          )
        end
      end

      def group_names
        @group_names ||= @results.each_with_object({}) do |result, names|
          names[result.scenario.group] ||= result.scenario.group_name if result.scenario.group
        end
      end

      # The judge's sub-agents, kept to tools the roster has and no other
      # sub-agent took. Nil when there is no judge or it answered unusably,
      # which leaves the draft standing; an empty list is the judge saying
      # not to split.
      def judged_agents(draft)
        return nil unless @judge

        answer = @judge.propose_delegations(
          instructions: @instructions,
          tools: @tools.transform_values { |tool| tool["description"] },
          usage: usage.transform_values { |entry| entry.slice("calls", "scenarios", "groups") },
          draft: draft.map { |agent| agent.to_h.slice("name", "description", "tools") },
          max_agents: @max_agents
        )
        return nil unless answer

        taken = []
        agents = answer["agents"].filter_map do |proposed|
          names = Array(proposed["tools"]).map(&:to_s).uniq.select { |name| @tools.key?(name) } - taken
          next if names.size < @min_tools

          taken.concat(names)
          build_agent(
            name: proposed["name"], tools: names, source: "judge",
            description: proposed["description"].to_s.strip.presence || "Handles #{proposed['name'].to_s.humanize} requests.",
            instructions: proposed["instructions"].to_s.strip.presence || "Do the task you are sent with your tools and return what you found."
          )
        end
        { "agents" => agents, "rationale" => answer["rationale"] }
      end

      def build_agent(name:, tools:, description:, instructions:, source:)
        Agent.new(
          name: name.to_s.underscore.parameterize(separator: "_").delete_suffix("_agent"),
          description: description,
          tools: tools,
          instructions: instructions,
          scenario_keys: usage.values_at(*tools).compact.flat_map { |entry| entry["scenarios"] }.uniq,
          context_tokens: tools.sum { |tool| tokens(@tools.fetch(tool)) },
          source: source
        )
      end

      def context(agents, kept)
        before = @tools.values.sum { |tool| tokens(tool) }
        after = kept.sum { |name| tokens(@tools.fetch(name)) } + agents.sum { |agent| tokens(delegation_tool(agent)) }
        { "before" => before, "orchestrator" => after, "saved" => before - after,
          "saved_percent" => before.zero? ? 0.0 : ((before - after) * 100.0 / before).round(1) }
      end

      # What the orchestrator carries in a sub-agent's place.
      def delegation_tool(agent)
        { "name" => agent.name, "description" => agent.description,
          "parameters" => { "type" => "object", "required" => [ "task" ],
                            "properties" => { "task" => { "type" => "string", "description" => "What to do, with every detail needed" } } } }
      end

      def tokens(tool)
        (JSON.generate(tool).length / CHARS_PER_TOKEN).ceil
      end
    end
  end
end
