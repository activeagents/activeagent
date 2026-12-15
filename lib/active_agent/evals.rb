# frozen_string_literal: true

require "json"
require "cgi"
require "yaml"
require "active_support"
require "active_support/core_ext/array/wrap"
require "active_support/core_ext/object/blank"
require "active_support/core_ext/string/filters"
require "active_support/core_ext/string/access"
require "active_support/core_ext/string/inflections"
require "active_support/core_ext/hash/keys"
require "active_support/core_ext/hash/indifferent_access"
require "active_support/core_ext/enumerable"

require_relative "evals/scenario"
require_relative "evals/scenario_parser"
require_relative "evals/pass_thresholds"
require_relative "evals/suite"
require_relative "evals/catalog"
require_relative "evals/model_spec"
require_relative "evals/replay"
require_relative "evals/format"
require_relative "evals/patterns"
require_relative "evals/statistics"
require_relative "evals/comparison"
require_relative "evals/scorer"
require_relative "evals/diagnosis"
require_relative "evals/judge"
require_relative "evals/calibration"
require_relative "evals/result"
require_relative "evals/design_tokens"
require_relative "evals/overview"
require_relative "evals/report_overview"
require_relative "evals/report_html"
require_relative "evals/report_markdown"
require_relative "evals/report"
require_relative "evals/gate_check"
require_relative "evals/runner"
require_relative "evals/correlation"
require_relative "evals/publisher"
require_relative "evals/capture"
require_relative "evals/instruction_loop"
require_relative "evals/delegation_proposal"

# Scenario evaluations for agents that answer with tools.
#
# `require "active_agent/evals"` loads this module on its own, without the
# rest of the framework, so an app that calls models some other way (RubyLLM,
# a plain HTTP client) can still run the same evaluations.
#
# The module owns everything about an evaluation except talking to the agent:
# parsing a pasted list of tasks (ScenarioParser) or a YAML suite (Suite),
# resolving candidate models (ModelSpec), scoring an answer against rule
# criteria and the scenario's expectations (Scorer), naming why a scenario
# fell short and what would fix it (Diagnosis, refined by an optional Judge),
# and rolling everything up per model (Report). Runner ties them together
# around one callable you supply: given a scenario and a model, run the
# agent and return a Replay. Calibration checks a Judge against answers
# people have rated and proposes rewording its criteria. InstructionLoop
# rewrites the agent's instructions from the scenarios that failed and keeps
# a rewrite only when it scores better, and DelegationProposal reads a
# report's tool use to propose specialist sub-agents. Correlation is optional plumbing on top: it
# links the traces a run emits back to the result that caused them. Capture
# runs one ActiveAgent generation into a Replay, and
# `require "active_agent/evals/test_helper"` adds the Minitest assertions an
# eval written as a test case uses (TestHelper, TestCase).
#
#   scenarios = ActiveAgent::Evals::ScenarioParser.scenarios(pasted_text)
#   models    = ActiveAgent::Evals::ModelSpec.parse_all(%w[gpt-5-mini qwen3:8b], default_provider: "openai")
#
#   report = ActiveAgent::Evals::Runner.new(
#     scenarios: scenarios,
#     models: models,
#     available_tools: { "lookup_order" => "Find an order by number" },
#     replay: ->(scenario, spec) { my_agent.run(scenario.prompt, model: spec.model, provider: spec.provider) }
#   ).call
#
#   puts report.to_markdown
module ActiveAgent
  module Evals
    # The score at or above which a scenario passes, 0.0..1.0.
    PASS_THRESHOLD = 0.7
  end
end
