# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsScenarioTest < ActiveSupport::TestCase
  Scenario = ActiveAgent::Evals::Scenario

  OLD_FORMAT = {
    "key" => "order_lookup", "prompt" => "Where is order ABC-123?",
    "expect" => { "tools" => [ "lookup_order" ], "contains" => [ "ABC-123" ], "not_contains" => [ "password" ] }
  }.freeze

  TOOL_ARGUMENTS = { "lookup_order" => { "number" => "ABC-123", "include" => { "includes" => "tracking" } } }.freeze

  def test_a_scenario_without_the_new_expectations_reads_and_serialises_as_before
    scenario = Scenario.from_hash(OLD_FORMAT)

    assert_equal [], scenario.forbidden_tools
    assert_equal({}, scenario.expected_tool_arguments)
    assert_equal({ "tools" => [ "lookup_order" ], "contains" => [ "ABC-123" ], "not_contains" => [ "password" ] }, scenario.expectations)
    assert_equal %i[key prompt expected_tools expected_patterns forbidden_patterns production_only], scenario.to_h.keys
  end

  def test_a_scenario_built_without_the_new_members_has_none
    scenario = Scenario.new(key: "s", prompt: "Hello?", expected_tools: [], expected_patterns: [], forbidden_patterns: [])

    assert_equal [], scenario.forbidden_tools
    assert_equal({}, scenario.expected_tool_arguments)
    assert_not_includes scenario.to_h.keys, :forbidden_tools
    assert_not_includes scenario.to_h.keys, :expected_tool_arguments
  end

  def test_forbidden_tools_and_tool_arguments_are_read_from_the_expectations
    scenario = Scenario.from_hash({ "key" => "s", "prompt" => "Hello?",
                                    "expect" => { not_tools: [ :cancel_order, "", "refund_order" ], tool_arguments: { lookup_order: { number: "ABC-123" } } } })

    assert_equal %w[cancel_order refund_order], scenario.forbidden_tools
    assert_equal({ "lookup_order" => { "number" => "ABC-123" } }, scenario.expected_tool_arguments)
    assert_equal [], scenario.expected_tools, "expecting a tool's arguments does not list it under tools"
  end

  def test_one_forbidden_tool_written_as_a_value_is_a_list_of_one
    assert_equal %w[cancel_order], Scenario.from_hash({ "prompt" => "Hello?", "expectations" => { "not_tools" => "cancel_order" } }).forbidden_tools
  end

  def test_the_new_expectations_are_read_from_the_top_level_as_the_old_ones_are
    scenario = Scenario.from_hash({ "key" => "s", "prompt" => "Hello?", "tools" => [ "lookup_order" ], "not_tools" => [ "cancel_order" ],
                                    "tool_arguments" => { "lookup_order" => { "number" => "ABC-123" } } })

    assert_equal %w[lookup_order], scenario.expected_tools
    assert_equal %w[cancel_order], scenario.forbidden_tools
    assert_equal({ "lookup_order" => { "number" => "ABC-123" } }, scenario.expected_tool_arguments)
  end

  def test_an_expectation_given_twice_with_different_values_is_refused
    %w[tools contains not_contains not_tools].each do |name|
      error = assert_raises(ArgumentError) do
        Scenario.from_hash({ "prompt" => "Hello?", name => [ "one" ], "expect" => { name => [ "other" ] } })
      end
      assert_equal "#{name} is given both beside the prompt and under expect, with different values; keep one", error.message
    end
    assert_raises(ArgumentError) do
      Scenario.from_hash({ "prompt" => "Hello?", "tool_arguments" => { "a" => { "q" => 1 } }, "expect" => { "tool_arguments" => { "b" => { "q" => 2 } } } })
    end
  end

  def test_an_expectation_given_twice_with_the_same_value_is_kept
    scenario = Scenario.from_hash({ "prompt" => "Hello?", "tools" => "lookup_order", "not_tools" => [ "cancel_order" ],
                                    "tool_arguments" => { lookup_order: { number: 1 } },
                                    "expect" => { "tools" => [ "lookup_order" ], "not_tools" => [ "cancel_order" ],
                                                  "tool_arguments" => { "lookup_order" => { "number" => 1 } } } })

    assert_equal %w[lookup_order], scenario.expected_tools
    assert_equal %w[cancel_order], scenario.forbidden_tools
    assert_equal({ "lookup_order" => { "number" => 1 } }, scenario.expected_tool_arguments)
  end

  def test_tool_arguments_that_are_empty_but_not_a_hash_raise
    [ [], false, 0 ].each do |value|
      assert_raises(ArgumentError, value.inspect) { Scenario.from_hash({ "prompt" => "Hello?", "expect" => { "tool_arguments" => value } }) }
    end
    [ nil, {}, "", " " ].each do |value|
      assert_equal({}, Scenario.from_hash({ "prompt" => "Hello?", "expect" => { "tool_arguments" => value } }).expected_tool_arguments)
    end
  end

  def test_top_level_tool_arguments_that_are_not_a_hash_per_tool_raise
    assert_raises(ArgumentError) { Scenario.from_hash({ "prompt" => "Hello?", "tool_arguments" => [ "lookup_order" ] }) }
  end

  def test_expectations_round_trip_through_from_hash
    scenario = Scenario.from_hash({ "key" => "s", "prompt" => "Hello?",
                                    "expect" => OLD_FORMAT["expect"].merge("not_tools" => [ "cancel_order" ], "tool_arguments" => TOOL_ARGUMENTS) })
    snapshot = scenario.to_h.merge(expectations: scenario.expectations)
    reread = Scenario.from_hash(snapshot)

    assert_equal %w[tools contains not_contains not_tools tool_arguments], scenario.expectations.keys
    assert_equal scenario.expectations, reread.expectations
    assert_equal scenario, reread
    assert_equal [ "cancel_order" ], scenario.to_h[:forbidden_tools]
    assert_equal TOOL_ARGUMENTS, scenario.to_h[:expected_tool_arguments]
  end

  def test_tool_arguments_that_are_not_a_hash_per_tool_raise
    [ [ "lookup_order" ], "lookup_order", { "lookup_order" => "ABC-123" }, { "lookup_order" => [ "ABC-123" ] }, { "" => { "a" => 1 } } ].each do |value|
      error = assert_raises(ArgumentError, value.inspect) do
        Scenario.from_hash({ "prompt" => "Hello?", "expect" => { "tool_arguments" => value } })
      end
      assert_match(/tool_arguments must map each tool name to a hash/, error.message)
    end
  end

  def test_tool_arguments_need_a_tool_name
    [ { "" => { "a" => 1 } }, { " " => { "a" => 1 } }, { nil => { "a" => 1 } } ].each do |value|
      assert_raises(ArgumentError, value.inspect) { Scenario.tool_arguments(value) }
    end
  end

  def test_tool_arguments_are_kept_with_string_keys_at_every_level
    arguments = Scenario.tool_arguments({ lookup_order: { filter: { status: :open, tags: [ { name: "vip" } ] } } })

    assert_equal({ "lookup_order" => { "filter" => { "status" => :open, "tags" => [ { "name" => "vip" } ] } } }, arguments)
  end

  def test_a_tool_expected_with_any_arguments_is_kept
    scenario = Scenario.from_hash({ "prompt" => "Hello?", "expect" => { "tool_arguments" => { "lookup_order" => {} } } })

    assert_equal({ "lookup_order" => {} }, scenario.expected_tool_arguments)
    assert_equal({ "tool_arguments" => { "lookup_order" => {} } }, scenario.expectations)
  end
end
