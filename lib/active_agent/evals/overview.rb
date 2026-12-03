# frozen_string_literal: true

module ActiveAgent
  module Evals
    # The words of a run's Overview: the run read as a short report — one
    # sentence for the result, a paragraph for what ran, what was found,
    # what a pass needs and each verdict — rather than as a table of
    # figures. The HTML and Markdown reports lead with it (ReportOverview),
    # and the dashboard's run page opens on the same thing.
    #
    # The dashboard's actionagent/frontend/utils/runOverview.mjs is the
    # JavaScript copy of these rules. Both are held to one fixture,
    # actionagent/frontend/test/fixtures/run-overview-words.json, so a
    # wording changed here needs the same change there, and the fixture.
    #
    # Everything takes and returns plain values with string keys.
    module Overview
      # A fault as a finding's headline: what happened, in a sentence a
      # person who has never seen the fault taxonomy can read.
      FAULT_TITLES = {
        "run_error" => "The replay hit an error before the agent answered",
        "tool_error" => "A tool returned an error",
        "missing_capability" => "The agent has no way to do what was asked",
        "expected_tool_not_called" => "The agent skipped a tool it was expected to use",
        "ungrounded_answer" => "The agent answered without checking",
        "forbidden_content" => "The answer said something it should not",
        "missing_content" => "The answer left out something it needed to say",
        "low_quality" => "The answer was not good enough",
        "judge_unavailable" => "The judge could not score the answer"
      }.freeze

      # The same fault as a verdict pill: two or three words.
      FAULT_PILLS = {
        "run_error" => "error",
        "tool_error" => "tool error",
        "missing_capability" => "could not do it",
        "expected_tool_not_called" => "skipped a tool",
        "ungrounded_answer" => "did not check",
        "forbidden_content" => "said too much",
        "missing_content" => "left something out",
        "low_quality" => "low quality",
        "judge_unavailable" => "not judged"
      }.freeze

      INSTRUCTION_TITLE = "The judge suggests changing the instructions"
      DEFAULT_THRESHOLD = 0.7

      module_function

      def fault_title(fault)
        FAULT_TITLES[fault.to_s] || sentence_case(spaced(fault)).then { |text| text.empty? ? "Something went wrong" : text }
      end

      # "a", "a or b", "a, b or c".
      def join_words(words, conjunction = "or")
        words = words.map(&:to_s)
        return words.join if words.size <= 1

        "#{words[0..-2].join(', ')} #{conjunction} #{words.last}"
      end

      # "1 scenario", "3 scenarios".
      def plural(count, word)
        "#{count} #{word}#{'s' unless count == 1}"
      end

      # What a pass needs, as the parts of a sentence — `{ "text" => … }`
      # and `{ "code" => … }` — so a view can set tool names and quoted
      # text in mono. A scenario with no expectations of its own passes on
      # its score alone.
      def pass_needs(expectations, threshold: DEFAULT_THRESHOLD)
        expectations = (expectations || {}).to_h.transform_keys(&:to_s)
        clauses = [
          [ "a call to", list(expectations["tools"]), "or" ],
          [ "a reply that mentions", list(expectations["contains"]), "and" ],
          [ "no mention of", list(expectations["not_contains"]), "or" ]
        ].reject { |_lead, values, _conjunction| values.empty? }
        return [ { "text" => "A reply that scores #{Format.score(threshold)} or more" } ] if clauses.empty?

        parts = []
        clauses.each_with_index do |(lead, values, conjunction), at|
          last = at == clauses.size - 1
          lead = at.zero? ? sentence_case(lead) : "#{',' if clauses.size > 2}#{' and' if last} #{lead}"
          parts << { "text" => "#{lead} " }
          values.each_with_index do |value, index|
            parts << { "text" => index == values.size - 1 ? " #{conjunction} " : ", " } if index.positive?
            parts << { "code" => value }
          end
        end
        parts
      end

      def pass_needs_text(expectations, threshold: DEFAULT_THRESHOLD)
        pass_needs(expectations, threshold: threshold).map { |part| part["code"] || part["text"] }.join
      end

      # One result (`{ "status", "fault", "score" }`) as a verdict pill:
      # `{ "tone", "text", "title" }`. No result — the run did not cover
      # this scenario on this model — reads as a dash.
      def verdict_pill(result, running: false)
        if result.nil? || result["status"] == "pending"
          return running ? { "tone" => "muted", "text" => "waiting", "title" => "This replay has not finished yet" }
                         : { "tone" => "muted", "text" => "—", "title" => "Not part of this run" }
        end

        score = result["score"].nil? ? "" : " #{Format.score(result['score'])}"
        return { "tone" => "success", "text" => "pass#{score}", "title" => "Passed" } if result["status"] == "passed"

        fault = result["fault"].to_s
        fault = "run_error" if fault.empty? && result["status"] == "errored"
        label = FAULT_PILLS[fault] || spaced(fault)
        label = "failed" if label.empty?
        # A score only helps where the score is the reason.
        scored = fault == "low_quality" || fault.empty?
        {
          "tone" => %w[run_error judge_unavailable].include?(fault) ? "warning" : "error",
          "text" => "#{label}#{score if scored}",
          "title" => fault_title(fault)
        }
      end

      # The run in one line. +bars+ are `{ "short", "passed", "total" }`
      # per model; a bar with no counts is a model the run never reached.
      def headline(status:, bars: [], totals: {}, settled: 0, expected: 0)
        return "This run stopped before it finished" if status == "failed"
        return expected.to_i.positive? ? "Running — #{settled} of #{expected} replays in" : "Running…" unless status == "complete"

        counted = bars.reject { |bar| bar["passed"].nil? || bar["total"].nil? }
        if counted.size <= 1
          tally = counted.first || totals.to_h.transform_keys(&:to_s)
          passed = tally["passed"].to_i
          total = tally["total"].to_i
          return "Nothing was scored" if total.zero?

          return passed == total ? "All #{plural(total, 'scenario')} passed" : "#{passed} of #{plural(total, 'scenario')} passed"
        end

        best = counted.map { |bar| bar["passed"] }.max
        leaders = counted.select { |bar| bar["passed"] == best }
        total = leaders.first["total"]
        tally = best == total ? "all #{plural(total, 'scenario')}" : "#{best} of #{plural(total, 'scenario')}"
        if leaders.size == counted.size
          return "#{counted.size == 2 ? 'Both models' : "All #{counted.size} models"} passed #{tally}"
        end

        "#{join_words(leaders.map { |bar| bar['short'] }, 'and')} passed #{tally}"
      end

      # The paragraph under the headline: what ran, how long it took, what
      # it cost, and how it moved against the run before.
      def lede(status:, run_number: nil, agent_name: nil, scenario_count: 0, model_count: 0, judged_by: "rules",
               duration: nil, cost: nil, delta: nil, sandbox: nil)
        subject = run_number ? "Run ##{run_number}" : "This run"
        verb = { "complete" => "replayed", "failed" => "was asked to replay" }.fetch(status, "is replaying")
        through = agent_name ? " through @#{agent_name}" : ""
        against = model_count > 1 ? " against #{plural(model_count, 'model')}" : ""
        judge = judged_by == "rules" ? "scored by each scenario's own rules" : "judged by #{judged_by}"
        sentences = [ "#{subject} #{verb} #{plural(scenario_count, 'scenario')}#{through}#{against}#{", with #{sandbox}" if sandbox}, #{judge}." ]
        if status == "complete"
          facts = [ duration && "took #{duration}", cost && "cost #{cost}" ].compact
          sentences << "It #{facts.join(' and ')}." if facts.any?
          sentences << "#{sentence_case(delta)}." if delta && delta != "first run"
        end
        sentences.join(" ")
      end

      # The run's findings, from its fix items (Report#fix_items): one per
      # fault, the most frequent first, each with what happened (the first
      # matching result's summary), the fix, and where it showed up.
      # +results+ are `{ "scenario_key", "model", "fault", "summary" }`;
      # +columns+ the run's model labels.
      def findings(fix_items, results = [], columns = [])
        Array(fix_items).each_with_index.map do |item, index|
          item = item.to_h.transform_keys(&:to_s)
          instruction = item["kind"] == "instruction"
          keys = Array(item["scenario_keys"])
          matching = results.select { |result| result["fault"] == item["fault"] && keys.include?(result["scenario_key"]) }
          models = Array(item["models"]).presence || matching.map { |result| result["model"] }
          {
            "id" => "#{item['fault']}-#{index}",
            "tone" => instruction ? "info" : "error",
            "title" => instruction ? INSTRUCTION_TITLE : fault_title(item["fault"]),
            "happened" => instruction ? (item["quote"] ? "“#{item['quote']}”" : nil) : matching.first&.dig("summary"),
            "fix" => item["recommendation"].presence,
            "count" => item["count"] || keys.size,
            "scope" => [ plural(keys.size, "scenario"), models_phrase(models, columns) ].compact.join(" · "),
            "scenario_keys" => keys
          }
        end.sort_by.with_index { |finding, index| [ -finding["count"].to_i, index ] }
      end

      def models_phrase(models, columns)
        unique = models.uniq
        return nil if columns.size <= 1 || unique.empty?
        return columns.size == 2 ? "both models" : "every model" if unique.size >= columns.size

        join_words(unique.map { |label| label.to_s.split("/").last }, "and")
      end

      def list(value)
        Array(value).map(&:to_s).reject(&:empty?)
      end

      def spaced(fault)
        fault.to_s.tr("_", " ")
      end

      def sentence_case(text)
        text = text.to_s
        text.empty? ? text : text[0].upcase + text[1..]
      end
    end
  end
end
