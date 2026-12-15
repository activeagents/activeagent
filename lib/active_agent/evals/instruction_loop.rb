# frozen_string_literal: true

module ActiveAgent
  module Evals
    # Improves an agent's instructions against its own evaluation. It scores
    # the current instructions, asks the Judge to rewrite them from the
    # scenarios that failed, scores the rewrite, and keeps it only when more
    # scenarios pass and none that passed now fails. It repeats from the best
    # instructions so far until the target is met or the rounds run out.
    #
    # The one thing the loop does not know is how to run your agent under a
    # candidate prompt; `evaluate` is a callable `(instructions) → Report`,
    # usually a Runner whose replay passes the instructions it was given:
    #
    #   outcome = ActiveAgent::Evals::InstructionLoop.new(
    #     instructions: SupportAgent.rendered_instructions,
    #     judge: judge,
    #     available_tools: { "lookup_order" => "Find an order by number" },
    #     evaluate: ->(instructions) {
    #       ActiveAgent::Evals::Runner.new(
    #         scenarios: suite.scenarios, models: models, judge: judge, instructions: instructions,
    #         replay: ->(scenario, spec) { run_agent(scenario, spec, instructions: instructions) }
    #       ).call
    #     }
    #   ).call
    #
    #   outcome.improved?     # => true
    #   outcome.instructions  # the best instructions found
    #   outcome.diff          # what changed, line by line
    #
    # The loop never writes the instructions anywhere: the outcome is a
    # proposal for a person to review.
    #
    # A rewrite written from the scenarios it is then scored on can fit them
    # and nothing else. Name some scenario keys in `holdout` and the judge is
    # never shown their failures, while they still count towards acceptance,
    # so a rewrite that only memorised the others does not get through. One
    # replay per scenario is also noisy evidence: give the Runner `trials:`
    # when the agent's answers vary.
    class InstructionLoop
      DEFAULT_ROUNDS = 3
      # Failures quoted to the judge per rewrite.
      FAILURES_LIMIT = 8
      # Passing prompts quoted to the judge per rewrite.
      PASSING_LIMIT = 8

      # One scored set of instructions.
      #
      # @!attribute number
      #   @return [Integer] 0 for the instructions the loop started from
      # @!attribute accepted
      #   @return [Boolean] whether these became the best instructions so far
      # @!attribute reason
      #   @return [String, nil] why a rewrite was rejected
      # @!attribute regressions
      #   @return [Array<String>] scenarios that passed before this rewrite and not under it
      # @!attribute fixed
      #   @return [Array<String>] scenarios that failed before this rewrite and pass under it
      Round = Struct.new(:number, :instructions, :report, :rationale, :changes, :accepted, :reason, :regressions,
                         :fixed, :holdout, keyword_init: true) do
        # Scenario and model pairs whose every replay passed.
        def passed_units
          @passed_units ||= units.select { |_, results| results.all?(&:passed?) }.keys
        end

        def failed_units
          units.keys - passed_units
        end

        def total
          units.size
        end

        def pass_rate
          InstructionLoop.rate(passed_units.size, total)
        end

        # The pass rate over the held-out scenarios alone, or nil without any.
        def holdout_pass_rate
          held = units.keys.select { |key, _| holdout.include?(key) }
          return nil if held.empty?

          InstructionLoop.rate((held & passed_units).size, held.size)
        end

        def units
          @units ||= report.results.group_by { |result| [ result.scenario.key, result.label ] }
        end

        def to_h
          {
            "round" => number,
            "accepted" => accepted,
            "reason" => reason,
            "pass_rate" => pass_rate,
            "holdout_pass_rate" => holdout_pass_rate,
            "passed" => passed_units.size,
            "total" => total,
            "fixed" => fixed,
            "regressions" => regressions,
            "rationale" => rationale,
            "changes" => changes,
            "instructions" => instructions
          }.compact
        end
      end

      # What the loop found.
      #
      # @!attribute rounds
      #   @return [Array<Round>] the baseline, then every rewrite scored, accepted or not
      # @!attribute best
      #   @return [Round] the best instructions found; the baseline when no rewrite was accepted
      # @!attribute stopped
      #   @return [String] why the loop ended: "target_met", "rounds_exhausted",
      #     "no_revision" (the judge proposed nothing) or "repeated_revision"
      #     (it proposed instructions already scored)
      Outcome = Struct.new(:rounds, :best, :stopped, keyword_init: true) do
        def baseline
          rounds.first
        end

        def instructions
          best.instructions
        end

        def improved?
          best.number.positive?
        end

        # The baseline and best instructions line by line: unchanged lines
        # prefixed with two spaces, removed with "- " and added with "+ ".
        # Empty when nothing was accepted.
        def diff
          return "" unless improved?

          InstructionLoop.diff(baseline.instructions, best.instructions)
        end

        def to_h
          {
            "improved" => improved?,
            "stopped" => stopped,
            "baseline_pass_rate" => baseline.pass_rate,
            "pass_rate" => best.pass_rate,
            "instructions" => instructions,
            "rounds" => rounds.map(&:to_h)
          }
        end

        def to_markdown
          lines = [ "# Instruction loop", "" ]
          lines << (improved? ? "Pass rate #{baseline.pass_rate}% → #{best.pass_rate}% after round #{best.number}." : "No rewrite beat the current instructions (#{baseline.pass_rate}% pass).")
          lines << "Stopped: #{stopped.tr('_', ' ')}." << ""
          lines << "| Round | Pass rate | Holdout | Fixed | Regressed | Outcome |" << "|---|---|---|---|---|---|"
          rounds.each do |round|
            outcome = round.number.zero? ? "baseline" : (round.accepted ? "accepted" : "rejected: #{round.reason}")
            lines << "| #{round.number} | #{round.pass_rate}% | #{round.holdout_pass_rate ? "#{round.holdout_pass_rate}%" : '-'} | " \
                     "#{Array(round.fixed).size} | #{Array(round.regressions).size} | #{outcome} |"
          end
          if improved?
            lines << "" << "## Proposed instructions" << "" << "```diff" << diff << "```"
          end
          lines.join("\n")
        end
      end

      # @param instructions [String] the instructions the agent runs under now
      # @param judge [Judge] writes each rewrite (`Judge#revise_instructions`)
      # @param evaluate [#call] `(instructions) → Report`; called once for the
      #   baseline and once per rewrite, so one loop costs up to `rounds + 1`
      #   evaluations
      # @param rounds [Integer] the most rewrites to score
      # @param target_pass_rate [Numeric] stop once the best instructions reach it, 0..100
      # @param max_regressions [Integer] how many scenarios an accepted rewrite may newly fail
      # @param holdout [Array<String>] scenario keys whose failures the judge is never shown
      # @param available_tools [Hash{String=>String}] the agent's tool roster, for the judge
      # @param on_round [#call, nil] called with each Round as it is scored
      def initialize(instructions:, judge:, evaluate:, rounds: DEFAULT_ROUNDS, target_pass_rate: 100.0,
                     max_regressions: 0, holdout: [], available_tools: {}, on_round: nil)
        raise ArgumentError, "rounds must be an Integer of 1 or more, got #{rounds.inspect}" unless rounds.is_a?(Integer) && rounds >= 1
        raise ArgumentError, "InstructionLoop needs a judge to write the rewrites" unless judge

        @instructions = instructions.to_s
        @judge = judge
        @evaluate = evaluate
        @rounds = rounds
        @target_pass_rate = target_pass_rate
        @max_regressions = max_regressions
        @holdout = Array(holdout).map(&:to_s)
        @available_tools = available_tools
        @on_round = on_round
      end

      # @return [Outcome]
      def call
        best = score(0, @instructions, accepted: true)
        scored = [ best ]
        rejected = []

        stopped = @rounds.times do |index|
          break "target_met" if best.pass_rate >= @target_pass_rate

          revision = revise(best, rejected)
          break "no_revision" unless revision
          break "repeated_revision" if scored.any? { |round| round.instructions.strip == revision["instructions"] }

          candidate = score(index + 1, revision["instructions"], revision: revision, previous: best)
          scored << candidate
          if candidate.accepted
            best = candidate
            rejected = []
          else
            rejected << { "rationale" => candidate.rationale, "reason" => candidate.reason }
          end
        end
        stopped = best.pass_rate >= @target_pass_rate ? "target_met" : "rounds_exhausted" unless stopped.is_a?(String)

        Outcome.new(rounds: scored, best: best, stopped: stopped)
      end

      # @api private
      def self.rate(count, total)
        total.zero? ? 0.0 : (count * 100.0 / total).round(1)
      end

      # A line diff by longest common subsequence. Instructions are a few
      # hundred lines at most, so the quadratic table is small.
      #
      # @api private
      def self.diff(before, after)
        old = before.to_s.lines(chomp: true)
        new = after.to_s.lines(chomp: true)
        lengths = Array.new(old.size + 1) { Array.new(new.size + 1, 0) }
        (old.size - 1).downto(0) do |i|
          (new.size - 1).downto(0) do |j|
            lengths[i][j] = old[i] == new[j] ? lengths[i + 1][j + 1] + 1 : [ lengths[i + 1][j], lengths[i][j + 1] ].max
          end
        end

        out = []
        i = j = 0
        while i < old.size || j < new.size
          if i < old.size && j < new.size && old[i] == new[j]
            out << "  #{old[i]}"
            i += 1
            j += 1
          elsif i < old.size && (j == new.size || lengths[i + 1][j] >= lengths[i][j + 1])
            out << "- #{old[i]}"
            i += 1
          else
            out << "+ #{new[j]}"
            j += 1
          end
        end
        out.join("\n")
      end

      private

      def score(number, instructions, accepted: nil, revision: {}, previous: nil)
        report = @evaluate.call(instructions)
        unless report.respond_to?(:results)
          raise ArgumentError, "evaluate must return an ActiveAgent::Evals::Report, got #{report.class}"
        end

        round = Round.new(number: number, instructions: instructions, report: report, rationale: revision["rationale"],
                          changes: revision["changes"], accepted: accepted, holdout: @holdout)
        judge_against(round, previous) if previous
        @on_round&.call(round)
        round
      end

      # A rewrite is kept when it passes more than the best so far and breaks
      # no more than `max_regressions` of what that one passed.
      def judge_against(round, previous)
        round.regressions = unit_names(previous.passed_units - round.passed_units)
        round.fixed = unit_names(round.passed_units - previous.passed_units)
        round.reason =
          if round.regressions.size > @max_regressions
            "it newly failed #{round.regressions.join(', ')}"
          elsif round.passed_units.size <= previous.passed_units.size
            "it passed #{round.passed_units.size} of #{round.total}, no more than before"
          end
        round.accepted = round.reason.nil?
      end

      def unit_names(units)
        models = units.map(&:last).uniq.size > 1
        units.map { |key, label| models ? "#{key} (#{label})" : key }
      end

      def revise(best, rejected)
        failures = best.report.results.reject(&:passed?)
                       .reject { |result| @holdout.include?(result.scenario.key) }
                       .uniq { |result| [ result.scenario.key, result.label ] }
        return nil if failures.empty?

        passing = best.report.results.select(&:passed?).map { |result| result.scenario.prompt }.uniq
        @judge.revise_instructions(
          instructions: best.instructions,
          failures: failures.first(FAILURES_LIMIT).map { |result| failure(result) },
          passing: passing.first(PASSING_LIMIT),
          available_tools: @available_tools,
          rejected: rejected
        )
      end

      def failure(result)
        {
          "prompt" => result.scenario.prompt,
          "expected_tools" => result.scenario.expected_tools,
          "notes" => result.scenario.notes,
          "fault" => result.fault || result.status,
          "summary" => result.summary,
          "recommendation" => result.recommendation,
          "instruction_change" => result.diagnosis&.dig("judge", "instruction_change"),
          "tool_calls" => result.replay.tool_names,
          "answer" => result.replay.answer
        }.compact
      end
    end
  end
end
