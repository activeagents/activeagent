# frozen_string_literal: true

module ActiveAgent
  module Evals
    # Scores one Replay against an evaluation's criteria and the scenario's
    # expectations. Returns `criterion key => 0.0..1.0`, with nil for a
    # criterion that could not be scored (an llm_judge criterion with no judge,
    # or one the Scorer did not ask because the expectations failed).
    #
    # Criteria are `{ "key", "type", "config" }` hashes:
    #
    #   response_present  — the answer is non-empty
    #   min_length        — `config.chars` characters (partial credit below)
    #   max_latency_ms    — `config.ms` budget (partial credit above)
    #   token_budget      — `config.output_tokens` budget (partial credit above)
    #   contains          — `config.pattern` (a substring, or a regex) is present
    #   not_contains      — `config.pattern` is absent
    #   llm_judge         — the judge scores the answer against `config.prompt`
    #
    # The scenario's own expectations add `expected_tools`, `expected_content`,
    # `forbidden_content`, `forbidden_tools` and `expected_tool_arguments`
    # (when declared) and `tools_succeeded` (when any tool was called).
    #
    # `forbidden_tools` is 0.0 when any call was made to a tool the scenario
    # forbids, whether or not the call succeeded. `expected_tool_arguments`
    # is the share of the tools with expected arguments that were called
    # with them. A tool called more than once meets its expectation when any
    # one of its calls does, and a call that errored still counts: what the
    # agent asked for is scored here, and whether it worked by
    # `tools_succeeded`.
    class Scorer
      RULE_CRITERION_TYPES = %w[response_present min_length max_latency_ms token_budget contains not_contains].freeze
      CRITERION_TYPES = (RULE_CRITERION_TYPES + %w[llm_judge]).freeze
      # The keys `score` adds from the scenario's own expectations.
      EXPECTATION_KEYS = %w[expected_tools expected_content forbidden_content tools_succeeded
                            forbidden_tools expected_tool_arguments].freeze

      attr_reader :criteria, :judge, :judge_failed_expectations

      # @param criteria [Array<Hash>] the criteria every replay is scored on
      # @param judge [Judge, nil] scores the llm_judge criteria
      # @param judge_failed_expectations [Boolean] whether an llm_judge criterion
      #   is asked of a replay that missed one of its scenario's expectations;
      #   false leaves it nil, since the replay fails on the expectation anyway
      def initialize(criteria: [], judge: nil, judge_failed_expectations: true)
        @criteria = Array(criteria).map { |criterion| criterion.to_h.deep_stringify_keys }
        @judge = judge
        @judge_failed_expectations = judge_failed_expectations
      end

      def score(scenario, replay)
        scores = {}
        answer = replay.answer.to_s
        expectations = expectation_scores(scenario, replay)
        ask_judge = answer.present? && (@judge_failed_expectations || self.class.expectations_met?(expectations))

        @criteria.each do |criterion|
          scores[criterion["key"]] =
            if answer.blank? then 0.0
            elsif criterion["type"] == "llm_judge" && !ask_judge then nil
            else score_criterion(criterion, scenario, replay)
            end
        end

        scores.merge(expectations)
      end

      # The mean of the scored criteria, or nil when nothing could be scored.
      def self.mean(scores)
        scored = scores.values.compact
        return nil if scored.empty?

        (scored.sum / scored.size).round(3)
      end

      # Whether every expectation score in `scores` is a full 1.0. A scores
      # hash with no expectation keys is met.
      def self.expectations_met?(scores)
        scores.slice(*EXPECTATION_KEYS).values.all? { |value| value.to_f >= 1.0 }
      end

      # How long one pattern may take to match one answer. Patterns are
      # whatever the scenario's author typed, and a pathological one must not
      # stall the evaluation.
      PATTERN_TIMEOUT = 1.0

      # Whether `pattern` occurs in `text`: as a plain substring, case
      # insensitively, or else as a regex. A pattern that is not a valid
      # regex, or that takes longer than `timeout` seconds, only counts as a
      # substring. So does every pattern when `timeout` is zero or less.
      def self.matches_pattern?(text, pattern, timeout: PATTERN_TIMEOUT)
        pattern = pattern.to_s
        return false if pattern.blank?

        text = text.to_s
        return true if text.downcase.include?(pattern.downcase)
        return false unless timeout.positive?

        text.match?(Regexp.new(pattern, Regexp::IGNORECASE, timeout: timeout))
      rescue RegexpError
        false
      end

      # Whether any call the replay made to `tool` had arguments that meet
      # `expected` (see ArgumentMatcher). The patterns in `expected` share
      # `budget` across the calls.
      def self.called_with?(replay, tool, expected, budget: ArgumentMatcher::PatternBudget.new)
        replay.tool_calls.any? do |call|
          call["name"].to_s == tool.to_s && ArgumentMatcher.match?(expected, call["arguments"], budget: budget)
        end
      end

      # Returns the entries of `scenario.expected_tool_arguments` whose tool
      # `replay` never called with the expected arguments. Every pattern in
      # them shares one PATTERN_TIMEOUT.
      def self.unmet_tool_arguments(scenario, replay)
        budget = ArgumentMatcher::PatternBudget.new
        scenario.expected_tool_arguments.reject { |tool, expected| called_with?(replay, tool, expected, budget: budget) }
      end

      private

      # The scores the scenario's own expectations add, in the order they appear
      # after the criteria.
      def expectation_scores(scenario, replay)
        scores = {}
        answer = replay.answer.to_s

        if scenario.expected_tools.any?
          scores["expected_tools"] = (scenario.expected_tools & replay.tool_names).any? ? 1.0 : 0.0
        end
        if scenario.expected_patterns.any?
          hits = scenario.expected_patterns.count { |pattern| self.class.matches_pattern?(answer, pattern) }
          scores["expected_content"] = (hits.to_f / scenario.expected_patterns.size).round(3)
        end
        if scenario.forbidden_patterns.any?
          hit = scenario.forbidden_patterns.any? { |pattern| self.class.matches_pattern?(answer, pattern) }
          scores["forbidden_content"] = hit ? 0.0 : 1.0
        end
        # A tool that ran without erroring is evidence only when it is one the
        # scenario expected, by name or through its arguments: a wrong tool
        # that succeeded used to outscore calling nothing at all.
        expected_tools = scenario.expected_tools | scenario.expected_tool_arguments.keys
        if replay.tool_calls.any? && (expected_tools.empty? || (expected_tools & replay.tool_names).any?)
          scores["tools_succeeded"] = replay.failed_tool_calls.any? ? 0.0 : 1.0
        end
        if scenario.forbidden_tools.any?
          scores["forbidden_tools"] = (scenario.forbidden_tools & replay.tool_names).any? ? 0.0 : 1.0
        end
        if scenario.expected_tool_arguments.any?
          met = scenario.expected_tool_arguments.size - self.class.unmet_tool_arguments(scenario, replay).size
          scores["expected_tool_arguments"] = (met.to_f / scenario.expected_tool_arguments.size).round(3)
        end

        scores
      end

      def score_criterion(criterion, scenario, replay)
        config = criterion["config"] || {}
        answer = replay.answer.to_s

        case criterion["type"]
        when "response_present"
          answer.present? ? 1.0 : 0.0
        when "min_length"
          min = config.fetch("chars", 40).to_i
          [ answer.length.to_f / [ min, 1 ].max, 1.0 ].min
        when "max_latency_ms"
          budget = [ config.fetch("ms", 5_000).to_f, 0.0 ].max
          duration = replay.duration_ms.to_f
          duration.zero? || duration <= budget ? 1.0 : [ budget / duration, 1.0 ].min
        when "token_budget"
          budget = [ config.fetch("output_tokens", 1_000).to_f, 0.0 ].max
          tokens = replay.output_tokens.to_f
          tokens <= budget ? 1.0 : [ budget / tokens, 1.0 ].min
        when "contains"
          self.class.matches_pattern?(answer, config["pattern"]) ? 1.0 : 0.0
        when "not_contains"
          self.class.matches_pattern?(answer, config["pattern"]) ? 0.0 : 1.0
        when "llm_judge"
          @judge&.score_criterion(criterion: criterion, prompt: scenario.prompt, answer: answer)
        end
      end
    end
  end
end
