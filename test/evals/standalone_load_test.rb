# frozen_string_literal: true

require "test_helper"

# The dummy app's test process has the whole framework loaded, so this check
# runs out of process.
class EvalsStandaloneLoadTest < ActiveSupport::TestCase
  SCRIPT = File.expand_path("support/standalone_correlation_script.rb", __dir__)
  RUBY_LLM_SCRIPT = File.expand_path("support/standalone_ruby_llm_script.rb", __dir__)
  CATALOG_SCRIPT = File.expand_path("support/standalone_catalog_script.rb", __dir__)
  PASS_GATES_SCRIPT = File.expand_path("support/standalone_pass_gates_script.rb", __dir__)
  ASSERTIONS_SCRIPT = File.expand_path("support/standalone_assertions_script.rb", __dir__)
  PROMPT_CACHING_SCRIPT = File.expand_path("support/standalone_prompt_caching_script.rb", __dir__)
  LIB = File.expand_path("../../lib", __dir__)

  def test_the_evaluation_module_and_a_correlated_run_load_without_the_framework
    assert_equal "ok", run_standalone(SCRIPT)
  end

  def test_the_ruby_llm_glue_is_an_opt_in_require_on_top_of_the_module
    assert_equal "ok", run_standalone(RUBY_LLM_SCRIPT)
  end

  def test_catalogs_load_and_round_trip_without_the_framework
    assert_equal "ok", run_standalone(CATALOG_SCRIPT)
  end

  def test_a_suites_pass_gates_load_without_the_framework
    assert_equal "ok", run_standalone(PASS_GATES_SCRIPT)
  end

  def test_the_gate_matcher_and_assertion_load_without_the_framework_or_rspec
    assert_equal "ok", run_standalone(ASSERTIONS_SCRIPT)
  end

  def test_the_prompt_caching_helper_loads_without_the_framework_or_ruby_llm
    assert_equal "ok", run_standalone(PROMPT_CACHING_SCRIPT)
  end

  private

  def run_standalone(script)
    output = IO.popen([ RbConfig.ruby, "-I#{LIB}", script ], err: %i[child out], &:read)
    assert_predicate $?, :success?, output
    output.strip.tap { |result| assert_equal "ok", result, output }
  end
end
