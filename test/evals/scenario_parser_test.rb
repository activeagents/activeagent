# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsScenarioParserTest < ActiveSupport::TestCase
  SUPPORT_SUITE = File.expand_path("fixtures/support_suite.yml", __dir__)

  def test_yaml_suite_import_retains_catalog_metadata_and_expectations
    parsed = ActiveAgent::Evals::ScenarioParser.scenarios(File.read(SUPPORT_SUITE))

    assert_equal %w[order_lookup live_volume help_cancel], parsed.map(&:key)
    assert_equal %w[orders orders help], parsed.map(&:group)
    assert_equal [ "Order support", "Order support", "Product help" ], parsed.map(&:group_name)
    assert_equal [ "lookup_order" ], parsed.first.expected_tools
    assert_equal [ "ABC-123" ], parsed.first.expected_patterns
    assert_equal [ "password" ], parsed.first.forbidden_patterns
    assert_equal "Use the synthetic test order.", parsed.first.notes
    assert parsed.second.production_only?
    assert_not parsed.first.production_only?
  end

  def test_suite_import_can_exclude_production_scenarios_without_changing_remaining_keys
    parsed = ActiveAgent::Evals::ScenarioParser.parse(File.read(SUPPORT_SUITE), include_production_only: false)

    assert_equal %w[order_lookup help_cancel], parsed.map { |entry| entry["key"] }
    assert_equal [ 0, 2 ], parsed.map { |entry| entry["position"] }
  end

  def test_json_suite_has_the_same_import_contract_as_yaml
    yaml = File.read(SUPPORT_SUITE)
    json = YAML.safe_load(yaml).to_json

    assert_equal parse(yaml), parse(json)
    assert_equal %w[order_lookup help_cancel],
                 ActiveAgent::Evals::ScenarioParser.scenarios(json, include_production_only: false).map(&:key)
  end

  def test_json_scenario_attributes_preserve_group_name_and_production_selection
    text = [ { key: "live_1", prompt: "Count orders today.", group: "orders",
               group_name: "Order support", production_only: true } ].to_json

    assert_equal "Order support", parse(text).first["group_name"]
    assert parse(text).first["production_only"]
    assert_empty ActiveAgent::Evals::ScenarioParser.parse(text, include_production_only: false)
  end

  def test_broken_yaml_suites_raise_instead_of_becoming_line_scenarios
    [ "suite: support\ngroups: [", "suite: support\ngroups: wrong", "suite: support\ngroups: !ruby/object:Object {}",
      "groups:\n  - invalid", "groups:\n  - scenarios: wrong", "groups:\n  - scenarios: [invalid]",
      "groups:\n  - scenarios:\n      - prompt: Valid question\n        expect: wrong" ].each do |text|
      assert_raises(ArgumentError) { parse(text) }
    end
  end

  def test_a_suite_whose_criteria_the_suite_refuses_raises_a_parse_error
    groups = "groups: [{ key: orders, scenarios: [{ key: orders_1, prompt: Where is my order }] }]"

    assert_equal [ "orders_1" ], parse("suite: support\ncriteria: [{ key: short, type: min_length, config: { chars: 20 } }]\n#{groups}").map { |entry| entry["key"] }
    [ "criteria: [response_present]", "criteria: see the team notes", "criteria: { shared: { key: short } }" ].each do |criteria|
      error = assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError, criteria) { parse("suite: support\n#{criteria}\n#{groups}") }
      assert_match(/suite "support"/, error.message)
    end
    assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) do
      parse({ "suite" => "support", "criteria" => [ "response_present" ], "groups" => YAML.safe_load(groups)["groups"] }.to_json)
    end
  end

  def test_a_suite_whose_pass_block_the_suite_refuses_raises_a_parse_error
    groups = "groups: [{ key: orders, scenarios: [{ key: orders_1, prompt: Where is my order }] }]"

    assert_equal [ "orders_1" ], parse("suite: support\npass: { min_pass_rate: 0.8 }\n#{groups}").map { |entry| entry["key"] }
    error = assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) { parse("suite: support\npass: { retries: 2 }\n#{groups}") }
    assert_match(/"retries"/, error.message)
  end

  def parse(text)
    ActiveAgent::Evals::ScenarioParser.parse(text)
  end

  def test_one_message_per_line_keyed_by_position
    scenarios = parse("Where is my order?\nCancel my subscription\n")

    assert_equal [ "Where is my order?", "Cancel my subscription" ], scenarios.map { |s| s["prompt"] }
    assert_equal [ "scenario_1", "scenario_2" ], scenarios.map { |s| s["key"] }
    assert_equal [ 0, 1 ], scenarios.map { |s| s["position"] }
  end

  def test_headings_start_a_group_and_list_markers_are_stripped
    scenarios = parse(<<~TEXT)
      # Open tickets
      1. Which open tickets mention a refund?
      - Show me all tickets with no assignee

      **History / audit**
      * Who changed the shipping policy last week?
    TEXT

    assert_equal [ "Open tickets", "Open tickets", "History / audit" ], scenarios.map { |s| s["group"] }
    assert_equal [ "open_tickets_1", "open_tickets_2", "history_audit_1" ], scenarios.map { |s| s["key"] }
    assert_equal "Who changed the shipping policy last week?", scenarios.last["prompt"]
  end

  def test_a_backticked_message_keeps_the_rest_of_the_line_as_notes
    scenarios = parse("3. `Show me all tickets with no assignee` — ✏️ reworded: 12 of 40 sample tickets have no assignee")

    assert_equal "Show me all tickets with no assignee", scenarios.first["prompt"]
    assert_match(/reworded/, scenarios.first["notes"])
  end

  def test_inline_options_declare_expectations_keys_and_groups
    scenarios = parse("Why is this article missing from the help center? | tools: article_status, search_index_status | contains: index | key: vis_1 | group: Help center")

    scenario = scenarios.first
    assert_equal "Why is this article missing from the help center?", scenario["prompt"]
    assert_equal "vis_1", scenario["key"]
    assert_equal "Help center", scenario["group"]
    assert_equal %w[article_status search_index_status], scenario["expectations"]["tools"]
    assert_equal [ "index" ], scenario["expectations"]["contains"]
  end

  def test_a_json_array_of_strings_or_objects_is_accepted
    scenarios = parse(<<~JSON)
      [
        "Plain question",
        {"prompt": "Who closed the ticket?", "group": "History", "tools": ["find_tickets"], "not_contains": ["I cannot"]}
      ]
    JSON

    assert_equal "Plain question", scenarios.first["prompt"]
    assert_equal "History", scenarios.last["group"]
    assert_equal [ "find_tickets" ], scenarios.last["expectations"]["tools"]
    assert_equal [ "I cannot" ], scenarios.last["expectations"]["not_contains"]
  end

  def test_explicit_keys_are_kept_and_generated_keys_never_collide_with_them
    scenarios = parse("# A\nfirst | key: a_1\nsecond")

    assert_equal [ "a_1", "a_2" ], scenarios.map { |s| s["key"] }
  end

  def test_generated_keys_skip_reserved_keys_and_named_ones_are_kept
    text = "# Orders\nWhere is my order?\nWhich orders shipped late? | key: orders_2\nCancel my last order"

    scenarios = ActiveAgent::Evals::ScenarioParser.parse(text, reserved_keys: %w[orders_1 orders_2 orders_3])

    assert_equal %w[orders_4 orders_2 orders_5], scenarios.map { |s| s["key"] }
    assert_equal [ 0, 1, 2 ], scenarios.map { |s| s["position"] }, "position still numbers the paste"
  end

  def test_the_same_keyless_paste_twice_gets_distinct_keys_when_the_first_is_reserved
    text = "# Orders\nWhere is my order?\nCancel my last order"
    first = ActiveAgent::Evals::ScenarioParser.parse(text)

    second = ActiveAgent::Evals::ScenarioParser.parse(text, reserved_keys: first.map { |s| s["key"] })

    assert_equal %w[orders_1 orders_2], first.map { |s| s["key"] }
    assert_equal %w[orders_3 orders_4], second.map { |s| s["key"] }
  end

  def test_a_key_prefix_namespaces_generated_keys_only
    scenarios = ActiveAgent::Evals::ScenarioParser.parse(
      "# Orders\nWhere is my order?\nWhich orders shipped late? | key: late_orders\nCancel my last order",
      key_prefix: "Batch 2!"
    )

    assert_equal %w[batch_2_orders_1 late_orders batch_2_orders_2], scenarios.map { |s| s["key"] }
    assert_equal "batch_2_scenario_1", ActiveAgent::Evals::ScenarioParser.parse("Anything?", key_prefix: "batch 2").first["key"]
    assert_equal "scenario_1", ActiveAgent::Evals::ScenarioParser.parse("Anything?", key_prefix: "  ").first["key"]
  end

  def test_reserved_keys_are_compared_ignoring_case
    scenarios = ActiveAgent::Evals::ScenarioParser.parse("# Orders\nWhere is my order?", reserved_keys: %w[Orders_1 ORDERS_2])

    assert_equal [ "orders_3" ], scenarios.map { |s| s["key"] }
  end

  def test_a_key_prefix_cut_to_its_limit_leaves_no_trailing_underscore
    scenarios = ActiveAgent::Evals::ScenarioParser.parse("# Orders\nWhere is my order?", key_prefix: ("a" * 39) + " b")

    assert_equal [ "#{'a' * 39}_orders_1" ], scenarios.map { |s| s["key"] }
  end

  def test_a_key_prefix_with_nothing_a_key_can_use_raises
    error = assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) do
      ActiveAgent::Evals::ScenarioParser.parse("Anything?", key_prefix: "日本")
    end

    assert_match(/key_prefix "日本"/, error.message)
  end

  def test_scenarios_passes_the_key_options_through
    scenarios = ActiveAgent::Evals::ScenarioParser.scenarios("Anything?", reserved_keys: [ "x_scenario_1" ], key_prefix: "x")

    assert_equal [ "x_scenario_2" ], scenarios.map(&:key)
  end

  def test_a_named_key_that_repeats_an_earlier_line_is_reassigned
    scenarios = parse("# A\nfirst | key: a_1\nsecond | key: a_1\nthird")

    assert_equal %w[a_1 a_2 a_3], scenarios.map { |s| s["key"] }
  end

  def test_a_short_line_ending_in_a_colon_starts_a_group_unless_it_is_a_question_or_carries_options
    scenarios = parse("Find tickets:\nWhich tickets have no assignee?\nWho changed it? | notes:")

    assert_equal [ "Which tickets have no assignee?", "Who changed it?" ], scenarios.map { |s| s["prompt"] }
    assert_equal [ "Find tickets", "Find tickets" ], scenarios.map { |s| s["group"] }
    assert_nil scenarios.last["notes"]
  end

  def test_a_hash_that_opens_a_message_is_not_a_heading
    scenarios = parse("#1 priority: who changed the shipping policy?\n# History\nWho changed it?")

    assert_equal [ "#1 priority: who changed the shipping policy?", "Who changed it?" ], scenarios.map { |s| s["prompt"] }
    assert_equal [ nil, "History" ], scenarios.map { |s| s["group"] }
  end

  def test_inline_code_in_a_message_is_kept_as_part_of_the_prompt
    scenarios = parse("What does `count_tickets` return for the billing queue?\n`Show me all tickets` — 12 in the sample data")

    assert_equal "What does count_tickets return for the billing queue?", scenarios.first["prompt"]
    assert_nil scenarios.first["notes"]
    assert_equal "Show me all tickets", scenarios.last["prompt"]
    assert_equal "12 in the sample data", scenarios.last["notes"]
  end

  def test_a_single_json_object_and_an_expect_sub_hash_are_accepted
    scenarios = parse('{"prompt": "Where is my order?", "expect": {"tools": ["lookup_order"]}}')

    assert_equal [ "Where is my order?" ], scenarios.map { |s| s["prompt"] }
    assert_equal [ "lookup_order" ], scenarios.first["expectations"]["tools"]
  end

  def test_blank_input_parses_to_nothing
    assert_equal [], parse("  \n\n")
  end

  def test_scenarios_builds_structs
    scenario = ActiveAgent::Evals::ScenarioParser.scenarios("# History\nWho? | tools: history").first

    assert_kind_of ActiveAgent::Evals::Scenario, scenario
    assert_equal "history_1", scenario.key
    assert_equal [ "history" ], scenario.expected_tools
    assert_equal({ "tools" => [ "history" ] }, scenario.expectations)
  end

  def test_a_nested_expectation_written_as_one_value_is_a_list_of_one
    parsed = ActiveAgent::Evals::ScenarioParser.parse([ { key: "refund", prompt: "Can I get a refund?", expectations: { contains: "30", not_contains: "yes, we price" } } ].to_json)

    assert_equal 1, parsed.size
    assert_equal({ "contains" => [ "30" ], "not_contains" => [ "yes, we price" ] }, parsed.first["expectations"])
    assert_equal [ "30" ], ActiveAgent::Evals::ScenarioParser.scenarios([ { prompt: "Can I get a refund?", expect: { contains: "30" } } ].to_json).first.expected_patterns
  end

  # --- forbidden tools and tool arguments ---------------------------------------

  TOOL_SUITE = <<~YAML
    suite: support
    groups:
      - key: orders
        name: Order support
        scenarios:
          - key: order_lookup
            prompt: Where is order ABC-123?
            expect:
              tools: [lookup_order]
              not_tools: [cancel_order, refund_order]
              tool_arguments:
                lookup_order:
                  number: ABC-123
                  include: { includes: tracking }
          - key: greeting
            prompt: Hello!
            expect:
              not_tools: lookup_order
  YAML

  def test_a_suite_document_keeps_forbidden_tools_and_tool_arguments
    lookup, greeting = ActiveAgent::Evals::ScenarioParser.scenarios(TOOL_SUITE)

    assert_equal %w[lookup_order], lookup.expected_tools
    assert_equal %w[cancel_order refund_order], lookup.forbidden_tools
    assert_equal({ "lookup_order" => { "number" => "ABC-123", "include" => { "includes" => "tracking" } } }, lookup.expected_tool_arguments)
    assert_equal %w[lookup_order], greeting.forbidden_tools
    assert_equal({ "not_tools" => [ "lookup_order" ] }, greeting.expectations)
  end

  def test_a_json_suite_reads_the_same_as_the_yaml
    from_yaml = ActiveAgent::Evals::ScenarioParser.parse(TOOL_SUITE)
    from_json = ActiveAgent::Evals::ScenarioParser.parse(YAML.safe_load(TOOL_SUITE).to_json)

    assert_equal from_yaml, from_json
  end

  def test_a_line_takes_a_not_tools_option
    scenario = ActiveAgent::Evals::ScenarioParser.scenarios("Hello! | not_tools: lookup_order, cancel_order | tools: greet").first

    assert_equal "Hello!", scenario.prompt
    assert_equal %w[lookup_order cancel_order], scenario.forbidden_tools
    assert_equal %w[greet], scenario.expected_tools
  end

  def test_json_objects_take_the_new_expectations_at_the_top_level_or_under_expect
    parsed = parse([
      { prompt: "Hello!", not_tools: "lookup_order", tool_arguments: { greet: { name: "Sam" } } },
      { prompt: "Where is order ABC-123?", expect: { not_tools: [ "cancel_order" ], tool_arguments: { lookup_order: { number: "ABC-123" } } } }
    ].to_json)

    assert_equal({ "not_tools" => [ "lookup_order" ], "tool_arguments" => { "greet" => { "name" => "Sam" } } }, parsed.first["expectations"])
    assert_equal({ "not_tools" => [ "cancel_order" ], "tool_arguments" => { "lookup_order" => { "number" => "ABC-123" } } }, parsed.last["expectations"])
  end

  def test_a_suite_scenario_takes_the_new_expectations_beside_its_tools
    suite = <<~YAML
      suite: support
      groups:
        - key: orders
          scenarios:
            - key: one
              prompt: Where is order ABC-123?
              tools: [lookup_order]
              not_tools: [cancel_order]
              tool_arguments:
                lookup_order: { number: ABC-123 }
    YAML
    expected = { "tools" => [ "lookup_order" ], "not_tools" => [ "cancel_order" ], "tool_arguments" => { "lookup_order" => { "number" => "ABC-123" } } }

    assert_equal expected, ActiveAgent::Evals::ScenarioParser.parse(suite).sole["expectations"]
    assert_equal expected, ActiveAgent::Evals::ScenarioParser.parse(YAML.safe_load(suite).to_json).sole["expectations"]
    assert_equal({}, ActiveAgent::Evals::Suite.new([ YAML.safe_load(suite) ]).all_scenarios.sole.metadata)
  end

  def test_top_level_tool_arguments_that_are_not_an_object_per_tool_are_a_parse_error
    suite = "suite: s\ngroups:\n  - key: g\n    scenarios:\n      - prompt: Hello?\n        tool_arguments: [lookup_order]\n"

    assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) { ActiveAgent::Evals::ScenarioParser.parse(suite) }
    assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) { parse([ { prompt: "Hello?", tool_arguments: [ "lookup_order" ] } ].to_json) }
  end

  def test_a_line_takes_tool_arguments_as_a_json_object
    line = 'Where is order ABC-123? | tools: lookup_order | tool_arguments: {"lookup_order":{"number":"ABC-123","note":"a \\u007c b"}} | key: k1'
    parsed = ActiveAgent::Evals::ScenarioParser.parse(line).sole

    assert_equal "Where is order ABC-123?", parsed["prompt"]
    assert_equal "k1", parsed["key"]
    assert_equal({ "tools" => [ "lookup_order" ], "tool_arguments" => { "lookup_order" => { "number" => "ABC-123", "note" => "a | b" } } },
                 parsed["expectations"])
  end

  def test_a_line_whose_tool_arguments_cannot_be_read_is_a_parse_error
    [ "{not json", '["lookup_order"]', '{"lookup_order":"ABC-123"}' ].each do |value|
      assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError, value) do
        ActiveAgent::Evals::ScenarioParser.parse("Where is order ABC-123? | tool_arguments: #{value}")
      end
    end
  end

  def test_tool_arguments_that_are_not_an_object_per_tool_are_a_parse_error
    [ "[lookup_order]", "lookup_order", "{ lookup_order: ABC-123 }", "{ lookup_order: [ABC-123] }" ].each do |value|
      suite = "suite: s\ngroups:\n  - key: g\n    scenarios:\n      - prompt: Hello?\n        expect:\n          tool_arguments: #{value}\n"
      error = assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError, value) { ActiveAgent::Evals::ScenarioParser.parse(suite) }
      assert_match(/tool_arguments must map each tool name to a hash/, error.message)

      object = { prompt: "Hello?", expect: { tool_arguments: YAML.safe_load(value) } }.to_json
      assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError, value) { ActiveAgent::Evals::ScenarioParser.parse(object) }
    end
  end

  def test_a_document_without_the_new_keys_parses_to_the_hashes_it_always_did
    parsed = ActiveAgent::Evals::ScenarioParser.parse(File.read(SUPPORT_SUITE))

    assert_equal [ %w[tools contains not_contains], %w[tools], [] ], parsed.map { |entry| entry["expectations"].keys }
    assert_equal %w[prompt group group_name key notes expectations production_only position], parsed.first.keys
  end

  test "an expectation given twice is refused when it differs, in a list of objects and in a suite alike" do
    doubled = { "key" => "k1", "prompt" => "Hello?", "not_tools" => [ "cancel_order" ], "expect" => { "not_tools" => [ "refund_order" ] } }

    error = assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) { ActiveAgent::Evals::ScenarioParser.parse([ doubled ].to_json) }
    assert_equal "scenario k1: not_tools is given both beside the prompt and under expect, with different values; keep one", error.message
    assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) do
      ActiveAgent::Evals::ScenarioParser.parse({ "groups" => [ { "key" => "g", "scenarios" => [ doubled ] } ] }.to_yaml)
    end
    assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) do
      ActiveAgent::Evals::ScenarioParser.parse([ doubled.merge("tools" => "a", "expect" => { "tools" => [ "b" ] }) ].to_json)
    end

    same = doubled.merge("expect" => { "not_tools" => "cancel_order" })
    assert_equal({ "not_tools" => [ "cancel_order" ] }, ActiveAgent::Evals::ScenarioParser.parse([ same ].to_json).first["expectations"])
  end

  test "a line whose tool_arguments were cut at a | says how to write one" do
    error = assert_raises(ActiveAgent::Evals::ScenarioParser::ParseError) do
      ActiveAgent::Evals::ScenarioParser.parse('Where is it? | tool_arguments: {"a":{"q":"x | y"}} | key: k2')
    end
    assert_includes error.message, 'with any | inside it written \\u007c'
  end
end
