# Ask ActiveAgents workflow review

| Record | Detail |
| --- | --- |
| Issue | Local task to design evals for existing and proposed AI features, review trace evidence, configure integrations and hand off coding work |
| Milestone | Dashboard assistant workflow validation, no release assigned |
| Branch | `codex/ask-workflow-evals`, based on `3d7a2039a` |
| PR | [Draft #818](https://github.com/activeagents/activeagent/pull/818), follow-up to [draft #812](https://github.com/activeagents/activeagent/pull/812). Separate from the code-session workspace. Regenerate the shared bundle after integrating both branches. |

## Review paths

1. Expand a trace in Traces and choose **Draft evaluation in Ask**. Review the editable metadata, add sanitized evidence and the expected result, and explicitly consent before sending. The shortcut omits raw inputs, errors, IDs, outputs and tool arguments. The assistant has no tool to read arbitrary traces.
2. Ask for a suite for an existing feature. The assistant can search the workspace by name or description. It sees up to twelve matches at a time, including observed status. It receives no agent instructions from discovery. Review the suggested agent or change it before saving. Observed agents cannot replay scenarios.
3. For a new feature, describe the behavior and the cases that must fail. With no fitting agent, Ask can propose a new agent followed by a linked suite. Review the agent in the builder. Saving it returns to the suite and selects the saved agent. Review the prompts, expected and forbidden content, and tool calls. **Save evaluation** uses the existing evaluations API with `run: false`. Start a run separately from Evaluations.
4. Select a setup option without a configured provider, or ask for a panel in chat. Only registered dashboard components can open. Provider keys, GitHub, MCP, Claude Code and Codex keep their own forms, authorization checks and connection flows. The model cannot supply form defaults or initiate a connection. Keep secrets out of the message box. Form contents and structured proposals are excluded from chat history.
5. Ask for a Rails PR description, an ActiveAgent review comment or a sandbox handoff. Treat the response as text for review. This change adds no repository writes, checkout execution or publication permission.

The existing assistant feature gate, authentication, processing consent and quota still apply. Hosts must install an engine build containing these changes and enable Ask before use. No production rollout is included.

## Reproduction

Run from a configured engine checkout with the Rails 8 test bundle.

```sh
BUNDLE_GEMFILE=gemfiles/rails8.gemfile bin/test actionagent/test/dashboard_assistant_service_test.rb actionagent/test/dashboard_assistant_api_test.rb actionagent/test/evaluations_api_test.rb actionagent/test/evals/ask_workflows_test.rb
(cd actionagent/frontend && npm ci && npm run build && npm test)
```

The nine scenarios in [ask_workflows.yml](../../actionagent/test/evals/ask_workflows.yml) exercise the real assistant through scripted provider responses by default. The negative controls reject unsupported citations, instruction injection and invented side effects. The scripted run verifies plumbing and scoring. Measure model performance separately with a hosted frontier model on OpenRouter (`OPENROUTER_API_KEY`) or Ollama Cloud (`ASK_EVAL_PROVIDER=ollama`, `OLLAMA_API_KEY`). The nine synthetic prompts are sent to that provider.

```sh
ASK_EVAL_MODEL=anthropic/claude-sonnet-4.5 BUNDLE_GEMFILE=gemfiles/rails8.gemfile bin/test actionagent/test/evals/ask_workflows_test.rb
```

Local results were 51 Ruby tests and 836 frontend tests passing. Chromium exercised desktop and mobile layouts with synthetic responses. The optional Llama 3.2 run passed **2 of 9** cases, recorded failure and ActiveAgent review. It missed agent reuse, a linked suite, setup panels, trace handling, Rails draft requirements and sandbox handoff. This model did not meet the suite gates. An earlier seven-case Qwen 3 4B trial timed out and a larger model trial was interrupted during loading. No hosted provider was evaluated. The live trial now targets hosted models only, and these local results are kept as history: they say little about the models Ask is run with.


## Compatibility with the design review

A temporary integration checkout combined this change with the workspace at `fc9b280ab`. The only conflict was the generated JavaScript. Rebuilding the assets and running the frontend suite passed 859 tests. Chromium exercised the draft, provider form and evaluation editor at desktop and phone widths with synthetic data. Whichever PR merges second should rebuild from the merged sources.
