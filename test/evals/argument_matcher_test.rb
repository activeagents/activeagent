# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsArgumentMatcherTest < ActiveSupport::TestCase
  Matcher = ActiveAgent::Evals::ArgumentMatcher

  def match?(expected, arguments)
    Matcher.match?(expected, arguments)
  end

  def test_a_plain_value_is_matched_exactly_and_other_arguments_are_ignored
    sent = { "status" => "open", "limit" => 10, "archived" => false, "page" => 2 }

    assert match?({ "status" => "open" }, sent)
    assert match?({ "status" => "open", "limit" => 10, "archived" => false }, sent)
    assert_not match?({ "status" => "Open" }, sent), "a string is compared exactly"
    assert_not match?({ "status" => "closed" }, sent)
    assert_not match?({ "limit" => "10" }, sent), "the text 10 is not the number 10"
    assert match?({ "limit" => 10.0 }, sent), "numbers compare by value"
  end

  def test_null_matches_an_argument_that_was_not_sent
    assert match?({ "cursor" => nil }, { "status" => "open" })
    assert match?({ "cursor" => nil }, { "cursor" => nil })
    assert_not match?({ "cursor" => nil }, { "cursor" => "abc" })
  end

  def test_an_empty_expectation_is_met_by_any_arguments
    assert match?({}, { "status" => "open" })
    assert match?({}, nil)
  end

  def test_symbol_keys_and_values_equal_their_strings
    assert match?({ status: :open, filter: { team: "billing" } }, { "status" => "open", "filter" => { "team" => "billing" } })
    assert match?({ "status" => "open" }, { status: :open })
  end

  def test_arguments_recorded_as_json_text_are_parsed
    assert match?({ "status" => "open" }, '{"status":"open"}')
    assert_not match?({ "status" => "open" }, "{not json")
    assert_not match?({ "status" => "open" }, "open")
  end

  def test_a_nested_hash_is_matched_key_by_key
    sent = { "filter" => { "status" => "open", "assignee" => { "id" => 7, "name" => "Alice" } } }

    assert match?({ "filter" => { "status" => "open" } }, sent)
    assert match?({ "filter" => { "assignee" => { "id" => 7 } } }, sent)
    assert_not match?({ "filter" => { "assignee" => { "id" => 8 } } }, sent)
    assert_not match?({ "filter" => { "status" => { "code" => "open" } } }, sent), "a hash is expected where a string was sent"
  end

  def test_an_array_is_matched_whole_and_in_order
    sent = { "ids" => [ 1, 2, 3 ] }

    assert match?({ "ids" => [ 1, 2, 3 ] }, sent)
    assert_not match?({ "ids" => [ 3, 2, 1 ] }, sent)
    assert_not match?({ "ids" => [ 1, 2 ] }, sent)
  end

  def test_matches_reads_a_substring_in_any_case_or_a_regex
    sent = { "query" => "Refund for order ABC-123", "limit" => 25, "urgent" => true }

    assert match?({ "query" => { "matches" => "refund" } }, sent)
    assert match?({ "query" => { "matches" => "ABC-\\d{3}$" } }, sent)
    assert_not match?({ "query" => { "matches" => "^order" } }, sent)
    assert match?({ "limit" => { "matches" => "^25$" } }, sent), "a number is read as its text"
    assert match?({ "urgent" => { "matches" => "true" } }, sent)
  end

  def test_matches_never_holds_for_a_hash_an_array_or_a_missing_argument
    sent = { "filter" => { "status" => "open" }, "tags" => %w[open] }

    assert_not match?({ "filter" => { "matches" => "open" } }, sent)
    assert_not match?({ "tags" => { "matches" => "open" } }, sent)
    assert_not match?({ "query" => { "matches" => "open" } }, sent)
    assert_not match?({ "query" => { "matches" => "" } }, { "query" => "open" }), "an empty pattern matches nothing"
  end

  def test_an_invalid_regex_only_counts_as_a_substring
    assert match?({ "query" => { "matches" => "a(b" } }, { "query" => "xa(by" })
    assert_not match?({ "query" => { "matches" => "a(b" } }, { "query" => "ab" })
  end

  def test_a_pattern_that_runs_past_the_timeout_does_not_match
    slow = { "query" => { "matches" => "^(a+)+$" } }

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_not match?(slow, { "query" => "#{'a' * 40}!" })
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, ActiveAgent::Evals::Scorer::PATTERN_TIMEOUT + 2
  end

  def test_present_tells_a_sent_argument_from_a_missing_or_empty_one
    sent = { "date" => "2026-01-05", "notify" => false, "note" => "", "tags" => [], "count" => 0 }

    assert match?({ "date" => { "present" => true } }, sent)
    assert match?({ "notify" => { "present" => true } }, sent), "false was sent"
    assert match?({ "count" => { "present" => true } }, sent)
    assert_not match?({ "note" => { "present" => true } }, sent)
    assert_not match?({ "tags" => { "present" => true } }, sent)
    assert_not match?({ "time" => { "present" => true } }, sent)
    assert match?({ "time" => { "present" => false } }, sent)
    assert match?({ "note" => { "present" => false } }, sent)
    assert_not match?({ "date" => { "present" => false } }, sent)
    assert_not match?({ "date" => { "present" => "yes" } }, sent), "present takes true or false"
  end

  def test_sizes_bound_an_array_a_hash_or_a_string
    sent = { "ids" => [ 1, 2, 3 ], "name" => "Al", "filter" => { "a" => 1 }, "limit" => 3 }

    assert match?({ "ids" => { "min_size" => 1 } }, sent)
    assert match?({ "ids" => { "min_size" => 3, "max_size" => 3 } }, sent)
    assert_not match?({ "ids" => { "min_size" => 4 } }, sent)
    assert_not match?({ "ids" => { "max_size" => 2 } }, sent)
    assert match?({ "name" => { "max_size" => 2 } }, sent)
    assert match?({ "filter" => { "min_size" => 1 } }, sent)
    assert_not match?({ "limit" => { "min_size" => 1 } }, sent), "a number has no size"
    assert_not match?({ "missing" => { "max_size" => 5 } }, sent)
    assert_not match?({ "ids" => { "min_size" => "1" } }, sent), "a size is a whole number"
  end

  def test_includes_holds_when_some_element_meets_the_expectation
    sent = { "tags" => %w[billing urgent], "items" => [ { "sku" => "A-1", "qty" => 2 }, { "sku" => "B-7", "qty" => 1 } ] }

    assert match?({ "tags" => { "includes" => "urgent" } }, sent)
    assert_not match?({ "tags" => { "includes" => "Urgent" } }, sent)
    assert match?({ "tags" => { "includes" => { "matches" => "^bill" } } }, sent)
    assert match?({ "items" => { "includes" => { "sku" => "B-7", "qty" => 1 } } }, sent)
    assert_not match?({ "items" => { "includes" => { "sku" => "B-7", "qty" => 2 } } }, sent)
    assert match?({ "items" => { "includes" => { "sku" => { "matches" => "^A-" } }, "min_size" => 2 } }, sent), "every operator in the hash holds"
    assert_not match?({ "items" => { "includes" => { "sku" => "A-1" }, "min_size" => 3 } }, sent)
    assert_not match?({ "tags" => { "includes" => "urgent" } }, { "tags" => "urgent" }), "includes reads an array"
  end

  def test_equals_expects_a_value_whatever_its_shape
    sent = { "filter" => { "matches" => "x" }, "ids" => [ 1, 2 ] }

    assert match?({ "filter" => { "equals" => { "matches" => "x" } } }, sent), "a hash keyed like an operator is expected with equals"
    assert_not match?({ "filter" => { "equals" => { "matches" => "y" } } }, sent)
    assert match?({ "ids" => { "equals" => [ 1, 2 ] } }, sent)
  end

  def test_a_hash_with_any_other_key_is_a_nested_argument
    sent = { "filter" => { "matches" => "x", "status" => "open" } }

    assert match?({ "filter" => { "matches" => "x", "status" => "open" } }, sent)
    assert_not match?({ "filter" => { "matches" => "X", "status" => "open" } }, sent), "matches is an argument name here, compared exactly"
  end

  def test_an_expectation_nested_past_the_limit_does_not_match
    deep = ->(leaf, levels) { levels.times.reduce(leaf) { |inner, _| { "a" => inner } } }
    within = ActiveAgent::Evals::ArgumentMatcher::MAX_DEPTH

    assert_equal 12, within
    assert match?(deep.call(1, within), deep.call(1, within))
    assert_not match?(deep.call(1, within + 1), deep.call(1, within + 1)), "one level past the limit"
    assert_not match?(deep.call(1, within + 2), deep.call(1, within + 2))
  end

  def test_the_tools_own_expectation_is_always_argument_names
    assert match?({ "matches" => "invoice" }, { "matches" => "invoice" }), "an argument named matches, compared exactly"
    assert_not match?({ "matches" => "invoice" }, { "matches" => "the invoice" })
    assert match?({ "includes" => "tracking" }, { "includes" => "tracking" })
    assert match?({ "equals" => 5 }, { "equals" => 5, "other" => 1 })
    assert_not match?({ "present" => true }, { "channel" => "email" }), "the argument named present was not sent"
    assert match?({ "present" => true }, { "present" => true })
    assert_not match?({ "min_size" => 1 }, { "q" => "x" })
    assert match?({ "min_size" => 1, "max_size" => 9 }, { "min_size" => 1, "max_size" => 9.0 })
  end

  def test_an_operator_applies_to_an_argument_named_like_an_operator
    assert match?({ "matches" => { "matches" => "^inv" } }, { "matches" => "invoice" })
    assert match?({ "present" => { "present" => false } }, { "channel" => "email" })
  end

  def test_the_patterns_of_one_budget_share_a_single_timeout
    slow = { "ids" => { "includes" => { "matches" => "(a+)+\\1$" } } }
    sent = { "ids" => [ "#{'a' * 40}!" ] * 4 }
    budget = ActiveAgent::Evals::ArgumentMatcher::PatternBudget.new
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    assert_not Matcher.match?(slow, sent, budget: budget)
    assert_not Matcher.match?(slow, sent, budget: budget)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2.5, "eight elements, one timeout"
  end

  def test_a_spent_budget_still_matches_a_substring
    budget = ActiveAgent::Evals::ArgumentMatcher::PatternBudget.new(0)

    assert Matcher.match?({ "q" => { "matches" => "REFUND" } }, { "q" => "a refund" }, budget: budget)
    assert_not Matcher.match?({ "q" => { "matches" => "^a" } }, { "q" => "a refund" }, budget: budget), "no regex is tried"
  end

  test "ignoring types, a number or boolean equals the string that spells it, and nothing else changes" do
    assert_not Matcher.match?({ "id" => 5 }, { "id" => "5" })
    assert Matcher.match_ignoring_types?({ "id" => 5 }, { "id" => "5" })
    assert Matcher.match_ignoring_types?({ "id" => "5", "flags" => [ true, 2.0 ] }, { "id" => 5, "flags" => [ "true", "2" ] })
    assert Matcher.match_ignoring_types?({ "filter" => { "ids" => { "includes" => 7 } } }, { "filter" => { "ids" => [ "7" ] } })
    assert_not Matcher.match_ignoring_types?({ "id" => 5 }, { "id" => "6" })
    assert_not Matcher.match_ignoring_types?({ "tags" => { "min_size" => 2 } }, { "tags" => [ "a" ] })
    assert Matcher.match_ignoring_types?({ "tags" => { "min_size" => 1, "present" => true } }, { "tags" => [ "a" ] })
  end
end
