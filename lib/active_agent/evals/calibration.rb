# frozen_string_literal: true

module ActiveAgent
  module Evals
    # Used to check a Judge against people. Given answers a person has already
    # rated good or bad, it asks the judge to score each one and reports how
    # often the two agree, where they part, and how the judge's criteria could
    # be reworded so they part less.
    #
    #   examples = [
    #     { id: "trace-1", prompt: "Where is order ABC-123?", answer: "It shipped Tuesday.", rating: "positive" },
    #     { id: "trace-2", prompt: "Cancel my order", answer: "I cannot help with that.", rating: "negative",
    #       comment: "It can cancel orders; it never tried." }
    #   ]
    #   report = ActiveAgent::Evals::Calibration.new(judge: judge, criteria: criteria, examples: examples).call
    #   report["agreement"]      # => 0.5
    #   report["disagreements"]  # => [{ "id" => "trace-2", "kind" => "lenient", ... }]
    #   report["suggestions"]    # => [{ "key" => "resolves_request", "prompt" => "...", ... }]
    #
    # The judge passes an answer by the pass rule: with `:mean`, when the mean
    # of its criterion scores reaches the pass threshold; with `:every`, when
    # every criterion's score does. Give the rule and threshold the runs being
    # checked use, or the report describes a judge those runs never apply. An
    # answer with a criterion the judge could not score is left unscored. A
    # disagreement is one of two kinds:
    #
    #   lenient  the judge passed an answer the person rated negative
    #   strict   the judge failed an answer the person rated positive
    #
    # Only `llm_judge` criteria are checked, since a rule criterion has no
    # wording to revise. With none, the judge scores whether the task was done
    # (Judge#score_task) and the report carries that single judgement under
    # TASK_KEY.
    class Calibration
      RATINGS = %w[positive negative].freeze
      # The key of the judgement made when no llm_judge criterion is given,
      # and of the criterion a suggestion proposes adding in that case.
      TASK_KEY = "human_agreement"
      # Disagreements quoted to the judge per criterion when it is asked for
      # a revision.
      SUGGESTION_EXAMPLES = 6
      PASS_RULES = %i[mean every].freeze

      # One answer a person rated.
      #
      # @!attribute id
      #   @return [String] the caller's handle for it, echoed in the report
      # @!attribute prompt
      #   @return [String] what the user asked
      # @!attribute answer
      #   @return [String] what the agent answered
      # @!attribute rating
      #   @return [String] the person's verdict: "positive" or "negative"
      # @!attribute comment
      #   @return [String, nil] why, in the person's words
      Example = Struct.new(:id, :prompt, :answer, :rating, :comment, keyword_init: true) do
        def self.from(value)
          return value if value.is_a?(self)

          attrs = value.to_h.stringify_keys
          new(id: attrs["id"].to_s, prompt: attrs["prompt"].to_s, answer: attrs["answer"].to_s,
              rating: attrs["rating"].to_s, comment: attrs["comment"].presence)
        end

        def positive?
          rating == "positive"
        end
      end

      # @param judge [Judge] the judge being checked
      # @param examples [Array<Example, Hash>] rated answers; a hash takes the Example attributes
      # @param criteria [Array<Hash>] the evaluation's criteria (`{ "key", "type", "config" }`)
      # @param notes [String, nil] context the judge reads when it scores the task
      # @param pass_threshold [Float] the score at or above which the judge passes an answer
      # @param pass_rule [Symbol] `:mean` or `:every` (see the class comment)
      # @raise [ArgumentError] when an example's rating is not one of RATINGS, or the rule not one of PASS_RULES
      def initialize(judge:, examples:, criteria: [], notes: nil, pass_threshold: PASS_THRESHOLD, pass_rule: :mean)
        raise ArgumentError, "pass_rule must be #{PASS_RULES.join(' or ')}" unless PASS_RULES.include?(pass_rule)

        @judge = judge
        @examples = examples.map { |example| Example.from(example) }
        @criteria = Array(criteria).map { |criterion| criterion.to_h.deep_stringify_keys }.select { |c| c["type"] == "llm_judge" }
        @notes = notes
        @pass_threshold = pass_threshold
        @pass_rule = pass_rule

        invalid = @examples.reject { |example| RATINGS.include?(example.rating) }
        raise ArgumentError, "every example needs a rating of #{RATINGS.join(' or ')}" if invalid.any?
      end

      # Scores every example and returns the report, a JSON-ready hash:
      #
      #   "judge"          the judge's label
      #   "pass_threshold" the threshold the judge's verdicts used
      #   "pass_rule"      "mean" or "every"
      #   "examples"       how many examples were given
      #   "scored"         how many the judge scored on every criterion
      #   "unscored"       the rest: the judge failed on one of their criteria,
      #                    or the answer was blank
      #   "agreement"      the share of scored examples judged as the person
      #                    rated them, 0.0..1.0, or nil when none was scored
      #   "matrix"         counts of "agreed_good", "agreed_bad", "lenient", "strict"
      #   "criteria"       per criterion: "key", "prompt", "scored" and
      #                    "agreement", the share of examples that criterion
      #                    alone passed or failed as the person rated them
      #   "disagreements"  per disagreeing example: "id", "kind", "rating",
      #                    "comment", "score" and "scores" by criterion key
      #   "suggestions"    with `suggest`, a proposed rewording per criterion
      #                    that sided with the judge in a disagreement: "key",
      #                    "current", "prompt", "rationale", "missing_evidence",
      #                    "disagreements", "cases" (how many of them the judge
      #                    was shown) and "new" when it is a criterion to add
      #
      # @param suggest [Boolean] whether to ask the judge for revised criteria
      def call(suggest: true)
        rows = @examples.map { |example| judge_example(example) }
        scored = rows.reject { |row| row[:score].nil? }
        disagreements = scored.reject { |row| row[:agrees] }

        report = {
          "judge" => @judge.label,
          "pass_threshold" => @pass_threshold,
          "pass_rule" => @pass_rule.to_s,
          "examples" => rows.size,
          "scored" => scored.size,
          "unscored" => rows.size - scored.size,
          "agreement" => rate(scored.count { |row| row[:agrees] }, scored.size),
          "matrix" => matrix(scored),
          "criteria" => checked.map { |criterion| criterion_summary(criterion, rows) },
          "disagreements" => disagreements.map { |row| disagreement(row) }
        }
        report["suggestions"] = suggestions(disagreements) if suggest
        report
      end

      private

      # The criteria the judge is checked on, or the task judgement alone.
      def checked
        @checked ||= @criteria.presence || [ { "key" => TASK_KEY, "task" => true } ]
      end

      def judge_example(example)
        scores = checked.to_h { |criterion| [ criterion["key"], score(criterion, example) ] }
        mean = Scorer.mean(scores) unless scores.value?(nil)
        passed = mean && passes?(scores, mean)
        { example: example, scores: scores, score: mean, passed: passed, agrees: !mean.nil? && passed == example.positive? }
      end

      def passes?(scores, mean)
        @pass_rule == :every ? scores.values.all? { |value| value >= @pass_threshold } : mean >= @pass_threshold
      end

      def score(criterion, example)
        if criterion["task"]
          @judge.score_task(scenario: Scenario.new(prompt: example.prompt, notes: @notes), answer: example.answer)
        else
          @judge.score_criterion(criterion: criterion, prompt: example.prompt, answer: example.answer)
        end
      end

      def matrix(scored)
        counts = { "agreed_good" => 0, "agreed_bad" => 0, "lenient" => 0, "strict" => 0 }
        scored.each { |row| counts[outcome(row)] += 1 }
        counts
      end

      def outcome(row)
        if row[:agrees]
          row[:example].positive? ? "agreed_good" : "agreed_bad"
        else
          row[:passed] ? "lenient" : "strict"
        end
      end

      def criterion_summary(criterion, rows)
        scored = rows.reject { |row| row[:scores][criterion["key"]].nil? }
        agreed = scored.count { |row| sides_with_person?(criterion, row) }
        { "key" => criterion["key"], "prompt" => guidance(criterion), "scored" => scored.size, "agreement" => rate(agreed, scored.size) }
      end

      def sides_with_person?(criterion, row)
        (row[:scores][criterion["key"]] >= @pass_threshold) == row[:example].positive?
      end

      def disagreement(row)
        example = row[:example]
        { "id" => example.id, "kind" => outcome(row), "rating" => example.rating, "comment" => example.comment,
          "score" => row[:score].round(3), "scores" => row[:scores].compact.transform_values { |value| value.round(3) } }
      end

      # A revision per criterion that sided with the judge in a disagreement.
      # A criterion that scored the answer as the person rated it was outvoted
      # by the others and is left alone.
      def suggestions(disagreements)
        checked.filter_map do |criterion|
          against = disagreements.select do |row|
            !row[:scores][criterion["key"]].nil? && !sides_with_person?(criterion, row)
          end
          next if against.empty?

          cases = both_kinds(against).map do |row|
            { prompt: row[:example].prompt, answer: row[:example].answer, rating: row[:example].rating,
              comment: row[:example].comment, score: row[:scores][criterion["key"]] }
          end
          revision = @judge.revise_criterion(criterion: criterion, disagreements: cases)
          next unless revision

          revision.merge("key" => criterion["key"], "current" => guidance(criterion), "disagreements" => against.size,
                         "cases" => cases.size, "new" => criterion["task"] == true).compact
        end
      end

      # Up to SUGGESTION_EXAMPLES rows, alternating lenient and strict, so a
      # revision is not pulled one way by whichever kind came first.
      def both_kinds(rows)
        lenient, strict = rows.partition { |row| row[:passed] }
        longer, shorter = [ lenient, strict ].sort_by { |kind| -kind.size }
        longer.zip(shorter).flatten.compact.first(SUGGESTION_EXAMPLES)
      end

      def guidance(criterion)
        criterion.dig("config", "prompt").presence unless criterion["task"]
      end

      def rate(count, total)
        total.zero? ? nil : (count.to_f / total).round(3)
      end
    end
  end
end
