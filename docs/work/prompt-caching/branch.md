# Prompt caching — branch

| Branch | PR | Base | Scope |
|---|---|---|---|
| `feat/prompt-caching` | #774 (draft) | `main` (after 1.10.0) | `ActiveAgent::PromptCaching`; cache breakpoints on RubyLLM provider instructions |

Files: `lib/active_agent/prompt_caching.rb` (new), `lib/active_agent.rb` (autoload),
`lib/active_agent/evals/model_spec.rb`, `lib/active_agent/providers/ruby_llm_provider.rb`,
`lib/active_agent/concerns/view.rb`, `lib/active_agent/providers/concerns/previewable.rb`,
`lib/active_agent/telemetry/instrumentation.rb`, `docs/providers/ruby_llm.md`,
`docs/providers/anthropic.md`, `CHANGELOG.md` (`[Unreleased]`).

Tests: `test/prompt_caching_test.rb`, `test/prompt_caching_request_test.rb`,
`test/providers/ruby_llm/wire_format_test.rb`, `test/providers/anthropic/transforms_test.rb`,
`test/evals/model_spec_test.rb`, `test/evals/standalone_load_test.rb` with
`test/evals/support/standalone_prompt_caching_script.rb`.

## Running the suite locally

Run under both ruby_llm majors, since the two take cache breakpoints differently:

```bash
BUNDLE_GEMFILE=$PWD/gemfiles/ruby_llm_1.gemfile bin/test test/prompt_caching_test.rb test/prompt_caching_request_test.rb test/providers/ruby_llm/wire_format_test.rb
BUNDLE_GEMFILE=$PWD/gemfiles/ruby_llm_2.gemfile bin/test test/prompt_caching_test.rb test/prompt_caching_request_test.rb test/providers/ruby_llm/wire_format_test.rb
```

A fresh worktree has no `.env.test` (it is gitignored), and without it about 250 tests of the full
suite fail on missing credentials. With the placeholder `.env.test`, `RubyLLMIntegrationTest`
(5 tests) calls OpenAI for real and fails on the placeholder key; that is unrelated to this branch.
