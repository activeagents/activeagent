# frozen_string_literal: true

module ActiveAgent
  module Evals
    # One task an evaluation replays through the agent: the message a user
    # would send, the group of related tasks it belongs to, and what a passing
    # answer is expected to do.
    #
    # @!attribute key
    #   @return [String] stable within a suite ("history_3"), so results line up across runs
    # @!attribute group
    #   @return [String, nil] the group key ("history")
    # @!attribute group_name
    #   @return [String, nil] the group's display name ("History / audit")
    # @!attribute expected_tools
    #   @return [Array<String>] tool names a passing answer calls (any one of them)
    # @!attribute expected_patterns
    #   @return [Array<String>] substrings or patterns the answer must contain
    # @!attribute forbidden_patterns
    #   @return [Array<String>] substrings or patterns the answer must avoid
    # @!attribute forbidden_tools
    #   @return [Array<String>] tool names a passing answer never calls
    # @!attribute expected_tool_arguments
    #   @return [Hash{String => Hash}] tool name => what the arguments of a
    #     call to it must be (see ArgumentMatcher)
    # @!attribute production_only
    #   @return [Boolean] whether a local environment cannot answer with real data
    # @!attribute tags
    #   @return [Array<String>] labels a catalog files the scenario under ("billing")
    # @!attribute params
    #   @return [Hash] free-form parameters a replay may read; kept as written
    # @!attribute metadata
    #   @return [Hash, nil] opaque extension fields from a catalog document
    Scenario = Struct.new(:key, :group, :group_name, :prompt, :expected_tools, :expected_patterns,
                          :forbidden_patterns, :notes, :production_only, :position, :tags, :params, :metadata,
                          :forbidden_tools, :expected_tool_arguments,
                          keyword_init: true) do
      # Builds a scenario from a hash — ScenarioParser output, a suite entry, or
      # a persisted record's attributes. Expectations are read from an
      # `expectations`/`expect` sub-hash (`tools`, `contains`, `not_contains`,
      # `not_tools`, `tool_arguments`) or from those keys at the top level.
      # An expectation written in both places must say the same thing in each:
      # one that differs raises, because whichever were kept, the scenario
      # would not be checking what one of the two says.
      # Pass +metadata+ when extension fields have been separated from a
      # document; its literal `metadata` key may itself be an extension.
      def self.from_hash(attributes, group: nil, group_name: nil, metadata: nil)
        attrs = attributes.to_h.deep_stringify_keys
        expect = (attrs["expectations"] || attrs["expect"] || {}).to_h.stringify_keys
        metadata = attrs["metadata"] if metadata.nil? && attrs["metadata"].is_a?(Hash)

        new(
          key: attrs["key"].to_s,
          group: attrs["group"].presence || group,
          group_name: attrs["group_name"].presence || group_name,
          prompt: attrs.fetch("prompt").to_s.strip,
          expected_tools: list(declared(expect, attrs, "tools")),
          expected_patterns: list(declared(expect, attrs, "contains")),
          forbidden_patterns: list(declared(expect, attrs, "not_contains")),
          notes: attrs["notes"].presence,
          production_only: attrs["production_only"] == true,
          position: attrs["position"],
          tags: list(attrs["tags"]),
          params: (attrs["params"] || {}).to_h.deep_stringify_keys,
          metadata: (metadata || {}).to_h.deep_stringify_keys,
          forbidden_tools: list(declared(expect, attrs, "not_tools")),
          expected_tool_arguments: tool_arguments(declared(expect, attrs, "tool_arguments"))
        )
      end

      # The expectation `name` as the document declares it: under `expect`,
      # or beside the prompt. Declared in both with different values, it
      # raises.
      def self.declared(expect, attrs, name)
        nested = expect[name]
        beside = attrs[name]
        if expect.key?(name) && attrs.key?(name) && !same_declaration?(name, nested, beside)
          raise ArgumentError, "#{name} is given both beside the prompt and under expect, with different values; keep one"
        end

        expect.key?(name) ? nested : beside
      end

      def self.same_declaration?(name, nested, beside)
        return list(nested) == list(beside) unless name == "tool_arguments"

        [ nested, beside ].map { |value| value.is_a?(Hash) ? value.deep_stringify_keys : value }.uniq.one?
      end

      # `{ tool name => { argument name => expectation } }` with string keys.
      # Nothing, an empty hash and an empty string are no expectation.
      # Anything else raises: an expectation dropped without a word would
      # let a scenario pass that its author meant to fail.
      def self.tool_arguments(value)
        return {} if value.nil? || value == {} || (value.is_a?(String) && value.blank?)

        valid = value.is_a?(Hash) && value.all? { |tool, expected| tool.to_s.present? && expected.is_a?(Hash) }
        raise ArgumentError, "tool_arguments must map each tool name to a hash of argument expectations" unless valid

        value.to_h { |tool, expected| [ tool.to_s, expected.deep_stringify_keys ] }
      end

      def self.list(value)
        Array(value).map(&:to_s).reject(&:blank?)
      end

      def production_only?
        production_only == true
      end

      def expectations
        {
          "tools" => expected_tools,
          "contains" => expected_patterns,
          "not_contains" => forbidden_patterns,
          "not_tools" => forbidden_tools,
          "tool_arguments" => expected_tool_arguments
        }.reject { |_, value| value.blank? }
      end

      # A scenario built without them (`Scenario.new`) has none.
      def forbidden_tools
        self[:forbidden_tools] || []
      end

      def expected_tool_arguments
        self[:expected_tool_arguments] || {}
      end

      def to_h
        optional = %i[tags params metadata forbidden_tools expected_tool_arguments]
        super.compact.reject { |field, value| optional.include?(field) && value.blank? }
      end
    end

    Scenario::DOCUMENT_KEYS = %w[key prompt expect expectations tools contains not_contains not_tools tool_arguments
                                 notes tags params production_only position].freeze
  end
end
