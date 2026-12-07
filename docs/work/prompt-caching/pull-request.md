# Prompt caching — pull request

#774 (draft) against `main`: `feat/prompt-caching`. Closes #771 and #772; part of #770.

- **What:** `ActiveAgent::PromptCaching` (`anthropic_model?`, `blocks`, `instruct`, `instructions`,
  `params`, `text`), `Evals::ModelSpec#anthropic_model?`, and text-block `instructions:` on the
  RubyLLM provider and in an agent's `prompt`.
- **Tests:** two new files for the helper and its request shapes, thirteen wire-format tests for the
  provider, one Anthropic provider test, one standalone-load test, one `ModelSpec` test. On Ruby
  4.0.10 the helper, RubyLLM, Anthropic, evals and telemetry tests are green under `rails8`
  (922 runs), `ruby_llm_1` (918 runs) and `ruby_llm_2` (922 runs). The full suite under `rails8`:
  4874 runs, 0 failures, 5 errors, all in `RubyLLMIntegrationTest` (see `branch.md`). RuboCop clean.
- **Upgrade:** none. String instructions and non-Anthropic models send what they sent before.
- **Before merging:** confirm cache writes and reads against a live Anthropic request and a live
  OpenRouter request for an `anthropic/...` model.
