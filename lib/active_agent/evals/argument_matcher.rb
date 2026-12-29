# frozen_string_literal: true

module ActiveAgent
  module Evals
    # Used to check the arguments of one tool call against what a scenario
    # expects of them (`expect.tool_arguments`). The expectation is data a
    # scenario's author typed in YAML or JSON, and nothing in it is evaluated
    # as code.
    #
    # An expectation is a hash of argument name => what that argument must be.
    # Arguments the expectation does not name may hold anything.
    #
    #   a string, number, boolean or null — the argument equals it. Numbers
    #     compare by value (3 equals 3.0), strings exactly, and null also
    #     matches an argument that was not sent.
    #   an array — the argument is that array, element for element, in order.
    #   a hash of argument names — the argument is a hash, checked the same
    #     way, so a nested argument is written as it is nested.
    #   a hash of operators — every operator in it holds:
    #
    #       equals:   the argument equals this value, whatever its shape
    #                 (the way to expect a hash that has a key named like an
    #                 operator)
    #       matches:  the argument, a string, number or boolean, contains
    #                 this text in any case, or matches it as a regex
    #                 (Scorer.matches_pattern?, with its timeout)
    #       present:  true — the argument was sent and is not empty;
    #                 false — it was not sent, or is null or empty
    #       min_size: the argument, an array, hash or string, has at least
    #                 this many elements
    #       max_size: it has at most this many
    #       includes: the argument is an array and at least one element
    #                 meets this expectation
    #
    # Below the tool's own expectation, a hash counts as operators when every
    # key in it is one; a hash with any other key is a nested argument. The
    # tool's own expectation is always argument names, so `{ present: true }`
    # there expects an argument named `present` to be true.
    #
    #   ArgumentMatcher.match?({ "status" => "open", "tags" => { "includes" => "urgent" } },
    #                          { "status" => "open", "tags" => %w[billing urgent], "page" => 1 })
    #   # => true
    module ArgumentMatcher
      OPERATORS = %w[equals matches present min_size max_size includes].freeze
      # How deep an expectation may nest. A deeper one does not match.
      MAX_DEPTH = 12

      # PatternBudget is the time the `matches` patterns checked against it
      # may take as regexes, in total. Once it is spent a pattern only counts
      # as a substring, as a pattern that timed out on its own does.
      class PatternBudget
        def initialize(seconds = Scorer::PATTERN_TIMEOUT)
          @remaining = seconds.to_f
        end

        def matches?(text, pattern)
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          Scorer.matches_pattern?(text, pattern, timeout: @remaining)
        ensure
          @remaining -= Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        end
      end

      module_function

      # Whether `arguments`, one tool call's arguments, meet `expected`.
      # Arguments recorded as a JSON string are parsed first; anything that
      # is not a hash by then is read as no arguments. The `matches` patterns
      # share `budget`; pass one budget to every check of the same replay.
      def match?(expected, arguments, budget: PatternBudget.new)
        arguments = arguments_hash(arguments)
        return same?(expected, arguments) unless expected.is_a?(Hash)

        named?(expected.transform_keys(&:to_s), arguments, 0, budget)
      end

      # Whether `arguments` would meet `expected` if a number or boolean and
      # the string that spells it were the same value ("5" for 5). Nothing is
      # scored this way: Diagnosis uses it to say that a miss is one of type
      # only.
      def match_ignoring_types?(expected, arguments, budget: PatternBudget.new)
        match?(untyped(expected), untyped(arguments_hash(arguments)), budget: budget)
      end

      # `value` with every number and boolean written as its string; a float
      # with no fraction is written as the integer, so 3.0 still equals 3.
      def untyped(value)
        case value
        when Hash then value.to_h { |key, item| [ key.to_s, OPERATORS.include?(key.to_s) && !%w[equals includes].include?(key.to_s) ? item : untyped(item) ] }
        when Array then value.map { |item| untyped(item) }
        when Float then value.finite? && value == value.to_i ? value.to_i.to_s : value.to_s
        when Integer, true, false then value.to_s
        when Symbol then value.to_s
        else value
        end
      end
      private_class_method :untyped

      def arguments_hash(arguments)
        arguments = JSON.parse(arguments) if arguments.is_a?(String)
        arguments.is_a?(Hash) ? arguments : {}
      rescue JSON::ParserError
        {}
      end
      private_class_method :arguments_hash

      def meets?(expected, actual, depth, budget)
        return false if depth > MAX_DEPTH
        return same?(expected, actual) unless expected.is_a?(Hash)

        expected = expected.transform_keys(&:to_s)
        if operators?(expected)
          expected.all? { |operator, operand| holds?(operator, operand, actual, depth, budget) }
        else
          named?(expected, actual, depth, budget)
        end
      end
      private_class_method :meets?

      # Whether `actual` is a hash holding what `expected` says of each
      # argument it names.
      def named?(expected, actual, depth, budget)
        return false unless actual.is_a?(Hash)

        actual = actual.transform_keys(&:to_s)
        expected.all? { |name, value| meets?(value, actual[name], depth + 1, budget) }
      end
      private_class_method :named?

      def operators?(expected)
        expected.any? && expected.keys.all? { |key| OPERATORS.include?(key) }
      end
      private_class_method :operators?

      def holds?(operator, operand, actual, depth, budget)
        case operator
        when "equals" then same?(operand, actual)
        when "matches" then text?(actual) && budget.matches?(actual.to_s, operand)
        when "present" then presence?(operand, actual)
        when "min_size" then sized?(actual) && operand.is_a?(Integer) && actual.size >= operand
        when "max_size" then sized?(actual) && operand.is_a?(Integer) && actual.size <= operand
        when "includes" then actual.is_a?(Array) && actual.any? { |element| meets?(operand, element, depth + 1, budget) }
        end
      end
      private_class_method :holds?

      def same?(expected, actual)
        plain(expected) == plain(actual)
      end
      private_class_method :same?

      # A value with string keys and no symbols, so an argument recorded
      # with symbols equals the same argument read from YAML.
      def plain(value)
        case value
        when Hash then value.to_h { |key, item| [ key.to_s, plain(item) ] }
        when Array then value.map { |item| plain(item) }
        when Symbol then value.to_s
        else value
        end
      end
      private_class_method :plain

      def text?(value)
        value.is_a?(String) || value.is_a?(Symbol) || value.is_a?(Numeric) || value == true || value == false
      end
      private_class_method :text?

      def sized?(value)
        value.is_a?(Array) || value.is_a?(Hash) || value.is_a?(String)
      end
      private_class_method :sized?

      # `false` is an argument that was sent, though Object#blank? calls it blank.
      def presence?(operand, actual)
        sent = actual == false || actual.present?
        return sent if operand == true
        return !sent if operand == false

        false
      end
      private_class_method :presence?
    end
  end
end
