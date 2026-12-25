# frozen_string_literal: true

module ActiveAgent
  module Evals
    # Turns a pasted list of user messages into scenario attributes. Accepts the
    # shapes people actually paste:
    #
    #   - one message per line, with or without list markers (`-`, `*`, `1.`)
    #   - `# Heading` or `**Heading**` lines, which start a group; so does a
    #     short unmarked line ending in a colon (`Find records:`)
    #   - a message in backticks at the start of the line, followed by notes,
    #     as in a list copied from an issue:
    #     `` 3. `Show me all tickets with no assignee` — 12 in the sample data ``
    #   - trailing ` | tools: a, b | not_tools: c | contains: x | not_contains: y | key: k`
    #     options on a line, and ` | tool_arguments: {"a":{"id":5}}`, a JSON
    #     object on the line (a `|` inside it is written `\u007c`)
    #   - a JSON array of strings, or of objects with `prompt` (or `message`),
    #     `group`, `key`, `notes`, `tools`, `not_tools`, `contains`,
    #     `not_contains` and `tool_arguments`, or an `expect` object holding
    #     the expectations
    #   - a grouped Suite document in YAML or JSON, retaining its expectations,
    #     group names, stable keys, notes and production-only flags
    #
    # Every scenario gets a key unique within the paste, derived from its group
    # and position ("history_3"), unless the line names one. The result is an
    # array of string-keyed hashes; `Scenario.from_hash` builds the structs.
    #
    # Two options shape the generated keys, and leave named keys alone:
    #
    #   reserved_keys: keys already in use, such as the suite a paste is
    #                  merged into. A generated key skips them, ignoring
    #                  case, so a second paste's first "Orders" line becomes
    #                  `orders_3` after a suite holding `orders_1` and
    #                  `Orders_2`.
    #   key_prefix:    a namespace in front of every generated key:
    #                  `key_prefix: "Batch 2"` turns `orders_1` into
    #                  `batch_2_orders_1`. A prefix with no letters or
    #                  digits a key can use raises ParseError.
    class ScenarioParser
      class ParseError < ArgumentError; end

      LIST_MARKER = /\A\s*(?:[-*•]|\d+[.)])\s+/
      HEADING = /\A\s*#+\s+(.+?)\s*\z/
      BOLD_HEADING = /\A\s*\*\*(.+?)\*\*:?\s*(?:—.*)?\z/
      # Only a backticked span that opens the line is the prompt; a message
      # that merely mentions `some_tool` is kept whole.
      BACKTICK_PROMPT = /\A`([^`]+)`/
      OPTION_KEYS = %w[tools not_tools contains not_contains tool_arguments key group notes].freeze
      # The expectations that are lists of names or patterns.
      LIST_EXPECTATIONS = %w[tools not_tools contains not_contains].freeze
      MAX_KEY_PREFIX = 40

      def self.parse(text, include_production_only: true, reserved_keys: [], key_prefix: nil)
        new(text, reserved_keys: reserved_keys, key_prefix: key_prefix).parse(include_production_only: include_production_only)
      end

      # Parses and builds Scenario structs in one step.
      def self.scenarios(text, include_production_only: true, reserved_keys: [], key_prefix: nil)
        parse(text, include_production_only: include_production_only, reserved_keys: reserved_keys, key_prefix: key_prefix)
          .map { |attrs| Scenario.from_hash(attrs) }
      end

      def initialize(text, reserved_keys: [], key_prefix: nil)
        @text = text.to_s
        # Generated keys are lowercase, and a database whose collation
        # ignores case holds `Orders_1` and `orders_1` as one key.
        @reserved_keys = Array(reserved_keys).map { |key| key.to_s.downcase }.to_set
        @key_prefix = normalize_key_prefix(key_prefix)
      end

      # @return [Array<Hash>] scenario attributes with string keys
      def parse(include_production_only: true)
        stripped = @text.strip
        return [] if stripped.empty?

        scenarios = if json?(stripped)
          parse_json(stripped)
        elsif stripped.match?(/^(?:suite|groups):(?:\s|$)/)
          parse_suite_yaml(stripped)
        else
          parse_lines(stripped)
        end
        assigned = assign_keys(scenarios)
        include_production_only ? assigned : assigned.reject { |entry| entry["production_only"] }
      end

      private

      def normalize_key_prefix(value)
        return nil if value.blank?

        prefix = value.to_s.parameterize(separator: "_").first(MAX_KEY_PREFIX).sub(/_+\z/, "")
        raise ParseError, "key_prefix #{value.to_s.truncate(40).inspect} has no letters or digits a key can use" if prefix.empty?

        prefix
      end

      def json?(text)
        text.start_with?("[", "{")
      end

      def parse_json(text)
        parsed = JSON.parse(text)
        return parse_suite(parsed) if parsed.is_a?(Hash) && parsed.key?("groups")

        parsed = parsed["scenarios"] if parsed.is_a?(Hash) && parsed.key?("scenarios")
        parsed = [ parsed ] if parsed.is_a?(Hash)

        Array(parsed).filter_map do |entry|
          case entry
          when String then scenario(prompt: entry)
          when Hash then scenario_from_hash(entry)
          end
        end
      rescue JSON::ParserError
        parse_lines(text)
      end

      def parse_suite_yaml(text)
        document = YAML.safe_load(text, aliases: true)
        raise ParseError, "evaluation suite must contain a groups array" unless document.is_a?(Hash) && document["groups"].is_a?(Array)

        parse_suite(document)
      rescue Psych::Exception => e
        raise ParseError, "invalid evaluation suite YAML: #{e.message}"
      end

      def parse_suite(document)
        raise ParseError, "evaluation suite must contain a groups array" unless document["groups"].is_a?(Array)

        document["groups"].each do |group|
          unless group.is_a?(Hash) && (group["scenarios"].nil? || group["scenarios"].is_a?(Array))
            raise ParseError, "each evaluation group must contain a scenarios array"
          end
          Array(group["scenarios"]).each do |entry|
            unless entry.is_a?(Hash) && entry["prompt"].is_a?(String) && entry["prompt"].present?
              raise ParseError, "each evaluation scenario must contain a prompt"
            end
            expectations = entry["expectations"] || entry["expect"]
            if expectations && !expectations.is_a?(Hash)
              raise ParseError, "scenario expectations must be an object"
            end
            validate_tool_arguments(expectations["tool_arguments"]) if expectations
            validate_tool_arguments(entry["tool_arguments"])
            (LIST_EXPECTATIONS + %w[tool_arguments]).each { |field| declared(expectations.stringify_keys, entry, field) } if expectations
          end
        end

        suite_from(document).all_scenarios.map do |item|
          scenario(prompt: item.prompt, group: item.group, group_name: item.group_name, key: item.key,
                   notes: item.notes, expectations: item.expectations, production_only: item.production_only?)
        end
      end

      # Refuses an expectation declared beside the prompt and under `expect`
      # with different values, as Scenario.from_hash does.
      def declared(expectations, entry, field)
        Scenario.declared(expectations, entry, field)
      rescue ArgumentError => e
        raise ParseError, "scenario #{entry['key'].presence || entry['prompt'].to_s.truncate(40).inspect}: #{e.message}"
      end

      # Returns the tool arguments as a Scenario keeps them.
      def validate_tool_arguments(value)
        Scenario.tool_arguments(value)
      rescue ArgumentError => e
        raise ParseError, "scenario #{e.message}"
      end

      # The document as a Suite; a `criteria` block the Suite refuses is a
      # ParseError, as every other fault in a pasted document is.
      def suite_from(document)
        Suite.new([ document ])
      rescue ArgumentError => e
        raise ParseError, e.message
      end

      def scenario_from_hash(entry)
        entry = entry.stringify_keys
        prompt = entry["prompt"] || entry["message"] || entry["input"] || entry["question"]
        return nil if prompt.blank?

        expectations = (entry["expectations"] || entry["expect"] || {}).to_h.stringify_keys
        (LIST_EXPECTATIONS + %w[tool_arguments]).each { |field| declared(expectations, entry, field) }
        LIST_EXPECTATIONS.each do |field|
          expectations[field] = Array(entry[field]) if entry.key?(field) && !expectations.key?(field)
          # A nested expectation written as one value ({ contains: "30" })
          # is a list of one: the persisted scenario and the dashboard's
          # matrix read each field as an array.
          expectations[field] = Array(expectations[field]) if expectations.key?(field)
        end
        expectations["tool_arguments"] ||= entry["tool_arguments"] if entry.key?("tool_arguments")
        validate_tool_arguments(expectations["tool_arguments"])

        scenario(
          prompt: prompt,
          group: entry["group"],
          group_name: entry["group_name"],
          key: entry["key"],
          notes: entry["notes"],
          expectations: expectations,
          production_only: entry["production_only"] == true
        )
      end

      def parse_lines(text)
        group = nil
        scenarios = []

        text.each_line do |raw|
          line = raw.strip
          next if line.empty?

          if (heading = heading_for(line))
            group = heading
            next
          end

          scenarios << parse_line(line, group)
        end

        scenarios
      end

      def heading_for(line)
        return Regexp.last_match(1).strip if line =~ HEADING
        return strip_markup(Regexp.last_match(1)) if line =~ BOLD_HEADING
        return line.chomp(":").strip if colon_heading?(line)

        nil
      end

      # `Find records:` reads as a heading; a question, or a line carrying
      # `| options`, does not, however it ends.
      def colon_heading?(line)
        line.end_with?(":") && line.length <= 80 && !line.match?(LIST_MARKER) &&
          !line.include?("?") && !line.include?(" | ")
      end

      def parse_line(line, group)
        body = line.sub(LIST_MARKER, "")
        body, options = split_options(body)

        if (match = body.match(BACKTICK_PROMPT))
          prompt = match[1].strip
          notes = body.sub(match[0], "").sub(/\A\s*[—–-]\s*/, "").strip.presence
        else
          prompt = strip_markup(body)
          notes = nil
        end

        scenario(
          prompt: prompt,
          group: options["group"].presence || group,
          key: options["key"],
          notes: [ notes, options["notes"] ].compact.join(" ").presence,
          expectations: options.slice(*LIST_EXPECTATIONS).transform_values { |value| split_list(value) }
                               .merge("tool_arguments" => line_tool_arguments(options["tool_arguments"]))
        )
      end

      # The `tool_arguments` option of a line, a JSON object.
      def line_tool_arguments(value)
        return nil if value.blank?

        validate_tool_arguments(JSON.parse(value))
      rescue JSON::ParserError
        raise ParseError, "a line's tool_arguments must be a JSON object, with any | inside it written \\u007c: " \
                          "#{value.truncate(80).inspect}"
      end

      # `prompt | tools: a, b | contains: x` → [prompt, { "tools" => "a, b", ... }]
      def split_options(body)
        segments = body.split(/\s+\|\s+/)
        return [ body, {} ] if segments.size == 1

        options = {}
        rest = [ segments.shift ]
        segments.each do |segment|
          key, value = segment.split(":", 2)
          if value && OPTION_KEYS.include?(key.strip.downcase)
            options[key.strip.downcase] = value.strip
          else
            rest << segment
          end
        end

        [ rest.join(" | "), options ]
      end

      def split_list(value)
        value.to_s.split(/\s*[,;]\s*/).map(&:strip).reject(&:blank?)
      end

      def strip_markup(text)
        text.to_s.gsub(/\*\*|__|`/, "").strip
      end

      def scenario(prompt:, group: nil, group_name: nil, key: nil, notes: nil, expectations: {}, production_only: false)
        {
          "prompt" => prompt.to_s.strip,
          "group" => group.presence&.to_s&.strip,
          "group_name" => group_name.presence&.to_s&.strip,
          "key" => key.presence&.to_s&.strip,
          "notes" => notes.presence,
          "expectations" => (expectations || {}).reject { |_, value| value.blank? },
          "production_only" => production_only
        }
      end

      # A key named on a line is kept, even when it is reserved; a generated
      # one never collides with a named key anywhere in the paste or with a
      # reserved key; and a named key that repeats an earlier line's is
      # treated as missing, so no two scenarios share one.
      def assign_keys(scenarios)
        named = scenarios.filter_map { |s| s["key"].presence }.to_set
        taken = Set.new
        counters = Hash.new(0)

        scenarios.each_with_index do |scenario, index|
          scenario["position"] = index
          key = scenario["key"].presence
          key = nil if key && taken.include?(key)

          unless key
            base = [ @key_prefix, scenario["group"].to_s.parameterize(separator: "_").first(30).presence || "scenario" ].compact.join("_")
            loop do
              counters[base] += 1
              key = "#{base}_#{counters[base]}"
              break unless named.include?(key) || taken.include?(key) || @reserved_keys.include?(key)
            end
          end

          taken << key
          scenario["key"] = key
        end

        scenarios
      end
    end
  end
end
