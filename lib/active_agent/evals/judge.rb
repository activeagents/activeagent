# frozen_string_literal: true

module ActiveAgent
  module Evals
    # A second model that scores answers, refines recommendations, and picks a
    # winner. The gem owns the prompts and the parsing; the caller supplies the
    # one thing that differs per stack — how to get a completion:
    #
    #   judge = ActiveAgent::Evals::Judge.new(label: "claude-opus-5") do |instructions:, prompt:|
    #     RubyLLM.chat(model: "claude-opus-5").with_instructions(instructions).ask(prompt).content
    #   end
    #
    # A judge serves four different calls, and a block that accepts `kind:` is
    # told which one it is serving — `:score`, `:recommend`, `:verdict` or
    # `:revise` — so a
    # host can trace them apart, budget them apart, or score with a cheaper model
    # than it writes the verdict with:
    #
    #   Judge.new(label: "claude-opus-5") do |instructions:, prompt:, kind:|
    #     model = kind == :score ? "claude-haiku-4-5" : "claude-opus-5"
    #     RubyLLM.chat(model: model).with_instructions(instructions).ask(prompt).content
    #   end
    #
    # The keyword is passed only to a block that names it (or collects `**`), so
    # a two-keyword block written before this is unaffected. Without it the only
    # signal is the `instructions` string, which means matching on the gem's own
    # prose — and a reworded constant then mislabels silently instead of failing.
    #
    # Every method returns nil when the judge fails or answers unusably, so an
    # evaluation degrades to rule scoring rather than aborting.
    class Judge
      SCORE_INSTRUCTIONS = "You are an impartial evaluation judge. Respond ONLY with JSON: " \
                           '{"score": <float between 0.0 and 1.0>}'
      RECOMMEND_INSTRUCTIONS = "You diagnose why an AI agent failed a task and recommend the fix. Respond ONLY with JSON."
      VERDICT_INSTRUCTIONS = "You are an impartial evaluation judge comparing model cohorts. Respond ONLY with JSON."
      REVISE_INSTRUCTIONS = "You improve the grading criteria an evaluation judge scores answers against, so its " \
                            "scores match how people rated the same answers. Respond ONLY with JSON."

      attr_reader :label

      # @param label [String] how reports name the judge (usually its model)
      # @yieldparam instructions [String] the system prompt
      # @yieldparam prompt [String] the user prompt
      # @yieldparam kind [Symbol] which call this is — `:score`, `:recommend`,
      #   `:verdict` or `:revise`. Passed only to a block that accepts it.
      # @yieldreturn [String] the completion text
      # How much of a scenario's notes the judge reads. Where a suite's notes
      # are its grading rubric, a "Must not…" clause tends to come last, and a
      # judge that never saw it recommends against it.
      NOTES_LIMIT = 1_500
      # The most of one tool result the task-completion prompt quotes.
      TOOL_RESULT_LIMIT = 600

      # A caller that explicitly selected a judge may require transport errors
      # to abort that run. By default an unavailable judge leaves a score empty.
      def initialize(label:, strict: false, &generate)
        raise ArgumentError, "Judge.new needs a block that returns the model's completion" unless generate

        @strict = strict
        @label = label
        @generate = generate
      end

      # Scores `answer` against one llm_judge criterion, 0.0..1.0.
      def score_criterion(criterion:, prompt:, answer:)
        return nil if answer.blank?

        guidance = criterion.dig("config", "prompt").presence || criterion["key"].to_s.humanize
        parse_score(ask(SCORE_INSTRUCTIONS, <<~PROMPT, :score))
          Criterion: #{guidance}

          The user asked:
          ---
          #{prompt.to_s.truncate(1_500)}
          ---

          The agent answered:
          ---
          #{answer.to_s.truncate(4_000)}
          ---

          Score the answer against the criterion from 0.0 (fails completely) to 1.0 (fully satisfies).
          Respond only with JSON: {"score": <float>}
        PROMPT
      end

      # Scores how well `answer` accomplishes the scenario's task, 0.0..1.0 —
      # the single-criterion judgement for a scenario with no criteria of its own.
      #
      # `tool_calls` is the replay's record of what the agent called before it
      # answered (`Replay#tool_calls`). The rubric rewards tool-backed data,
      # which the judge can only recognise when it is shown the calls: without
      # them "There are 19 open issues." reads as a guess, however it was
      # reached. Omit it and the judge grades the answer alone, as before.
      def score_task(scenario:, answer:, tool_calls: nil)
        return nil if answer.blank?

        parse_score(ask(SCORE_INSTRUCTIONS, <<~PROMPT, :score))
          A user asked an assistant:
          ---
          #{scenario.prompt}
          ---
          #{"Context for the evaluator: #{scenario.notes.truncate(NOTES_LIMIT)}\n" if scenario.notes.present?}
          #{tool_evidence(tool_calls)}
          The assistant answered:
          ---
          #{answer.to_s.truncate(4_000)}
          ---

          Score from 0.0 (the task was not done — a refusal, a guess, or an unrelated answer) to 1.0 (the task
          was done with specific, tool-backed data and a clear next step for the user).
          Respond only with JSON: {"score": <float>}
        PROMPT
      end

      # Asks what to change so the scenario passes. Returns a hash with any of
      # `recommendation`, `suggested_tool` (`{ "name", "description" }`) and
      # `instruction_change`, or nil.
      def recommend(scenario:, replay:, diagnosis:, available_tools: {}, instructions: nil)
        roster = available_tools.to_h.map { |name, description| "- #{name}: #{description.to_s.truncate(160)}" }.join("\n")
        calls = replay.tool_calls.map do |call|
          "- #{call['name']}#{' (errored)' if call['error']}: #{call['arguments'].to_json.truncate(200)}"
        end.join("\n")

        parsed = parse_object(ask(RECOMMEND_INSTRUCTIONS, <<~PROMPT, :recommend))
          An AI agent failed one evaluation scenario. Recommend the fix.

          Agent instructions:
          ---
          #{instructions.to_s.truncate(2_000).presence || '(no instructions configured)'}
          ---

          Tools available to the agent:
          #{roster.presence || '(none)'}

          Scenario (the user's message):
          #{scenario.prompt}
          #{"Expected tools: #{scenario.expected_tools.join(', ')}" if scenario.expected_tools.any?}
          #{"Notes: #{scenario.notes.truncate(NOTES_LIMIT)}" if scenario.notes.present?}

          Tools the agent called:
          #{calls.presence || '(none)'}

          The agent's answer:
          ---
          #{replay.answer.to_s.truncate(2_500).presence || '(empty)'}
          ---

          Detected fault: #{diagnosis.fault} — #{diagnosis.summary}

          Say what to change so this scenario passes. If the agent lacks a tool for the task, describe the
          tool to add. If the tools suffice, say what to change in the instructions.
          Respond ONLY with JSON:
          {"recommendation": "<two sentences at most>",
           "suggested_tool": {"name": "snake_case_name", "description": "what it returns"} or null,
           "instruction_change": "<the sentence to add or change>" or null}
        PROMPT

        parsed = parsed&.slice("recommendation", "suggested_tool", "instruction_change")&.compact
        return nil if parsed.blank?

        %w[recommendation instruction_change].each do |key|
          parsed.delete(key) unless parsed[key].is_a?(String) && parsed[key].present?
        end
        parsed["suggested_tool"] = suggested_tool(parsed["suggested_tool"]) if parsed.key?("suggested_tool")
        parsed.compact.presence
      end

      # Picks the model that best accomplishes the agent's goals from the
      # per-model summaries (Report#summary_by_model). Returns
      # `{ "winner", "rationale" }` or nil; a winner that is not one of the
      # compared models is discarded.
      def verdict(summaries, instructions: nil)
        lines = summaries.map do |label, stats|
          faults = (stats["faults"] || {}).map { |fault, count| "#{fault}×#{count}" }.join(", ")
          # The agent's cost only: what the judge itself spent scoring a
          # cohort says nothing about the model under comparison.
          "#{label}: pass rate #{stats['pass_rate']}%, mean score #{stats['avg_score'] || 'n/a'}, " \
            "avg latency #{stats['avg_duration_ms'] || 'n/a'}ms, cost $#{stats['cost'] || 'n/a'}" \
            "#{", faults: #{faults}" if faults.present?}"
        end

        parsed = parse_object(ask(VERDICT_INSTRUCTIONS, <<~PROMPT, :verdict))
          An AI agent ran the same scenarios under several models. Its goals:
          ---
          #{instructions.to_s.truncate(1_000).presence || '(no instructions configured)'}
          ---

          Results per model:
          #{lines.join("\n")}

          Which model best accomplishes the agent's goals, weighing task completion first and cost and
          latency second? Respond ONLY with JSON: {"winner": "<model>", "rationale": "<at most two sentences>"}
        PROMPT

        return nil unless parsed && summaries.key?(parsed["winner"])

        { "winner" => parsed["winner"], "rationale" => parsed["rationale"].to_s }
      end

      # Rewords one criterion so the judge scores `disagreements` the way the
      # people who rated them did. Each disagreement is an answer this
      # criterion scored against a person's rating: `{ prompt:, answer:,
      # rating:, comment:, score: }`. A criterion with no `config.prompt` is
      # the task judgement (#score_task), and the revision is then a criterion
      # to add.
      #
      # Returns a hash with `prompt` (the revised criterion), `rationale` and,
      # when the people relied on something the judge is never shown,
      # `missing_evidence`; nil when the judge proposes nothing usable.
      def revise_criterion(criterion:, disagreements:)
        current = criterion.dig("config", "prompt").presence
        cases = disagreements.each_with_index.map do |example, index|
          <<~CASE
            Case #{index + 1}: the judge scored this #{format('%.2f', example[:score])}; a person rated it #{example[:rating]}.
            #{"The person's comment: #{example[:comment].to_s.truncate(500)}\n" if example[:comment].present?}The user asked:
            #{example[:prompt].to_s.truncate(600)}
            The agent answered:
            #{example[:answer].to_s.truncate(1_200)}
          CASE
        end.join("\n")

        parsed = parse_object(ask(REVISE_INSTRUCTIONS, <<~PROMPT, :revise))
          An evaluation judge scores an AI agent's answers from 0.0 to 1.0 against this criterion:
          ---
          #{current || '(none: the judge scores only whether the task the user asked for was done)'}
          ---

          On the cases below its score went against how a person rated the same answer.

          #{cases}
          Rewrite the criterion so a judge following it would score these cases as the people rated them, while
          still scoring other answers sensibly. Keep it general: state what a good answer does and what a bad one
          does, and do not mention these cases or their details. If the people relied on something the judge is
          never shown (the judge reads only the user's message and the agent's answer), say what that is.
          Respond ONLY with JSON:
          {"prompt": "<the revised criterion>",
           "rationale": "<two sentences at most on what the criterion missed>",
           "missing_evidence": "<what the judge would need to see>" or null}
        PROMPT

        return nil unless parsed && parsed["prompt"].is_a?(String) && parsed["prompt"].present?

        %w[prompt rationale missing_evidence].each_with_object({}) do |key, revision|
          revision[key] = parsed[key].strip if parsed[key].is_a?(String) && parsed[key].present?
        end
      end

      private

      # The judge is asked for `{ "name", "description" }`; a bare string is
      # taken as the name, and anything else is dropped rather than rendered
      # as an empty tool.
      def suggested_tool(tool)
        case tool
        when Hash
          if tool["name"].is_a?(String) && tool["name"].present?
            { "name" => tool["name"], "description" => tool["description"].is_a?(String) ? tool["description"] : "" }
          end
        when String
          { "name" => tool, "description" => "" } if tool.present?
        end
      end

      def ask(instructions, prompt, kind)
        @generate.call(**ask_arguments(instructions, prompt, kind)).to_s
      rescue StandardError => e
        raise if @strict
        warn_failure(e)
        nil
      end

      # The block signature is public API, and every judge written before `kind:`
      # existed takes exactly `instructions:` and `prompt:` — passing a third
      # keyword to one of those raises ArgumentError, which `ask` would swallow
      # as a judge failure, degrading the run to rule scoring. So the kind goes
      # only to a block that asked for it.
      def ask_arguments(instructions, prompt, kind)
        arguments = { instructions: instructions, prompt: prompt }
        arguments[:kind] = kind if generate_accepts_kind?
        arguments
      end

      # True for a block naming `kind:` or collecting `**`. Memoized because the
      # answer cannot change for a given judge and `ask` runs per scored result.
      def generate_accepts_kind?
        return @generate_accepts_kind if defined?(@generate_accepts_kind)

        @generate_accepts_kind = @generate.parameters.any? do |type, name|
          type == :keyrest || (name == :kind && (type == :key || type == :keyreq))
        end
      end

      def warn_failure(error)
        message = "[ActiveAgent::Evals] judge #{label} failed: #{error.class}: #{error.message}"
        if defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger
          Rails.logger.warn(message)
        else
          warn(message)
        end
      end

      # What the agent called and what came back, for the task-completion
      # prompt. Results are cut short: the judge needs to see that the answer
      # has a source, not to re-read every row.
      def tool_evidence(tool_calls)
        return "" if tool_calls.nil?

        calls = Array(tool_calls).map do |call|
          line = "- #{call['name']}#{' (errored)' if call['error']}: #{call['arguments'].to_json.truncate(200)}"
          detail = call["detail"].to_s
          detail.present? ? "#{line}\n  returned: #{detail.truncate(TOOL_RESULT_LIMIT)}" : line
        end

        <<~EVIDENCE
          Before answering, the assistant called these tools (their results are the data it had):
          #{calls.join("\n").presence || '(none)'}
        EVIDENCE
      end

      def parse_score(content)
        value = parse_object(content)&.dig("score")
        return nil unless value.is_a?(Numeric) && value.finite?

        value.to_f.clamp(0.0, 1.0)
      end

      def parse_object(content)
        json = content.to_s[/\{.*\}/m]
        return nil unless json

        parsed = JSON.parse(json)
        parsed.is_a?(Hash) ? parsed : nil
      rescue JSON::ParserError
        nil
      end
    end
  end
end
