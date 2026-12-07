# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsModelSpecTest < ActiveSupport::TestCase
  def parse(value, **options)
    ActiveAgent::Evals::ModelSpec.parse(value, default_provider: "openai", **options)
  end

  def test_a_persisted_spec_keeps_the_provider_it_ran_under
    specs = ActiveAgent::Evals::ModelSpec.parse_all(
      [ { "label" => "anthropic/claude-sonnet-4.5", "provider" => "openrouter", "model" => "anthropic/claude-sonnet-4.5" } ],
      default_provider: "openrouter"
    )

    assert_equal [ [ "openrouter", "anthropic/claude-sonnet-4.5", "anthropic/claude-sonnet-4.5" ] ],
      specs.map { |spec| [ spec.provider, spec.model, spec.label ] }
  end

  def test_a_persisted_spec_without_a_provider_is_parsed_from_its_label
    specs = ActiveAgent::Evals::ModelSpec.parse_all([ { "label" => "anthropic/claude-sonnet-4.5" } ], default_provider: "openai")

    assert_equal [ "anthropic" ], specs.map(&:provider)
    assert_equal [ "claude-sonnet-4.5" ], specs.map(&:model)
  end

  def test_a_round_tripped_spec_is_not_duplicated_beside_its_own_label
    spec = ActiveAgent::Evals::ModelSpec.new(label: "anthropic/claude-sonnet-4.5", provider: "openrouter", model: "anthropic/claude-sonnet-4.5")

    specs = ActiveAgent::Evals::ModelSpec.parse_all([ spec.to_h, "anthropic/claude-sonnet-4.5" ], default_provider: "openrouter")

    assert_equal 1, specs.size
    assert_equal "openrouter", specs.first.provider
  end

  def test_an_anthropic_model_is_one_on_anthropics_api_or_through_openrouter
    anthropic = %w[anthropic/claude-sonnet-5 claude-haiku-4-5 openrouter/anthropic/claude-sonnet-5]
    others = %w[gpt-5-mini meta-llama/llama-3.3-70b qwen3:8b openrouter/openai/gpt-5-mini]

    assert_equal [ true ] * anthropic.size, anthropic.map { |name| parse(name).anthropic_model? }
    assert_equal [ false ] * others.size, others.map { |name| parse(name).anthropic_model? }
  end

  def test_a_provider_prefix_names_the_provider
    spec = parse("anthropic/claude-sonnet-5")

    assert_equal "anthropic", spec.provider
    assert_equal "claude-sonnet-5", spec.model
    assert_equal "anthropic/claude-sonnet-5", spec.label
  end

  def test_a_vendor_prefix_routes_through_openrouter_when_available
    spec = parse("meta-llama/llama-3.3-70b-instruct")

    assert_equal "openrouter", spec.provider
    assert_equal "meta-llama/llama-3.3-70b-instruct", spec.model
  end

  def test_a_vendor_prefix_stays_in_the_model_name_without_openrouter
    spec = parse("meta-llama/llama-3.3-70b-instruct", providers: %w[openai anthropic])

    assert_equal "openai", spec.provider
    assert_equal "meta-llama/llama-3.3-70b-instruct", spec.model
  end

  def test_an_explicit_openrouter_prefix_keeps_the_vendor_path_as_the_model
    spec = parse("openrouter/anthropic/claude-sonnet-4.5")

    assert_equal "openrouter", spec.provider
    assert_equal "anthropic/claude-sonnet-4.5", spec.model
  end

  def test_bare_names_infer_their_provider_from_the_family
    assert_equal "anthropic", parse("claude-haiku-4-5").provider
    assert_equal "openai", parse("gpt-5-mini").provider
    assert_equal "openai", parse("o3-mini").provider
    assert_equal "ollama", parse("qwen3:8b").provider
  end

  def test_an_inference_rule_for_a_provider_the_app_lacks_is_skipped
    assert_equal "openai", parse("qwen3:8b", providers: %w[openai anthropic]).provider
  end

  def test_an_unrecognised_name_runs_under_the_default_provider
    assert_equal "ollama", ActiveAgent::Evals::ModelSpec.parse("mistral", default_provider: "ollama").provider
  end

  def test_parse_all_drops_blanks_and_duplicates_and_accepts_a_comma_list
    specs = ActiveAgent::Evals::ModelSpec.parse_all(" gpt-5-mini , ,gpt-5-mini, qwen3:8b", default_provider: "openai")

    assert_equal [ "gpt-5-mini", "qwen3:8b" ], specs.map(&:label)
  end

  # The dashboard persists a run's models as `specs.map(&:to_h)` and hands that
  # back on a re-run, so parse_all receives Hashes. `to_s` on one is the
  # inspected Hash, which reached the provider as the model ID and failed every
  # scenario with "... is not a valid model ID".
  def test_parse_all_names_the_model_of_a_spec_hash
    specs = ActiveAgent::Evals::ModelSpec.parse_all(
      [ { "label" => "openrouter/openai/gpt-4o-mini", "model" => "openai/gpt-4o-mini", "provider" => "openrouter" } ],
      default_provider: "openai"
    )

    assert_equal 1, specs.size
    assert_equal "openrouter", specs.first.provider
    assert_equal "openai/gpt-4o-mini", specs.first.model
  end

  def test_parse_all_names_the_model_of_a_symbol_keyed_spec_hash
    specs = ActiveAgent::Evals::ModelSpec.parse_all(
      [ { label: "openrouter/openai/gpt-4o-mini", model: "openai/gpt-4o-mini" } ], default_provider: "openai"
    )

    assert_equal "openai/gpt-4o-mini", specs.first.model
  end

  def test_parse_all_names_the_model_of_a_spec_hash_without_a_label
    specs = ActiveAgent::Evals::ModelSpec.parse_all([ { "model" => "gpt-4o-mini" } ], default_provider: "openai")

    assert_equal "gpt-4o-mini", specs.first.model
  end

  def test_a_blank_name_is_rejected
    assert_raises(ArgumentError) { parse("  ") }
  end

  def test_specs_compare_by_value
    assert_equal parse("gpt-5-mini"), parse("gpt-5-mini")
    assert_equal({ "label" => "gpt-5-mini", "provider" => "openai", "model" => "gpt-5-mini" }, parse("gpt-5-mini").to_h)
  end
end
