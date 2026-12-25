# RubyLLM 2.3 tool proxy

| Review item | Reference |
| --- | --- |
| Source branch | `fix/ruby-llm-2-3-tool-proxy` |
| Base branch | `main` |
| Pull request | None opened |
| Linked issue | None |
| Milestone | Unassigned |

## What broke

`ruby_llm` 2.3.0 calls `tool.background?` on each tool it renders for the OpenAI Responses protocol (`protocols/responses/tools.rb`). `ActiveAgent::Providers::RubyLLM::ToolProxy` did not define it, so any prompt with tools raised `NoMethodError`. CI failed in five `test` jobs on every branch that resolved 2.3.0, first seen on pull requests 812 and 818 on 2026-12-25.

## What changed

- `ToolProxy#background?` and `#exclusive?` return false.
- A test asks the proxy every zero-argument question `RubyLLM::Tool` defines, so the next one fails by name.

## Why background tools are not supported

`RubyLLM::Tool.background` lets the model keep working while a call runs. `RubyLLM::Chat` implements it: it holds the call as a `Task` and resumes it on later rounds. ActiveAgent calls the provider directly and runs its own tool loop, handing the model each result before the next request, so it has nothing to resume. Supporting it would mean a background-call concept in ActiveAgent's own tool loop, for every provider, which is a feature of its own.

## Verification

`test/providers/ruby_llm/*_test.rb`, `test/evals/ruby_llm_test.rb` and `test/evals/ruby_llm_conversation_test.rb`:

| Gemfile | `ruby_llm` | Result |
| --- | --- | --- |
| `gemfiles/ruby_llm_2.gemfile` | 2.3.0 | 168 runs, 0 failures (5 errors before the change) |
| `gemfiles/rails8.gemfile` | 2.3.0 | 168 runs, 0 failures |
| `gemfiles/ruby_llm_1.gemfile` | 1.16.0 | 164 runs, 0 failures |

Ruby 3.4.11 only. The rest of the suite was not run for this change.
