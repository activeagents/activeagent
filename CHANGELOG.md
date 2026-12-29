# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- A scenario that gives an expectation both beside its `prompt` and under
  `expect` (`tools`, `contains`, `not_contains`, `not_tools` or
  `tool_arguments`) with different values is refused, in a suite, a catalog
  and a pasted list alike. Before, `expect` won in a suite or catalog and the
  top-level key won in a pasted JSON list, and the other was dropped without a
  word. The same value in both places is still accepted.
- A catalog scenario whose expectations are refused raises
  `Catalog::InvalidDocument` naming the scenario, set and product, where it
  raised a bare `ArgumentError`.
- A `tool_arguments_mismatch` whose only difference is one of type (a number
  or boolean sent as a string, or the reverse) says so in its recommendation
  and carries `type_only` in its evidence. Matching itself stays exact.

### Added

- A scenario can forbid tools and expect a tool's arguments. Under `expect`,
  `not_tools` lists tools a passing answer never calls, and `tool_arguments`
  maps a tool name to what the arguments of a call to it must be: exact
  values, nested hashes, and the operators `matches` (a substring or a
  bounded regex), `present`, `min_size`, `max_size`, `includes` and `equals`
  (`ActiveAgent::Evals::ArgumentMatcher`). They are scored as
  `forbidden_tools` and `expected_tool_arguments`, and a replay that misses
  one fails with the new fault `forbidden_tool_called` or
  `tool_arguments_mismatch`. A tool called more than once meets its
  expectation when any one call does. The Markdown and HTML reports, the
  run overview and the judge's recommendation prompt show both. The keys
  directly under a tool's name are argument names, and the `matches`
  patterns checked against one replay share one second. Both keys are read
  under `expect` and beside a scenario's `prompt`, as `tools` is, so a suite
  or catalog scenario with a top-level `not_tools` or `tool_arguments` gains
  that expectation instead of keeping an extension field of that name. A
  pasted line takes `| not_tools: a, b` and `| tool_arguments: {…}` (a JSON
  object). Scenarios without either key are parsed, scored and serialised
  as before. In the dashboard the suite editor writes both keys on its
  lines, the scenario form edits `not_tools` and keeps a scenario's
  `tool_arguments`, the catalog entry API takes both under `expect`, and
  the suite an install pull request writes carries them.

### Fixed

- **OpenAI-family providers handle blank and Hash tool call arguments** (`activeagent`). `ActiveAgent::Providers::OpenAI::Base#process_tool_call_function` now treats empty or whitespace-only argument strings as `{}` and deeply symbolizes already-parsed `Hash` arguments instead of raising `JSON::ParserError` or `TypeError`.
- `ActionAgent::SandboxRunJob#execute_with_ollama` now reads `OLLAMA_HOST` as a fallback to `OLLAMA_URL` and normalizes scheme-less hosts, trailing slashes, and `/v1` suffixes via `ActiveAgent::Providers::Ollama::Cloud`.
- **Subclass `generate_with` and `embed_with` provider switches isolate options and credentials** (`activeagent`). When a subclass switches to a different provider class, parent `prompt_options` or `embed_options` are no longer carried over. When a subclass selects a same-class configured connection that defines its own endpoint or credential options, inherited connection options are dropped so parent inline credentials are not sent to the selected endpoint.
- **Dashboard queries run on MySQL through Trilogy** (`actionagent`).
  `AdapterAware` recognized MySQL only by an adapter name containing
  `mysql`, so on an app using Rails' Trilogy adapter the dashboard's hourly
  metrics, the MCP servers listing, `AgentGeneration.with_tool_calls` and
  tool discovery sent SQLite's `strftime` and `json_array_length` to MySQL,
  which has neither, and raised. Both helpers now match Trilogy too.
- **OpenAI tools work with ruby_llm 2.3** (`activeagent`). RubyLLM 2.3.0
  (2026-12-23) asks each tool sent to OpenAI's Responses API, its default
  for OpenAI, whether it runs in the background. ActiveAgent's tool proxy
  did not answer, so a RubyLLM agent with tools raised `NoMethodError`
  before the request was sent. The proxy now answers no.
- `SchemaTools` now declares the `id` parameter of `get_<record>` as a
  string for string and UUID keys. Integer keys still take an integer.
- **Later OTLP batches fill in an observed agent** (`actionagent`). An agent
  registered from the first batch of a streamed OTLP trace kept the model
  `unknown` and that batch's tools, because registration stopped as soon as
  the trace had an agent. Each later batch now fills the agent's gaps as the
  first one does: the model while it is unknown, missing instructions, and
  newly seen tool names. The provider is filled with the model, so an
  agent first seen without a model span no longer keeps the `openai`
  fallback beside another provider's model. Values an operator set are
  kept, and a run the dashboard recorded for its own agent still leaves
  that agent alone.
- **A failed MCP tool listing is reported as a failure** (`actionagent`).
  A server that answered `tools/list` with a JSON-RPC error (HTTP 200, an
  `error` member) was read as serving no tools, so the run went on without
  them and `MCPToolDispatcher#all_servers_failed?` stayed false. The client
  now raises `MCPClient::Error` with the server's code and message, as it
  does for `tools/call`, and a reply without a `tools` list is an error
  too. An empty list is still accepted, as are a `"error": null` member
  beside a valid result and a `-32601` (method not found) reply from a
  server that serves no tools.
- **The agent scorecard uses the evaluation's headline run** (`actionagent`).
  The scorecard picked each evaluation's run with the highest id, while
  `Evaluation#headline_run` picks the latest by `created_at`. An imported
  report keeps its own finish time as `created_at`, so importing an older
  run after a newer one made the agent card show the older run's pass rate.
  The scorecard now ranks runs as `headline_run` does.
- **A scoped `after_prompt` callback runs after a tool call** (`activeagent`).
  Dispatching a tool call goes through `process`, which set `action_name`
  to the tool's name and left it there, so after a generation that called
  a tool, callbacks scoped with `only:` or `except:` saw the tool instead
  of the action and an `after_prompt only: :ask` callback was skipped. The
  action is now restored once the tool returns or raises.
- **Daily analytics count in the application's time zone** (`actionagent`).
  The dashboard and per-agent charts label days by `Time.zone`, but grouped
  runs, traces and tokens with SQL `DATE()` on UTC timestamps. With any
  other zone, work done near local midnight was counted on the wrong day
  and could fall off the end of the series while the summary still counted
  it. Days are now bucketed by the application's local midnights, also
  across daylight saving changes.
- An error sent inside an open stream by Anthropic or OpenAI Chat
  Completions now raises an `ActiveAgent::Providers::Errors` class instead of
  the vendor SDK's `APIStatusError`, so `rescue_from` handlers such as
  `Errors::ServiceUnavailable` and `Errors::RateLimited` catch it. The SDK
  error is preserved as `cause`.
- Escape SQL `LIKE` wildcards in `ActionAgent::Api::AgentsController#index` name search (`params[:q]`).
- The dashboard accepts an Ollama host pasted without a scheme
  (`localhost:11434`, `mini.local`) instead of rejecting it, reading it as
  the Ollama provider does.
- Reading JSON from a model reply skips leading `<think>` blocks, so
  reasoning models that emit their reasoning inline no longer break
  structured output parsing or evaluation judges.
- **OpenAI Responses cache writes are reported** (`activeagent`).
  `input_tokens_details.cache_write_tokens` is now mapped to
  `usage.cache_creation_tokens`, as OpenAI Chat and Anthropic already map
  their own fields.
- **Tools and schemas of namespaced models have names providers accept**
  (`activeagent`). `SchemaTools` for `Billing::Invoice` declared tools such
  as `find_billing/invoices`, and `to_json_schema` named its schema
  `billing/invoice`. OpenAI and Anthropic allow no slash in a tool name, nor
  does OpenAI in a schema name, and refuse the request. They are now
  `find_billing_invoices` and `billing_invoice`. Code that refers to the old
  names needs updating. Models outside a module keep their names.
- **Bedrock streams replies with a bearer token** (`activeagent`). With
  `aws_bearer_token` or `AWS_BEARER_TOKEN_BEDROCK`, a streamed generation
  read none of the events Bedrock sent: no stream callback saw any text, and
  the response's message was the user's own prompt. The client now decodes
  Bedrock's event stream, as the one for AWS credentials does. This needs an
  `anthropic` gem whose `Anthropic::BedrockClient` can stream; 1.12 and 1.14
  cannot.
- **RubyLLM's errors reach `rescue_from` handlers for
  `ActiveAgent::Providers::Errors`** (`activeagent`). A refused API key, a
  500 response, a dropped connection and a prompt over the context window
  were raised as RubyLLM's own classes, so handlers such as
  `Errors::AuthenticationFailed` and `Errors::ServiceUnavailable` did not
  catch them. They are now classified like the OpenAI and Anthropic errors.
  `error.status` is also set for RubyLLM errors that came with a response.
  The original error is still the `cause`, but a handler or `rescue` for one
  of these RubyLLM classes no longer matches: name the `Errors` class
  instead, as is already needed for `RubyLLM::RateLimitError`.
- **An agent with a streaming callback block has the same `release_digest`
  in every process** (`activeagent`). `on_stream { ... }`, `on_stream_open`
  and `on_stream_close` defined a public method named after the block's
  object id, which depends on what the process loaded before it. The method
  was listed among the agent's actions, which the digest covers, so the
  release task and an eager-loaded server could compute different digests,
  and the dashboard then found no release for the server's traces. The
  methods streaming callbacks define, and the callback runners ActiveSupport
  adds on Rails 8.1, are no longer actions. The digest of an agent that uses
  these callbacks changes once with this upgrade.
- **Sampling parameters are stripped for GPT-6 models** (`activeagent`).
  OpenAI's GPT-6 models reject `temperature` and `top_p` unless reasoning
  effort is `none`, but `ActiveAgent::ModelCapabilities` had no rule for
  them. It now removes the sampling parameters for `gpt-6*` ids and keeps
  them when the request sets `reasoning: { effort: "none" }` or
  `reasoning_effort: "none"`.
- ActionAgent's MCP client follows `nextCursor` when listing tools, so tools
  beyond the first `tools/list` page are no longer dropped. Every page is
  validated, and a JSON-RPC error or a missing tools array on a later page is
  a failed discovery too.
- **A provider error that `rescue_from` handles ends the generation**
  (`activeagent`). The generation went on as if the request had succeeded.
  With Anthropic and OpenAI Responses `response.message` was the user's own
  message, with OpenAI Chat Completions and for embeddings a `NoMethodError`
  was raised, and when a stream broke off after a tool call the tool ran
  again on each retry until `max_tool_turns`. The response now has no
  message, `response.success?` is false and `response.error` holds the
  error. Code that reads `response.message.content` from an agent with a
  `rescue_from` handler should check `success?` first.

## [1.10.0] - 2026-12-07

The dashboard's evaluation pages are rebuilt around one report: a
completed scenario run opens on its pass rate, what newly passes and newly
fails against the last comparable run, and findings that can be taken from
a suggested fix to a draft pull request. A scenario has its own page, where
a reviewer can annotate a turn or a whole replay. Feedback becomes a review
signal: dashboard users mark traces good or bad, a Needs attention panel
ranks the traces that went badly, and an evaluation's judge can be checked
against those human ratings. Five fixes round it out, in delegation
budgets, `anthropic_beta`, rule criteria scores, `embed_with`
inheritance and streamed parallel tool calls.

Upgrading: three dashboard migrations, 037
`create_active_agent_evaluation_annotations`, 038
`link_draft_pull_requests_to_code_sessions` and 039
`add_interaction_feedback_sources`: run `bin/rails generate
action_agent:install --skip` and `bin/rails db:migrate`. Feedback ingest
and the Traces page need 039. Two behaviours change. An agent-wide
`delegation_budget ... on_exceeded: :raise` now raises where a delegation
used to return `{ error: "budget_exceeded" }`. In evaluations over sampled
traffic, `contains` and `not_contains` now try the pattern as literal text
before trying it as a regex, as scenario evaluations do.

### Added

- Scenario evaluation reports show the overall pass rate, newly passing and
  newly failing replays, timing, and actionable findings. Scenario pages link
  each replay to its previous comparable result and support training and
  judging annotations on a transcript turn or the whole replay. Install
  ActionAgent migration 037 to store annotations. Annotations appear with
  their replay in the HTML and Markdown exports and can be deleted.
- A run compared against more than one earlier run, as a full run after a
  targeted rerun is, names each of those runs instead of showing the run
  before it as the baseline. A changed list of criteria, or a replay stored
  without its scenario definition, measures no change. Finding cards count
  their newly failing scenarios.
- A suggested fix publishes one pull request per finding: a second attempt
  at the same finding, in the same or another checkout, is answered with the
  existing pull request.
- Agent cards whose evaluation results are stale or archived say how many
  suites were left out and when they last ran.
- Suggested fixes share one checkout sandbox for user testing, agent handoff
  and reevaluation. Agent cards report evaluation coverage alongside 30-day
  runtime errors and latency. HTML and Markdown exports use the same report
  summary and scenario comparisons as the dashboard.
- Single-user development dashboards can replay and independently judge
  scenarios through the signed-in Codex and Claude Code CLIs. Suggested
  fixes offer a coding-agent choice and a Draft PR workflow with checkout, verification and GitHub
  status. Install ActionAgent migration 038 to link PRs to their fixes.

- **Feedback as a review signal** (`actionagent`). Interaction feedback now
  has a `source`: an end user's vote, an `implicit` signal the reporting
  application observed (a regenerated answer, an abandoned reply, named by
  `signal`), or a dashboard user's own review. A trace's detail lists its
  feedback and lets the signed-in user mark it good or bad with a note
  (`PUT`/`DELETE <mount>/api/traces/:id/review`). A **Needs attention** panel
  on the Traces page ranks traces by negative feedback and failures and groups
  them by end user and session, read from the root span's `user.id` and
  `session.id` attributes; the same ranking is `GET
  <mount>/api/feedback/attention`, the `traces_attention` MCP tool and
  `activeagent traces attention`. Trace listings carry each trace's feedback
  counts. See [User feedback](docs/framework/feedback.md).

- **The judge checked against people** (`activeagent`, `actionagent`).
  `ActiveAgent::Evals::Calibration` scores answers people have rated good or
  bad with a `Judge`, and reports how often the two agree, the lenient and
  strict disagreements, each criterion's own agreement, and a reworded
  criterion for each one that sided with the judge
  (`Judge#revise_criterion`, a `kind: :revise` call). In the dashboard, an
  evaluation's **Judge vs. people** panel runs it over the agent's traces
  that a reviewer or an end user rated and whose content was captured, and
  **Use this wording** writes a suggestion into the evaluation's criteria.
  The same check is `GET`/`POST <mount>/api/evaluations/:id/calibration`,
  `POST <mount>/api/evaluations/:id/calibration/apply`, the
  `evaluations_calibration` and `evaluations_calibrate` MCP tools and
  `activeagent evals calibration`. See
  [User feedback](docs/framework/feedback.md#check-the-judge-against-people).

### Fixed

- **`delegation_budget` applies its rates, timeout and policy**
  (`activeagent`). The runner read only the delegation's own budget, so an
  agent-wide `rates:` priced nothing and its `max_cost` never fired, an
  agent-wide `timeout:` was never enforced, and an agent-wide
  `on_exceeded: :raise` still stopped quietly when a delegation reached a
  shared limit, timed out or paused for input. A delegation now uses the
  agent-wide rates and policy unless its own budget sets them, and a call
  is cut off at the shorter of the two timeouts.

- **`anthropic_beta` reaches the request** (`activeagent`). The option
  switched the provider to the beta Messages API but was never passed to
  the request, so no `anthropic-beta` header was sent, and a request with
  MCP servers sent only `mcp-client-2025-04-04`. The configured flags,
  comma-separated if there are several, are now sent, with
  `mcp-client-2025-04-04` added for MCP servers unless an `mcp-client-`
  flag is listed. Bedrock reads beta flags from the InvokeModel body
  rather than a header, so there they go in the body's `anthropic_beta`.

- **Rule criteria score between 0 and 1** (`activeagent`, `actionagent`). In
  a dashboard evaluation over sampled traffic, `min_length` with
  `chars: 0` failed the whole run on an empty answer (`ArgumentError:
  comparison of Float with NaN failed`), and a negative `ms` or
  `output_tokens` gave `max_latency_ms` or `token_budget` a negative
  score, as it also did in scenario evaluations. A non-positive threshold
  now scores like the smallest one that means anything. Sampled
  `contains` and `not_contains` also match the way scenario evaluations
  do: as literal text first, then as a regex under the same one-second
  timeout, so `"v(2)"` finds `v(2)` and a pathological pattern no longer
  stalls the sampling job.

- **A subclass can switch its embedding provider** (`activeagent`).
  `embed_with` merged the parent's `embed_options` over the new provider's
  configuration, so a child that switched services kept the parent's
  model, dimensions and credentials, and sent them to the new provider.
  As `generate_with` already does, a child that switches provider now
  starts from that provider's configuration, and one that names another
  configuration for the same provider still inherits the parent's
  options.

- **Parallel streamed tool calls stay separate when a server repeats
  `index`** (`activeagent`). The OpenAI chat provider, and the Ollama,
  OpenRouter and Gemini providers built on it, matched a streamed tool
  call delta to its call by `index` alone. Ollama's OpenAI-compatible
  endpoint streams parallel calls that all carry `index: 0` with distinct
  ids, so the second call was merged into the first: ids, function names
  and arguments were concatenated and one call was lost. A delta with an
  `id` now continues the call with that id or starts a new one, and a
  server that repeats `id` or the function name on later chunks no longer
  has them concatenated.

## [1.9.10] - 2026-12-02

The dashboard takes OpenTelemetry: an application in any language can
report traces with its own OTLP exporter. An agent run whose worker died
is now failed as lost instead of staying "running" forever. The rest is
provider fixes, most of them from the community: the OpenAI providers
load the `openai` gem 1.x, Anthropic keeps `cache_control` on a
single-block system prompt (prompt caching was silently lost), OpenRouter
sends `tool_choice: "required"`, Ollama honours `format` and `options` and
keeps parallel tool results apart, Azure and OpenRouter serve embeddings,
and the RubyLLM provider passes `tool_choice`, array instructions, a
tool's `input_schema` and cache and embedding token counts through.

Upgrading: one dashboard migration, 036 `add_agent_run_execution_leases`:
run `bin/rails generate action_agent:install --skip` and `bin/rails
db:migrate`. It is numbered after 1.9.9's 034 and 035 so that a new
install and an upgraded one run the three in the same order; 033 stays
unused. Until it runs, agent runs take no leases and a run whose
worker dies stays running as before; once it has, a run that makes no
progress for 30 minutes is failed as lost. `activeagent` now requires
activeagents-telemetry 0.4 or later (it allowed 0.1 and up), which OTLP
ingest needs: `bundle update activeagent` brings it in. Schema tools now return an error for a
range filter that cannot apply (an empty range, an unreadable bound, a
comparison on a string or boolean column) where they used to answer with
a count of 0. `usage.total_tokens` for a RubyLLM agent rises on cached
prompts, since cache reads and writes are now counted.

### Added

- **OpenTelemetry ingest** (`actionagent`). The trace ingest endpoint
  (`POST <mount>/api/traces`, and `<mount>/api/otlp/v1/traces` for exporters
  given a base endpoint) reads OTLP over HTTP, protobuf or JSON, gzipped or
  not, so an application in any language can report to the dashboard with
  its OpenTelemetry exporter. Spans following the OpenTelemetry GenAI
  semantic conventions become the dashboard's `llm`, `tool` and agent
  spans; other spans are dropped. Because an exporter sends spans as they
  end, a trace is stored with its first span and takes the rest as they
  arrive. activeagents-telemetry 0.4, which `activeagent` now requires,
  does the decoding. The native format is unchanged.

- **OpenRouter embeddings** (`activeagent`). `OpenRouterProvider#embed`
  raised `NotImplementedError`, though OpenRouter serves an
  OpenAI-compatible `/embeddings` endpoint. The provider now sends
  embedding requests there, as the Requesty provider does.
- **Azure OpenAI embeddings** (`activeagent`). `AzureProvider#embed` built
  the request and then raised `NotImplementedError`. It now calls the
  deployment's `/embeddings` endpoint. The Azure client's `auth_headers`
  also accepts the options newer `openai` gem versions pass to it.

### Fixed

- **Ollama `format` and `options` take effect** (`activeagent`). Requests
  go to Ollama's OpenAI-compatible endpoint, which ignores the native
  `format` and `options` fields, so `format: "json"`, a JSON schema and
  `options: { num_predict: }` did nothing. They are now also sent as
  `response_format`, `max_tokens` and the matching sampling parameters. A
  value given at the top level wins.
- **OpenRouter accepts a custom base URL** (`activeagent`). `base_url` was
  read-only on the OpenRouter options, so passing it (or `uri_base`)
  raised `ArgumentError`. The default endpoint is unchanged.
- **RubyLLM embeddings report token usage** (`activeagent`).
  `response.usage` was nil after an embedding even when the provider
  reported prompt tokens. The input tokens are now summed across the
  inputs. ruby_llm 1.x reports zero for an omitted count, so only positive
  counts are kept there.
- **OpenAI Chat cache writes are reported** (`activeagent`).
  `prompt_tokens_details.cache_write_tokens` is now mapped to
  `usage.cache_creation_tokens`, as the Anthropic provider already maps
  its own field.
- **Sampling parameters are dropped for prefixed model ids**
  (`activeagent`). Model capability rules matched only a bare model name,
  so a Bedrock id such as `eu.anthropic.claude-sonnet-5-v1:0` or a routed
  `openai/gpt-5` kept `temperature` and `top_p` for a model that rejects
  them. The region or vendor prefix and the `-vN:M` suffix are now ignored
  when matching.
- **The OpenAI providers load the `openai` gem 1.x** (`activeagent`).
  The `openai` loader pinned the client gem to `~> 0.34`, so a bundle
  holding openai 1.0 or later raised `LoadError` the moment any
  OpenAI-family provider (OpenAI, OpenRouter, Ollama and the other
  OpenAI-compatible providers) loaded. The loader and the gemspec's
  development dependency now accept openai 0.34 through 1.x, and CI runs
  the OpenAI, Azure, OpenRouter and Ollama provider tests against 1.3.
- **Required tool choice works with OpenRouter** (`activeagent`). The
  adapter now sends `tool_choice: "required"` and clears it after the
  first tool call so the model can finish its response.
- **RubyLLM keeps a tool's `input_schema`** (`activeagent`). A tool
  defined with `input_schema` instead of `parameters` reached ruby_llm with
  an empty schema, so the model was told the tool takes no arguments. The
  provider now accepts either key, as the OpenAI providers do.
- **Array instructions work with RubyLLM** (`activeagent`). An agent whose
  `instructions` were an array raised `ArgumentError: Message content must
  be a String` before any request. Each entry is now sent as its own system
  message.
- **Anthropic tool choice** (`activeagent`). The common `tool_choice: "none"`
  option now disables tool use without a conversion error.
- **Ollama keeps parallel tool results apart** (`activeagent`). Before a
  request, consecutive same-role messages were merged, and parallel tool
  calls append one `tool` message per call, so their results were
  concatenated into a single message holding only the first
  `tool_call_id`. Tool results and assistant messages with `tool_calls` are
  no longer merged.

- **RubyLLM totals count cached tokens** (`activeagent`). ruby_llm reports
  input apart from cache reads and writes, and the provider's
  `usage.total_tokens` fell back to input plus output, so a prompt that
  read or wrote the cache was undercounted. The total is now input, output,
  cache reads and cache writes, as the Anthropic provider already counts
  it, and a stream totals after its chunks are merged. `total_tokens` for
  a RubyLLM agent rises on cached prompts; `input_tokens`,
  `cached_tokens` and `cache_creation_tokens` are unchanged.
- **`tool_choice` reaches RubyLLM** (`activeagent`). The adapter read
  `tool_choice` only to clear it between turns and never sent it, so
  `tool_choice: "required"` or a named tool was ignored and a generation
  could finish without calling a tool. It is now passed as RubyLLM's
  `tool_prefs`, and still cleared once the tool has been used.
- **A streamed Mock prompt reports why it stopped** (`activeagent`). The
  mock emitted `end_turn` in its stream but never recorded it, so
  `response.finish_reason` was `nil` after a streamed prompt, as it was not
  for the real providers. The mock now records it like they do.
- **A Symbol `tool_choice` is cleared under RubyLLM** (`activeagent`). The
  provider sends `tool_choice: :required` or `{ name: :get_weather }` to
  RubyLLM, but the checks that clear a forced choice once the tool has run
  compared Strings, so a Symbol choice forced every turn into another tool
  call until `max_tool_turns` stopped it. Both forms are now cleared after
  the tool is used, as the String forms already were.
- **Anthropic keeps `cache_control` on a single text block** (`activeagent`).
  A system prompt or message holding one text block was sent as a bare
  string, which dropped the block's `cache_control` (or `citations`), so a
  prompt marked for caching was never cached. Only a block holding nothing
  but its text is shortened now.
- **A catalog set run against a project keeps its selection** (`actionagent`).
  Running a set with `project_id` stored the requested `keys` and `models`,
  but `ProjectEvaluationJob` did not pass them on, so the run replayed every
  enabled scenario under the agent's own model. It now replays the ones
  asked for.
- **Schema tools refuse a range filter that cannot apply** (`activeagent`).
  A bound the column cannot read (`{"before" => "yesterday"}`,
  `{"gt" => "thirty"}`, a blank or `nil` bound), an empty range object, and
  a comparison on a string or boolean column were each answered as if they
  had filtered: zero rows, every row, or a comparison with 0. Each now
  returns the tool's error, as an unknown comparison already did.
- **A run whose worker died is failed as lost instead of running forever**
  (`actionagent`). Since a run is claimed once, a worker that died after
  its claim left the run `running` for good: a redelivered job leaves a
  running run alone. Each claim (the execution job's, the resume job's,
  `Agent#test_execute`'s) now takes a lease (migration 036,
  `config.run_lease_duration`, 30 minutes by default) that each LLM or
  tool call renews. A running run whose lease ran out is failed with
  `error_class` `ActionAgent::AgentRun::WorkerLost` when its page or the
  run list is read, or when `ActionAgent::AgentRunExpiryJob` runs (not
  scheduled by default). Nothing is executed again: the run's provider and
  tool calls may already have taken effect. A worker that was only slow
  has its result discarded, as a cancelled run's is, and a result now
  only lands while the run holds its worker's lease, so whatever ended
  the run first is kept. `test_execute` records its result the same way,
  so a cancel during a synchronous test run is no longer overwritten. A
  run with no lease, such as one running when the migration is installed,
  is never failed as lost.

## [1.9.9] - 2026-11-18

Schema tools can ask whether a column is set: a filter takes
`{"present": false}` (IS NULL) or `{"present": true}` (IS NOT NULL), so a
model can find the tickets with no assignee without a sentinel range in
the instructions. Around that, fixes to evaluations and providers: an
evaluation run and a fanned-out replay are each claimed before they
execute, so a job delivered twice no longer replays the suite or calls
the provider twice; a catalog document safe loading refuses is a 422
instead of a 500; a run of only ungated groups no longer reads as "every
gate met"; and the RubyLLM provider refuses media it would drop.

Upgrading: no migrations. The RubyLLM provider now raises
`ActiveAgent::Providers::Errors::InvalidRequest` for a message carrying an
image, audio or a file, where it used to send the text alone; route such
messages to a provider that takes media.

### Added

- **Schema tools can ask whether a column is set** (`activeagent`). A
  filter value of `null` means "no filter", so a model had no way to ask
  for the tickets with no assignee or the requests not yet approved, and
  hosts wrote sentinel ranges such as `{"after": "2000-01-01"}` into their
  instructions instead. A filter now takes `{"present": false}` (IS NULL)
  or `{"present": true}` (IS NOT NULL) on any filterable column, alone or
  beside a range bound. The tool schema offers it in the range object of
  nullable date, time and number columns, so foreign keys get it too, and
  an enum accepts it though it takes no comparison. Anything but true or
  false is rejected rather than guessed.

### Fixed

- **An evaluation run is executed by one job** (`actionagent`). The run job
  read a run's status, then the scenario runner wrote `running`, as two
  steps, so a job delivered twice, or two workers that both loaded the run
  as pending, each replayed the whole suite, or with
  `scenario_evaluation_fan_out` on each enqueued a full set of replay jobs.
  The runner now moves the run from pending to running in one conditional
  update, as the execution job claims an agent run, and replays nothing
  unless it was the one to do so; this covers `ProjectEvaluationJob` too.
  The claim comes before the selection is read, so a selection that cannot
  be resolved (an unsupported provider in a re-run's models) now fails the
  run instead of leaving it pending forever.
- **A fanned-out replay is claimed before the agent runs** (`actionagent`).
  `EvaluationReplayJob` checked for a stored result, replayed, and only
  then took the run's lock to store, so two deliveries of one replay job
  both called the provider (and the agent's tools) and the second answer
  was dropped. A delivery that failed after another had stored the pair's
  replay also marked that good result errored. The replay now takes a
  claim, kept with the run's fan-out bookkeeping (no migration), before
  the agent runs. A delivery that finds the pair claimed comes back when
  the claim expires (30 minutes) and replays only if nothing was stored,
  so a worker that stopped mid-replay is still covered. A failure is
  stored only over the delivery's own pair. A worker that stops after the
  provider answered and before the result is stored is still replayed
  again: this is one active replay per pair, not exactly once.
- **A catalog document YAML refuses to load is an invalid document**
  (`activeagent`, `actionagent`). `Catalog.parse` turned only a syntax
  error into `Catalog::InvalidDocument`, while safe loading refuses a tag
  naming a Ruby class (`!ruby/object:...`) or an alias to an undefined
  anchor with other `Psych` errors. Those escaped the dashboard's catalog
  import and preview as a 500, and the `catalogs_import` and
  `catalogs_preview` tools as an internal error. They are now refused like
  any other invalid catalog: 422 with "the catalog is not valid YAML: ...".
  What safe loading permits is unchanged.
- **A run of only ungated groups no longer reads as "every gate met"**
  (`activeagent`). An ungated group's row is met without being held to a
  bar, so a report whose every result sat in ungated groups said "every
  pass gate met" (`GateCheck`, `assert_meets_pass_gates`, the RSpec
  matcher) and `evals run --wait` printed `Gates: every gate met`, even
  when every answer had failed. The verdict is unchanged, since an ungated
  group never fails the run, but the message now says that every group
  covered is ungated and nothing was held to a bar.
- **The RubyLLM provider refuses media it would drop** (`activeagent`). It
  sends RubyLLM the text of each message and silently left out every other
  content block, so a message with an image (`image_url`, `image`,
  `input_image`), audio or a file reached the model as its text alone, or
  as an empty message, and the model answered as if it had seen it. Such
  a message now raises `ActiveAgent::Providers::Errors::InvalidRequest`,
  naming the block types, before any provider call. Blocks that are not
  media (an earlier turn's reasoning) are still left out, as before.

## [1.9.8] - 2026-11-12

The dashboard holds a run to its catalog's pass bars: a product's and a
set's `pass` blocks and a product's named criteria lists survive import, a
run records the bars it started under and shows each group's gate beside
its pass rate, and `evals run` exits 4 when a gated group misses, so CI
fails on the group that slipped rather than on the whole-run average. A
catalog that declares a `threshold` now scores at it instead of the fixed
0.7. Around that: the empty agent list shows the ways an agent arrives,
telemetry first; the RubyLLM provider works with ruby_llm 2.2 and the
Anthropic provider with the `anthropic` gem 2.x; Runcrate joins the
OpenAI-compatible providers; and smaller fixes to Anthropic usage counts,
Requesty embeddings, `top_k` for thinking-first models, late cancels,
`tool_observer` under Capture and Responses streaming errors.

Upgrading: two dashboard migrations, 034 `add_catalog_product_criteria`
(the `criteria` column on scenario products) and 035
`add_catalog_pass_bars` (the `pass` column on scenario products and sets):
run `bin/rails generate action_agent:install --skip` and `bin/rails
db:migrate`. Until they run, catalog imports keep working but still drop
named criteria lists and pass bars, so dashboard runs stay ungated; a
catalog imported before the upgrade needs importing again to gain them.
033 is left free for a later release. A finished run that carries gates
now fails `evals run --wait` with exit 4 when any gated group missed its
bar; a run without gates is reported as before. ruby_llm 2.2.0 (2026-11-10)
breaks the RubyLLM provider in 1.9.7 and earlier (every tool call reads as
`nil`); upgrade, or hold `ruby_llm < 2.2` until you do.

### Added

- **The dashboard shows a run's per-group pass gates** (`actionagent`). A
  published report's `pass_thresholds` are kept with the run, so the
  rebuilt report, the export and the run page gate the stored results as
  the application's report did, and a run started from the dashboard on a
  catalog set is held to the set's and product's `pass` bars, recorded as
  the run starts so a later catalog change does not regrade it. The run
  page adds a **Pass rate by group** table, and the run's badge reads
  `gate missed` when a gate was not met even if the whole-run pass rate
  looks fine. The run's JSON adds `gates` and `gates_met`; a run without
  bars reads as before (#678).
- **An empty agent list shows how agents arrive** (`actionagent`). With no
  agents, the Agents page offered only Browse Templates and Create From
  Scratch. It now shows three ways in, telemetry first:
  - **Connect your app** asks what runs the agents. For ActiveAgent it shows
    the `config/active_agent.yml` telemetry block. For RubyLLM it shows the
    `activeagents-telemetry-ruby_llm` Gemfile line and the initializer that
    subscribes it. Both point at this dashboard's endpoint and read the key
    from `ACTIVEAGENTS_API_KEY`. The first trace registers the agent, and
    **Check for agents** reloads the list.
  - **Link a GitHub repository** opens New project.
  - **Build one here** keeps the template library and the builder.
- **Runcrate as an OpenAI-compatible provider** (`activeagent`).
  `service: "Runcrate"` generates and embeds through
  `https://api.runcrate.ai/v1` (open-weight models such as
  `deepseek-ai/DeepSeek-V4.1-Flash` and `Qwen/Qwen3-Embedding-8B`), with the
  key from `RUNCRATE_API_KEY`; a thin subclass of the OpenAI provider, like
  Cheaper Inference.

### Fixed

- **The RubyLLM provider works with ruby_llm 2.2** (`activeagent`). RubyLLM
  2.2.0 (2026-11-10) changed three things the provider leaned on. A
  message's `tool_calls` became a `ToolCall::Collection` that yields the
  calls rather than ID-and-call pairs, so every tool call read as `nil`; a
  streamed delta now carries the provider's call ID in `provider_call_id`
  and leaves `id` empty, so every fragment joined the latest call and
  arguments doubled up; and a chat asks each tool for its `namespace`,
  `qualified_name` and `deferred?`, which ActiveAgent's tool proxy did not
  answer. The provider now iterates either shape, keys streamed fragments
  by the provider's ID, and the proxy answers the three. ruby_llm 1.16
  through 2.1 behave as before. The evals conversation check also learned
  2.2's `acts_as_chat` modules, columns and reworded unavailable-tool error.
- **`evals run` fails CI on a missed group gate** (`activeagent`). A run
  whose critical group slipped to 50% passed `evals run --min-pass-rate`
  whenever the other groups lifted the whole-run pass rate over the bar.
  A finished run that the dashboard holds to per-group pass gates now fails
  (exit 4) when any gated group missed its bar, with `--wait` alone or with
  `--min-pass-rate`, which stays the whole-run bar; each missed gate prints
  as one line, and `--json` adds `gates`. A run without gates is gated as
  before (#677).
- **Responses streaming failures retain their error details** (`activeagent`).
  `error` and `response.failed` events raise a provider error with the API
  code and message instead of an unexpected chunk type error.
- **The dashboard keeps a catalog's pass bars** (`actionagent`). A
  product's and a set's `pass` blocks (`min_pass_rate`, `threshold`,
  `gated`) parsed in `ActiveAgent::Evals::Catalog`, but neither
  `ScenarioProduct` nor `ScenarioSet` kept them: an import dropped the
  bars, the export left them out, the stored catalog's `pass_thresholds`
  fell back to the defaults (every group gated at 100%), and the import
  preview reported the product and its sets as `update` on every re-import
  of an unchanged file. The bars are now stored and exported as imported,
  and both import modes take the document's. Existing installs add the
  columns with `bin/rails generate action_agent:install --skip` and
  `bin/rails db:migrate` (`add_catalog_pass_bars`); imports keep working,
  without the bars, until it runs. Bars dropped by an earlier version come
  back when the original document is imported again.
- **The dashboard keeps a catalog product's named criteria lists**
  (`actionagent`). A product's `criteria: { shared: [...], strict: [...] }`
  parsed and round-tripped in `ActiveAgent::Evals::Catalog`, but
  `ScenarioProduct` had nowhere to keep it: an import dropped the lists, the
  export left them out, the stored digest never matched the records'
  export, and the import preview reported the product as `update` on every
  re-import of an unchanged file. The lists are now stored on the product
  and exported as imported, so the documents and digests match and an
  unchanged file previews as unchanged. Both import modes take the
  document's lists, as they take a set's `criteria`. A set still runs on
  its own `criteria`; which product lists a run uses is left for later.
  Existing installs add the column with
  `bin/rails generate action_agent:install --skip` and `bin/rails db:migrate`
  (`add_catalog_product_criteria`); imports keep working, without the lists,
  until it runs. Lists dropped by an earlier version come back when the
  original document is imported again (#687).
- **A self-hosted dashboard shows its own trace endpoint** (`actionagent`).
  The Organization page's Telemetry card showed the platform's `/v1/traces`.
  A self-hosted engine takes traces at `<mount>/api/traces`, and the card
  now shows that. Multi-tenant installs are unchanged.
- **The agent list's filter arrows sit inside the select** (`actionagent`).
  The browser's own arrow ignores padding and sat against the right border.
  The three filters now draw an inset chevron (`aa-select`).
- **The Anthropic provider loads the `anthropic` gem 2.x** (`activeagent`).
  The provider pinned its client gem to `~> 1.12`, so a bundle holding
  anthropic 2.0 or later raised `LoadError` the moment the provider loaded,
  although the provider builds its requests as hashes and the 2.0 SDK
  (role-union `MessageParam`, one-value enums as constants, Text Completions
  removed) breaks none of them. The provider and the gemspec's development
  dependency now accept anthropic 1.12 through 2.x, and CI runs the provider
  tests against 2.3 beside the 1.12, 1.14 and 1.55 legs. Two 2.0 changes do
  reach the code: Text Completions went away with
  `Anthropic::Resources::Completions`, which the Bedrock bearer client now
  sets up only when it exists, and the client sends its key as
  `Authorization: Bearer` instead of `x-api-key`. The 2.0 SDK also dropped
  the `?beta=true` query string from its beta Messages requests, so the test
  suite matches recorded cassettes with or without it.
- **A streamed Anthropic response reports its token usage**
  (`activeagent`). With `stream: true`, `response.usage` was nil, so a
  streamed generation counted 0 tokens and cost nothing. The provider now
  records the usage `message_start` reports and the cumulative counts
  `message_delta` carries, as the OpenAI providers do from their chunks.
- **Anthropic's `total_tokens` counts cached tokens** (`activeagent`).
  Anthropic's `input_tokens` leaves out cache reads and writes, which it
  reports separately, so `total_tokens` undercounted any prompt that used
  the cache. It is now input + output + cache read + cache creation. The
  other counts are unchanged, and so is cost: pricing still reads
  `input_tokens` and `output_tokens` only.
- **Added usage keeps its duration** (`activeagent`). `Usage#+` dropped
  `duration_ms`, so the usage of a tool-calling loop (Ollama reports a
  duration) came back without one. It is now summed like the other
  optional counts.
- **Requesty embeddings work** (`activeagent`). The Requesty provider
  declared an embedding request but never sent one, so `embed` raised
  `NotImplementedError`. It now calls Requesty's OpenAI-compatible
  `/v1/embeddings`.
- **`top_k` is stripped for thinking-first models** (`activeagent`).
  `ModelCapabilities` removed `temperature` and `top_p` for the models that
  reject sampling parameters, but not `top_k`, which they reject too, so an
  agent configured with it still got a 400.
- **A late cancel leaves a finished run as it finished** (`actionagent`).
  `AgentRun#cancel!` checked the status of its own copy of the run and
  then wrote `cancelled` unconditionally. A cancel request that loaded the
  run while it was running, and wrote after the worker had recorded its
  result, turned a complete run into a cancelled one that still carried
  its output, and replaced a failed run's error with "Cancelled by user".
  The cancel now moves the run to `cancelled` in one conditional update,
  as the execution job claims a pending run, and only from pending,
  running or awaiting input. A run that finished first keeps its status,
  output, error and completion time; `cancel!` returns false and reloads
  the copy, so the API answers with the status the run ended in. A cancel
  is broadcast once, where the callback and the method each sent it
  before. Cancelling still does not stop a provider call already in
  flight; it keeps that call's result from being recorded.
- **Capture keeps an agent's own `tool_observer`** (`activeagent`). Since
  1.9.7, `Evals::Capture` records client-side MCP calls through the
  agent's `tool_observer`, and it replaced an observer the agent defined
  itself, so that observer stopped running whenever the agent was
  captured. Capture now runs the agent's observer around the call it
  records: the server is still called once, both see the same result or
  exception, and a call the observer withholds is not recorded as made.

## [1.9.7] - 2026-11-04

Evaluations an application runs in its own test suite, and the dashboard
pieces around them: a suite declares the pass rate each group of questions
must reach (`pass`), and `assert_meets_pass_gates` or RSpec's
`meet_its_pass_gates` holds a run to it; scenarios replay a set number of
trials; the judge can skip an answer that already failed its expectations;
`Patterns` builds the regex for a count or a share a seeded scenario
expects; scenario keys select strictly; named criteria lists layer per
audience; `ActiveAgent::Evals::RubyLLM.verify!` checks every model's
credentials before a run; and the publisher builds itself from the
environment and returns links that open. Alongside them: Ollama Cloud,
scoring leases, catalog scenario extensions kept, evaluation catalogs
without Rails, ranked comparison tables, and users' own remote MCP servers.

Upgrading: three dashboard migrations, 030 `add_evaluation_scoring_leases`
(the scoring lease columns on `evaluation_scenario_results`), 031
`add_catalog_scenario_metadata` (the `metadata` column on
`catalog_scenarios`) and 032 `create_active_agent_mcp_server_configs` (the
table behind a user's own MCP servers): run `bin/rails generate
action_agent:install --skip` and `bin/rails db:migrate`. Until they run,
fanned-out runs keep scoring with the claim 1.9.3 uses, catalog imports
keep working but still drop scenario extensions (extensions discarded
before the upgrade need the original document imported again), and
the MCP Services page cannot list or save servers of your own.

The pricing tables changed too: a trace recorded under Ollama that priced
at the default rate before prices at Ollama Cloud's listed rate now, and a
finished evaluation run's cached figures are worked out again.

A suite's `pass` block is read and checked as the suite loads: a key other
than `threshold` and `min_pass_rate` (and, on a group, `min_pass_rate` and
`gated`) raises `ArgumentError` naming it, and in a catalog a product's or
set's `pass` raises `Catalog::InvalidDocument`. 1.9.6 ignored a suite's
`pass` and kept a product's as metadata, so a document that already carried
one under its own keys needs them renamed.

### Added

- **Ollama Cloud** (`activeagent`). `generate_with :ollama, cloud: true,
  model: "gpt-oss:120b"` sends requests to `https://ollama.com/v1` with the
  key from `OLLAMA_API_KEY` (or `api_key:`), and a request to the cloud
  without a key fails before it is sent, naming what to set. The host can
  also be given as `host:` or through `OLLAMA_HOST`, read the way the
  `ollama` command reads it: a bare origin is completed to its `/v1`
  endpoint, and a scheme-less `host[:port]` is http on 11434. A local server
  signed in to the cloud needs none of this — `model: "gpt-oss:120b-cloud"`
  works as before — and the provider knows that spelling names the cloud's
  model (`ActiveAgent::Providers::Ollama::Cloud`).
- **Ollama model lookup** (`activeagent`). `provider.models` lists the
  models the configured host serves and `provider.model_info(name)`
  describes one — its details, capabilities, context length, and whether
  the cloud serves it — from the host's own API (`/api/tags`, `/api/show`),
  local server or Ollama Cloud alike; a host with only the OpenAI-compatible
  API is listed through `/v1/models` (`ActiveAgent::Providers::Ollama::Catalog`).
- **Ollama Cloud rates on traces and evaluations** (`actionagent`). A model
  run under Ollama is priced from Ollama Cloud's listing by the name the
  cloud uses: RubyLLM's registry carries it under its `ollama_cloud`
  provider, and an install without RubyLLM has the same rows bundled
  (`ModelPricing::OLLAMA_CLOUD_RATES`), each a `catalog` rate rather than a
  guess at the family's. `gpt-oss:120b-cloud` through a local server and
  `gpt-oss:120b` through the cloud price alike, and `deepseek-v4-flash`
  under Ollama is Ollama's price, not DeepSeek's.
- **The model lookup says which host is the cloud** (`actionagent`).
  `POST /api/provider_keys/test` and `GET /api/provider_models?provider=ollama`
  carry `cloud` and, per listed model a price list names, `rates`
  (`{ input, output, source }` in $ per million tokens); Settings → Provider
  API Keys shows both with the connection test.

- **Atlas Cloud as an OpenAI-compatible provider** (`activeagent`).
  `service: "AtlasCloud"` generates through Atlas Cloud's compatibility
  endpoint, with the key from `ATLASCLOUD_API_KEY` and an overridable
  `base_url`; chat only, no embeddings (docs/providers/atlas_cloud.md).
  Contributed in #352.

- **Cheaper Inference as an OpenAI-compatible provider** (`activeagent`).
  `service: "CheaperInference"` generates and embeds through
  `https://api.cheaperinference.com/v1`, with the key from
  `CHEAPER_INFERENCE_API_KEY`; a thin subclass of the OpenAI provider, like
  Opper. Contributed in #629 and landed in #666.

- **Your own MCP servers** (`actionagent`). A dashboard user adds a remote
  MCP server by URL on the MCP Services page (*Your MCP servers*), with
  optional request headers, tests it (`tools/list`, recording the tools it
  serves) and enables it on agents from the Tools tab, where it is listed
  beside the catalog as `custom:<id>`. Agent runs and scenario evaluation runs
  call its tools, and evaluation fix items attribute them to it. Each server
  belongs to an owner like a provider key (`MCPServerConfig`, install
  migration 032), and every lookup, including a run's, is scoped to that
  owner. Header values are encrypted at rest, never returned to the browser
  (names with masked values; a blank value on update keeps the stored one),
  and scrubbed from recorded output. Writes and tests ask for
  `:manage_credentials`. A URL that reaches a loopback, private or
  link-local address is refused when saved and when called (`MCPHostGuard`),
  unless the host sets `ActionAgent.allow_private_mcp_hosts`, e.g. for local
  development. API: `/api/mcp_server_configs` with a `test` member action.

- **Evals in the test suite** (`activeagent`). An eval is an ordinary test
  under `test/evals`, collected by `rails test` like any other, whose
  `ActiveAgent::Evals::TestCase` skips it unless `EVALS` is on, so the
  suite never calls a model by accident. `bin/rails test:evals` switches
  evals on and runs them through the same runner (`TEST=path` narrows,
  `TESTOPTS` passes through); `EVALS=1 bin/rails test ...` runs one file,
  one line, or the whole suite with the evals in. The same switch gates an
  RSpec suite (`filter_run_excluding eval: true unless
  ActiveAgent::Evals::TestHelper.enabled?`, with `expect_with :minitest`
  for the assertions). `require "active_agent/evals/test_helper"`
  after `rails/test_help` gives `ActiveAgent::Evals::TestCase` and the
  `TestHelper` module: `run_eval MyAgent.with(...).action` returns an
  `ActiveAgent::Evals::Replay` — the answer, every tool call with its
  arguments, result or error and timing, duration and tokens — and
  `assert_answer_present`, `assert_output_contains` /
  `refute_output_contains`, `assert_tool_called` (with an argument subset)
  / `refute_tool_called` and `assert_tools_succeeded` read it, failing with
  what the agent did. `assert_eval_passes` (and `score_eval`) scores the
  replay as a dashboard run does and fails with the fault and the fix;
  `run_eval_suite` replays a YAML suite across models and returns the
  `Report`, which `assert_pass_rate` gates and `to_html` writes.
  `ActiveAgent::Evals::Capture` is the assertion-free core: it runs a
  generation into a `Replay`, capturing tool calls on the agent's
  `tools_function` (where the telemetry tool spans are; tools served by a
  client-side MCP server are recorded through the agent's `tool_observer`),
  replays under another `model:` or `provider:` the way a comparison run
  does, and takes a block for an agent run some other way. The framework's railtie now
  loads the gem's rake tasks; the empty `activeagent_tasks.rake`
  placeholder is gone.

- **A suite declares its pass gates** (`activeagent`). A suite's `pass`
  block sets the score every answer must reach (`threshold`) and the share
  of a model's answers that must pass (`min_pass_rate`), for the suite and
  for any group with its own bar; `gated: false` keeps a group in the report
  and out of `Report#passed?`. A catalog's products and sets take the
  same block, and later documents layer it key by key. `Suite#pass_thresholds`
  reads it as a `PassThresholds`, `Runner.new(pass_thresholds:)` takes it in
  place of `threshold:` and hands it to the report, and `Report#gates` is
  then one row per group × model with its pass rate against its bar, plus an
  `All` row per model over its gated results; `Report#passed?` is every gate
  met, and a report with no gate (a selection that matched nothing, or every
  scenario dropped as `production_only`) does not pass;
  `Report#failures(group:)` lists the results that did not pass. The
  Markdown report adds a *Pass rate by group* table (`gates_markdown`;
  `failures_markdown(group:)` lists the failures for a test message), the
  HTML page tones each group's pass count by its gate, and `to_h` gains
  `pass_thresholds`, `groups` and `gates`. A report built without pass
  thresholds renders as it did. The command line's
  `evals run --min-pass-rate` stays a gate on the whole run.
- **The pass-gate assertion, for Minitest and RSpec** (`activeagent`).
  `TestHelper#assert_meets_pass_gates(report)` passes when every gate of
  the report is met, each group held to the bar the suite declares for it
  and ungated groups left out, where `assert_pass_rate` holds every model
  to one rate the test names; it takes a `PassThresholds` to hold the
  report to another bar, and returns the check. `run_eval_suite` hands a
  suite's bars to the runner when it declares any (a `threshold` other
  than 0.7, a `min_pass_rate` below 1, or any key in a group's `pass`), so
  the report it returns carries them; a suite with no `pass` block, or
  only a suite-level one that restates the defaults, runs under the
  defaults and its report carries no bars, and a `pass_thresholds:` or
  `threshold:` given to `run_eval_suite` wins over the suite's. In RSpec the
  assertion works through `expect_with :minitest` like the rest of the
  helper, and `require "active_agent/evals/rspec"`, with
  `ActiveAgent::Evals::RSpec` included beside the helper, adds the first
  eval matcher, `expect(report).to meet_its_pass_gates`; that file loads
  nothing from rspec, and `require "active_agent/evals"` loads neither it
  nor the helper. Both fail with one message, `GateCheck#message`: how many
  of the gates were not met, each unmet gate as its sentence, then the
  failures to read under a heading per group with an unmet gate (one
  `Report#failure_markdown(result)` line each, the line `failures_markdown`
  is built from) — and, for an `All` row that is short, the failures it
  counts: under `Failures:` when no group row is short with it, else the
  ones outside the groups already listed under `Other failures:`; an
  ungated group's failures are never listed. `GateCheck.new(report)`
  answers `met?`, `unmet` and `gates` for a script that reports on its own.
- **Pattern builders for counts and shares** (`activeagent`).
  `ActiveAgent::Evals::Patterns.number(count)` and
  `Patterns.share(count, total)` return a regex string for a scenario's
  `contains` or `not_contains` entry: `number(10)` matches the figure on its
  own and not the `10` in `2026-10-01`, `10/1`, `10:00`, `1–10`, `Oct 10`,
  `10 October`, `10.5`, `110`, `10,000` or `10%`; `share(3, 4)` matches
  `75%`, `75 %`, `75.0%` and `75.00%` and not `175%` or `7.5%`.
  `Scorer.matches_pattern?` tries an entry as a substring and then as a
  regex, so the string goes into a suite document or a scenario hash as it
  is, and a scenario seeded with known data can expect the figure that data
  implies. A fractional or negative count, a total of zero or a count above
  the total raise `ArgumentError`.
- **Strict scenario selection by key** (`activeagent`). `Suite#scenarios`
  and `Catalog#scenarios` take `strict: true` with `keys:`: every key must
  name a scenario the suite or catalog holds, or the call raises
  `Suite::NotFound` listing the missing keys in the order given, so a
  misspelled key from an environment variable or a command line fails the
  run, named in the error. A key the suite holds outside the chosen
  `groups:` returns an empty selection. `Suite.select` is the same check
  over any scenarios, with `known:` the wider set the keys must come from,
  for a runner that takes keys across several suites. Without `strict:` the
  selection narrows as before: the scenario a misspelled key meant is left
  out without notice, and only when every key misses does a run held to
  `Report#passed?` (or `assert_meets_pass_gates`) fail, without naming the
  key.
- **Skip the judge for a replay that already failed its expectations**
  (`activeagent`). `Runner.new(judge_failed_expectations: false)` asks the
  judge about an answered replay only when every expectation its scenario
  declared was met. A replay that called none of its expected tools, printed
  a forbidden phrase, lacks expected content or had a tool call fail is a
  failed result whatever a judge would say — `Diagnosis` assigns one of its
  evidence faults (`tool_error`, `missing_capability`,
  `expected_tool_not_called`, `ungrounded_answer`, `forbidden_content` or
  `missing_content`) before it looks at quality — so it fails on whichever
  of those it assigns first, with no `task_completion` score, its
  `llm_judge` criteria unscored and no judge-written recommendation (a
  refusal or invented figure the judge skipped loses the judge's suggested
  tool too), and the calls saved stay out of the `judge_limit` budget.
  `Scorer.new(judge_failed_expectations:)` and
  `Scorer.expectations_met?(scores)` are the pieces underneath, and the
  scores hash keeps its key order either way. The default (`true`) grades
  every answered replay as it did; a blank answer is never graded, and a
  blank or errored replay is never refined under the default
  `refine_faults`, with or without the flag.
- **Replay each scenario several times** (`activeagent`, `actionagent`).
  `Runner.new(trials: 3)` replays every scenario under every model that
  many times, scenario by scenario and model by model, so a flaky scenario
  gets a pass share instead of one coin flip. Scenario keys stay as they
  are; `Result#trial` tells the repeats apart, reads 1 on a result built
  without one, and lands in `to_h` as `"trial"`. A model's `"scenarios"`
  count and pass rate cover every replay, with `"unique_scenarios"` beside
  them, and the verdict then reads "Passed 5 of 6 replays of 2 scenarios";
  a matrix cell shows one mark per trial with the mean score and the most
  frequent fault; the Answers section lists every trial; a failure line
  (`failure_markdown`, `failures_markdown`, the pass-gate message) names
  the trial (`gpt-5-mini` · trial 2) when its scenario × model was
  replayed more than once; the Markdown, JSON and HTML reports state the
  trial count only when it is above 1, so a one-trial Markdown or HTML
  report is exactly what it was, and its JSON differs only by `"trial"` on
  each result and `"unique_scenarios"` on each model. `Comparison` pools a
  scenario's replays into its pass share, so its intervals still resample
  scenarios. The collector accepts the repeats of one scenario × model when
  each carries its `trial`, stores every one, and rebuilds them into the
  run's report; the dashboard's own runs replay once.
- **The evaluation publisher reads `run_id` from the report, returns an
  absolute receipt `url` and builds itself from `ENV`** (`activeagent`).
  `ActiveAgent::Evals::Publisher#call` and `#progress` take `run_id:` as
  optional and read it from the report's `metadata.run_id`, where
  `Correlation#with_run` records it, from a `Report` or its saved JSON hash;
  an explicit `run_id:` wins, and a report with neither raises
  `ArgumentError` before anything is sent. The receipt's `url` comes back
  absolute: the path a collector sends
  (`<mount>/evaluations/:evaluation_id/runs/:id` from the engine) is joined
  onto the publisher's `dashboard_url`, by default the endpoint's origin
  (`https://activeagents.ai` for the hosted collector on its API host), or
  the HTTP(S) URL `Publisher.new(dashboard_url:)` is given, so the link opens
  in a browser; an absolute `url` and a receipt without one are left as they
  are. `Publisher.from_env` builds the publisher from
  `ACTIVEAGENTS_EVALUATIONS_ENDPOINT` (the hosted default when blank),
  `ACTIVEAGENTS_API_KEY` (required) and the new, optional
  `ACTIVEAGENTS_DASHBOARD_URL`, for a dashboard people reach at another
  address than the collector's:
  `Publisher.from_env.call(report: report, source: "support-app", agent_name: "SupportBot", suite: "orders")`.
- **Verify RubyLLM models and the judge before a run** (`activeagent`).
  `ActiveAgent::Evals::RubyLLM.verify!(models, context:)` takes a run's
  `ModelSpec`s (or one) and, for the first that cannot run, raises
  `RubyLLM::ConfigurationError` saying why: a provider RubyLLM does not know
  (the message lists the ones it does), one outside `providers:` (the names
  a host has keys for), or one its context cannot build —
  `claude-sonnet-5 runs on anthropic, which has no API key. Set
  ANTHROPIC_API_KEY.`, naming the provider's `configuration_requirements`
  the context leaves unset (`which is not configured. Set OLLAMA_API_BASE.`
  when they are not keys), or carrying RubyLLM's own message when those are
  all set and it refused for another reason, with RubyLLM's error as the
  cause. It builds each chat with `assume_model_exists: true`, which is
  where RubyLLM checks its keys, and sends nothing. `judge(..., verify: true)`
  runs the same check on the judge's own model when the judge is built,
  with the same `providers:` when it is given them, so a judge whose
  provider has no key refuses before the first scenario is replayed rather
  than at its first grade; the default stays lazy.
- **Named criteria lists on a suite** (`activeagent`). A suite document
  carries a top-level `criteria` beside `groups`: a list of the
  `{ key, type, config }` hashes `Runner.new(criteria:)` takes, which reads
  as the one list named `default`, or a mapping of name → list, one per
  audience the same questions are graded for. `Suite#criteria(*names)`
  joins the named lists in the order given, a later list's criterion
  replacing an earlier one with the same key, ready for the runner;
  with no names it returns every list in document order, and a name no
  document declares contributes nothing, so a deployment asks for `shared`
  plus an audience that may have no list of its own. `Suite#criteria_names`
  lists the names. Later documents layer each list by criterion key, as they
  layer scenarios: a key already present is replaced in place, a new key
  appended. A catalog product carries the same mapping, which `suite_for`
  hands its suite and `to_yaml` writes back. A `criteria` value that is
  neither a list nor a mapping of lists, or a criterion that is not a
  mapping or has no key, is refused: `ArgumentError` from a suite,
  `Catalog::InvalidDocument` from a catalog product (a set keeps a criterion
  without a key; see Changed) and `ScenarioParser::ParseError` from a pasted
  suite. Earlier releases ignored a suite document's top-level `criteria`;
  a document that carries one in another shape is refused.

### Changed

- **Every trace cost is priced under its provider** (`actionagent`). The
  trace list, Metrics, the agent scorecard, the interactions list and an
  evaluation result priced from its trace all hand `ModelPricing` the
  provider the llm span recorded, so `gpt-5.5` through OpenRouter is
  OpenRouter's rate, and a trace's `OpenAI::Chat` tag reads as `openai`
  (`ModelPricing.provider_slug`). `TelemetryTrace.pluck_with_llm_model_and_provider`
  plucks the provider beside the model for a caller that prices tokens.

- **Ranked comparison tables and value pills** (`actionagent`). Wherever the
  dashboard compares rows, they now read through one pattern: a
  `ComparisonTable` with two-line mono headers that sort on click and a
  rank-tinted `ValuePill` in every numeric cell, banded by tercile in the
  column's better direction or by fixed thresholds where the domain has them
  (pass rates at 85 and 50), with missing values unranked and sorted last,
  and a visually hidden rank word so colour is never the only signal. Applied
  to a run's model comparison table and the Evaluations leaderboard, the
  scenario matrix (the key leads each step with the prompt under it, one
  score pill per model, cost and time pills per scenario, the tools level
  stacking tool call, time, tokens and cost pills), each opened result's
  score, time, tokens and cost strip, the Metrics overview's change pills and
  the home page's Top Agents list. Under 600px a table stacks each row to
  labelled pills.

- **A set's `criteria` layer across catalog documents** (`activeagent`). A
  later document's criterion replaces the one with its key in place and a
  new key is appended, as a product's named lists and a suite's scenarios
  layer; a later document used to replace the set's whole list. A criterion
  without a key is still accepted and appended as it is, once: a later
  document that restates it adds nothing. A criterion's `key` is written as
  a string, as scenario keys are, so a set criterion keyed by a number reads
  back with a quoted key and the catalog's digest changes with it.

### Fixed

- **The dashboard engine loads in a host without Action Cable**
  (`actionagent`). The engine's class body camelizes its inflection
  overrides with `Zeitwerk::Inflector` and did not require Zeitwerk itself.
  Rails requires it only once the application sets up its autoloaders,
  after `Bundler.require` has loaded the gem; until then the constant
  exists only because Action Cable's engine loads it as a side effect. An
  app generated with `--skip-action-cable`, or any API-only host, died at
  boot with `uninitialized constant ActionAgent::Engine::Zeitwerk` (seen on
  Rails 8.1.4; the require order is the same on every Rails since 7.0). The
  engine requires Zeitwerk, a dependency of Active Support, before reading
  it, and a test loads the engine in a fresh process right after `rails`,
  with nothing in between.

- **An evaluation judge job delivered twice scores its result once**
  (`actionagent`). The claim on a pending result was a conditional write on
  its timestamp, which turned away a stale reader but not a duplicate
  delivered after the claim: that one read the new timestamp and asked the
  judge to score the result again. A claim now takes a 30-minute lease
  (`scoring_token`, `scoring_expires_at`) that a fresh reader cannot take
  while it is live, and a worker that finishes after its lease was
  reclaimed cannot overwrite its successor's result. A delivery that finds
  a live lease, such as the queue's redelivery after a worker died
  mid-judge, enqueues the job again for when the lease expires, so the run
  still completes. Without migration 030 the judge job keeps the timestamp
  claim instead of failing on the missing columns.

- **Keep scenario catalog extension fields** (`activeagent`, `actionagent`).
  Opaque scenario fields survive parsing, YAML/JSON export, database reload,
  standard-field edits and storage restore. Their changes affect import
  previews and catalog digests, including when only an extension changes.
  Empty values and literal `metadata` keys are preserved; canonical format
  fields cannot be replaced through the metadata container.

- **Bound trace console list limits** (`actionagent`). The console defaults
  to 50 recent matching traces, clamps integer limits to 1–1000, and uses
  the default for malformed values. Its documentation describes the bounded
  recent list rather than claiming pagination.

- **Select trace time windows in dark mode** (`actionagent`). The dark
  Traces header includes the shared time-window selector and zoom controls,
  including when embedded on an agent page or when the window is empty.

- **Show tool usage in both dashboard themes** (`actionagent`). The Traces
  page renders the same tool counts, durations, failures and empty state
  in dark and light mode, using the shared telemetry colors.

- **Load evaluation catalogs without Rails** (`activeagent`). The standalone
  `active_agent/evals` entry point loads the ActiveSupport array extension
  used to construct, parse and load catalogs, without loading the framework.

- **Client-side MCP tool calls appear in an eval replay** (`activeagent`).
  `Evals::Capture` recorded the tools that reach the agent's
  `tools_function`, and a tool served by a client-side MCP server is
  dispatched before it, so a replay of an agent with `mcps:` showed none of
  those calls and `assert_tool_called` could not find them. The provider
  now runs such a call inside the agent's `tool_observer`, which Capture
  sets, so it is recorded once with its arguments, result preview and
  timing. A result the server marks as an error, which the model receives
  as a result and not an exception, is recorded as a failed call, so
  `failed_tool_calls` and `assert_tools_succeeded` see it. A server the
  provider runs itself (Anthropic's or OpenAI's hosted MCP) executes on the
  provider's side and is still not recorded.

- **An agent run is executed by one job** (`actionagent`). The execution
  job read a run's status, then wrote `running`, as two steps, and only
  turned away a finished or paused run. A job delivered twice, or two
  workers that both loaded the run as pending, each started a generation
  for it, and a duplicate that arrived while the run was running started
  another. The job now moves the run from pending to running in one
  conditional update, as `CodeSessionJob` claims a session, and starts no
  generation unless it was the one to do so. The database decides at the
  write, so this holds on SQLite under Rails 7.2 too, where a row-lock read
  followed by a write is refused once another worker has committed. Nothing
  is held over the generation, so a cancel does not wait for one. A run
  whose worker died after the claim stays running and is not run again.

## [1.9.6] - 2026-10-29

The dashboard on a phone, and the small finished pieces: the sidebar as a
drawer and the interactions, agents, evaluations and traces views laid out
for a phone's width; agents and evaluations first in the sidebar; the
appearance following the OS, with the agent interactions page dark when the
dashboard is; the results that moved since the run before marked in the
step box; and a project page that says why its sandbox backend did not
answer instead of failing to load. All of it is `actionagent`; the
framework gem moves to 1.9.6 with it and is otherwise unchanged.

Upgrading: no migration and nothing to run; `bundle update activeagent
actionagent`.

### Added

- **The dashboard follows the system appearance** (`actionagent`). Settings
  → Appearance offers System, Light and Dark; System (the default when
  nothing was chosen) follows the OS light/dark setting and changes with it
  while the page is open. Light and Dark are fixed, as the old toggle's
  choices were, and a choice that toggle saved still holds. The header's
  sun/moon button flips to the opposite of what shows and saves it as a
  fixed choice; pick System on the settings page to follow the OS again.
- **What changed since the last run** (`actionagent`). A scenario suite's
  step box marks each result that moved against the latest earlier complete
  run sharing one of its models: ▲ where a failure now passes, ▼ where a pass
  now fails, ○ where the replay errored this time. The cell's tooltip names
  the earlier result and run, and a `changed vs #N` chip counts each kind and
  filters the box to the scenarios that moved.

### Changed

- **The dashboard works on a phone** (`actionagent`; closes #653). Below
  768px the sidebar is a drawer behind a menu button in the header, and the
  interactions, agents, evaluations and traces views lay out for the width:
  headers, controls, chart legends and stat tiles wrap or stack; the
  fixed-width meta strips fold into their cards; the agent interactions page
  shows one pane at a time, with a switch between the runs and the open run;
  the new-interaction picker is a bottom sheet; the agent editor's tab strip
  and the runs × scenarios matrix scroll inside their boxes, the matrix with
  a sticky first column; and nothing scrolls the page sideways. The folds
  that sit beside the fixed sidebar switch below 1024px instead, since at
  768px the content column is phone-sized. From 1024px up the layout is as
  it was. Layout only: no route, path, view or Ruby change.
- **Agents and evaluations lead the sidebar** (`actionagent`). The first
  group is Ask ActiveAgents, Agents, New Agent, Run Agents, Evaluations and
  Scenarios; Observability keeps Traces, Interactions, Sessions and Metrics;
  a new Build group holds Projects, Tools and MCP Services; Workspace is
  unchanged. Every path and view is the same, only the order and grouping.

### Fixed

- **The agent interactions page follows the dark theme** (`actionagent`). It
  was written in Tailwind's grey scale (white panes, grey text) and stayed
  light under the dark theme at every width, with its run stream rendered
  light too. Its surfaces, borders and text now use the dashboard's tokens,
  as `aa-*` utilities in `dashboard.css` that take Tailwind's variants; its
  source and run/sessions toggles are the shared segmented control; and the
  stream renders in the theme that shows.
- **A sandbox backend that cannot report a boot no longer breaks the project
  page** (`actionagent`; #650). `GET /api/projects/:id/boot` answered 500
  whenever the backend raised while reading the boot (no sandbox host
  configured, the host unreachable, a container that had not written its
  state yet), so the project page showed "Could not load the project" under
  "sandbox booting" and stopped following the boot. It now answers 200 with
  `boot` null and `backend_error` naming the backend and the scrubbed
  reason; the page says no sandbox backend answered, with that reason,
  beside the boot's own failure when it failed. `GET
  /api/sandboxes/:session_id/boot` answers the same way.

## [1.9.5] - 2026-10-28

The `activeagent` command line: the gem's third surface beside the dashboard
and its API, working with a dashboard over HTTP from a terminal or a CI job,
and the facade tools it needed. A run, a scenario catalog and a trace each
move between installs as one file. The framework and the dashboard engine
move to 1.9.5 together.

Upgrading: `rails generate action_agent:install` and `rails db:migrate` add
the GitHub App webhook deliveries table (below). The CLI needs `actionagent`
1.9.5 on the dashboard for `catalogs export`, `catalogs import --preview`,
`agents versions` and `traces export` (the facade's new tools), and 1.9.3
for `evals report` (the report export); an older dashboard answers those
commands with exit code 5.

### Added

- **Evaluation runs published while they run** (`activeagent`, `actionagent`).
  `ActiveAgent::Evals::Publisher#progress` sends the results so far as a
  `"status": "running"` envelope, and the collector stores them as a running
  run that the Evaluations page follows live; each later delivery under the
  run_id replaces the results until `#call` completes the run. Only the first
  delivery is admitted and counted. A progress delivery after completion
  changes nothing. The collector lists `"progress"` in the `capabilities` of
  its readiness answer, and `#progress` sends nothing to a collector that does
  not (`#supports_progress?`), since an older one would store the partial
  report as complete.
- **Imported evaluation runs keep their dates** (`actionagent`). The
  collector dates a run by its report's `metadata.finished`, which an export
  carries, so an exported run imported into another install keeps its place
  in the run history instead of reading as just run. A report naming no
  finish time is dated on arrival, and a malformed one is refused.
- **`activeagent` command line** (`activeagent`, `actionagent`; refs #619).
  The gem ships an `activeagent` executable (stdlib `OptionParser` and
  `Net::HTTP`, no new dependencies) that works with a dashboard over HTTP:
  `login`/`logout` (named profiles in `~/.config/activeagent/credentials.yml`,
  `0600`; `ACTIVEAGENT_URL`, `ACTIVEAGENT_API_KEY` and
  `ACTIVEAGENT_INGEST_KEY` override them for CI), `status`,
  `evals list|runs|run|report|import`, `catalogs list|import|export`
  (`import --preview` shows what a document would change, `--mode merge`
  keeps what it leaves out), `agents list|versions` and
  `traces list|get|export|import`, with `--json` output and distinct exit
  codes. `evals run --min-pass-rate 0.8` waits for the run and exits 4
  below the threshold, for CI gating. Reads and runs go through the MCP
  facade's dashboard tools with a dashboard API key; the imports and
  `evals report` use the endpoints the framework's own reporters post to,
  with the ingest key. A run, a catalog and a trace each move between
  installs as one file: `evals report RUN --format json` writes the
  version-1 envelope `evals import` posts (`--format html|md` the report
  page or its Markdown, for a pull request comment), `catalogs export KEY`
  the canonical document (YAML, or `--format json`) that `catalogs import`
  reads, and `traces export TRACE` the payload `traces import` sends to
  trace ingest. See `docs/framework/cli.md`.

- **Four more dashboard tools on the MCP facade** (`actionagent`), the
  API-key routes the CLI needed: `catalogs_export` (a catalog's canonical
  document as YAML or JSON, whole or one product or set), `catalogs_preview`
  (what `catalogs_import` would change, writing nothing), `agents_versions`
  (an agent's versions with their diffs, as `GET /api/agents/:id/versions`)
  and `traces_export` (one trace, whole and untruncated, as the payload
  `POST <mount>/api/traces` takes, so a trace moves between installs).
  `catalogs_import` takes `mode: replace|merge` as the API does. Every run
  summary (`GET /api/evaluations`, the facade's `evaluations_get`,
  `evaluations_run` and `evaluation_runs_get`) now carries `run_id`, the
  handle `GET <mount>/api/evaluation_reports/:run_id` takes.

- **GitHub App webhooks** (`actionagent`). `POST <mount>/api/github_app/webhooks`
  receives the App's deliveries, verified with `X-Hub-Signature-256` under
  `ActionAgent.github_app_webhook_secret` (falling back to
  `GITHUB_APP_WEBHOOK_SECRET`; unset, the endpoint answers 404), and applies
  them in `ActionAgent::GithubWebhookJob`: an uninstall marks the linked
  installation removed, suspend and unsuspend set and clear `suspended_at`,
  accepted permissions are recorded, a repository removed from the
  installation leaves the owner's selection, and a revoked App authorization
  deletes the user's stored connection when connections authorize through the
  App. Each `X-GitHub-Delivery` is recorded for seven days, so a redelivery
  is a no-op. Ships a new migration,
  `create_active_agent_github_webhook_deliveries`; run
  `rails generate action_agent:install` and `rails db:migrate` to add it.

### Fixed

- **Sandbox sign-in recognises Claude Code 2.1's authorization page**
  (`actionagent`). "Sign in with your Claude subscription" on a local sandbox
  stayed at "Preparing Claude's authorization page": the CLI now sends
  sign-ins to `claude.com/cai/oauth/authorize` and prints the link as a
  terminal hyperlink whose text repeats the URL, which the flow neither
  accepted nor cut at the hyperlink's end. Both are read now, and
  `claude.ai` and `platform.claude.com` still are.
- **Projects accept GitHub App installations** (`actionagent`). A dashboard
  that runs only the GitHub App could link an installation but not create a
  project ("GitHub is not connected"). The New Project checklist now counts a
  usable installation as connected, `GET /api/projects/repositories` lists
  the installations' repositories together with the OAuth connection's, and
  the preflight, secret discovery and creation reach a repository through the
  installation first, as its checkout does, with a token minted for reading
  that one repository. Picking a repository the installation has not
  selected selects it there. A removed or suspended installation answers
  `installation_unavailable`.
- **Report a missing Members permission when linking an organization's
  GitHub App installation** (`actionagent`). GitHub answers the membership
  check with 403 while the App lacks the organization permission Members
  (read); the callback now reports `members_permission` instead of
  `not_admin`. The dashboard guide documents the permission, and that the
  dashboard's callback URL must be the App's first.

- **Boot on Ruby 3.4 and 4.0 with bootsnap 1.24.6 or newer** (`actionagent`).
  `ProviderKey#owner_record` unwrapped delegators with
  `... while defined?(::Delegator) && ...`, which Prism miscompiles when the
  source is compiled from a string ("argument stack underflow"); bootsnap
  compiles files that way on those Rubies as its Ruby bug #22023 workaround,
  so a host on bootsnap 1.26 (and local runs on Ruby 3.4.9 or 4.0.1) failed
  to boot the engine. The `defined?` check now sits outside the loop, and a
  test compiles every shipped Ruby file from a string.

## [1.9.4] - 2026-10-25

### Added

- **Host links in the dashboard's user menu** (`actionagent`).
  `ActionAgent.user_menu_links` takes an Array of `{ label:, href: }` or a
  Proc receiving the signed-in user and the current owner, and the header's
  avatar menu lists them above "Sign out". A hosted platform points them at
  its workspace, members and account settings pages, and shows its admin
  pages to the users who may use them; a self-hosted install leaves it unset
  and sees the menu it had. Malformed entries are dropped and a raising Proc
  is logged, so the menu seam cannot take the dashboard down.

### Fixed

- **Keep the trace console usable offline** (`actionagent`). The console
  ships its own inline styles and uses native details and ordinary links
  instead of CDN-hosted Tailwind, Turbo and Stimulus. Automatic refresh is
  opt-in (30 or 60 seconds) and uses the browser's refresh mechanism;
  expanding a trace no longer depends on JavaScript or a host asset pipeline.
- **Discover and call generated agent previews** (`activeagent`). TestUnit
  writes previews under `test/agents/previews`, with current URLs and query
  parameters passed to the agent. Discovery checks for newly added files,
  and the default image interceptor accepts generation objects.

- **Restore Rails browser previews** (`activeagent`). `/rails/agents` lists
  previews and renders their prompt requests without executing a provider.
  Namespaced actions and Markdown downloads work, unknown actions return
  404, and all endpoints enforce Rails' local-request restriction. Preview
  directories participate in development reloading, including configured
  paths and the legacy `test/docs/previews` directory. The dashboard gem is
  not needed; the routes remain disabled outside development by default.

- **Generate runnable agent tests** (`activeagent`). TestUnit agent tests
  inherit from `ActiveSupport::TestCase` instead of the nonexistent
  `ActiveAgent::TestCase`. Plain and namespaced agents, including agents
  without actions, can load in a Rails host without calling a provider.

### Changed

- **One badge for every status and message role in the dashboard**
  (`actionagent`). The agent cards' status pill and provider chip, the run
  and sandbox session status pills (Agent Interactions, the sandbox runner)
  and the message role pills in conversation streams all render through the
  shared `Badge` (soft tint, strong mono text, radius 4) with one status
  tone map (`statusTone`) and one role map (`roleBadge`), so an `active`
  agent, a `complete` run and an `Assistant` turn look the same wherever
  they appear and follow the dark theme, which the cards' Tailwind pills
  did not. Two tones join the tokens for the system and developer roles.

## [1.9.3] - 2026-10-21

Releases `activeagent` and `actionagent` 1.9.3, with the matching browser
sidecar: browser upload and code conversations (the sandbox browser's live
view takes files from the person driving it, and a Claude Code or Codex
session is a conversation with the sandbox's browser beside the chat and a
hand-off either way, Codex on this machine's own login), evaluation run
reports exported as JSON, HTML and Markdown with Copy as Markdown, an agent
builder that offers only tools that work, a model leaderboard on the
Evaluations page, complete trace window statistics, a judge pin that runs
on its own provider, Opper as a provider and Parallel Search in the MCP
catalog, and streaming fixes (unindexed tool call fragments, the finish
reason of streamed and Responses generations, Anthropic cache-token usage).
The framework, the dashboard engine and `@activeagents/browser-sidecar`
move to 1.9.3 together.

Upgrading: migration 028 adds the conversation columns to `code_sessions`.
A host runs `bin/rails generate action_agent:install --skip` then
`bin/rails db:migrate`, after 1.9.1's 027. Upgrade the sidecar with the
engine: the file chooser relay and the per-turn browser tokens are in the
1.9.3 sidecar. On a single-tenant install the new report export
(`GET <mount>/api/evaluation_reports/:run_id`) answers 401 until
`ActionAgent.ingest_api_key` is set. A `judge_model` pin written
`anthropic/…` or `openai/…` now runs on that native provider; an install
that reached such a model through OpenRouter pins `openrouter/anthropic/…`.

### Added

- **Export evaluation run reports as JSON, HTML and Markdown** (`activeagent`,
  `actionagent`). `GET <mount>/api/evaluation_reports/:run_id`, with the
  ingest key and scoped to the tenant like the POST (and refused on a
  single-tenant install that set no key), returns a complete run
  as the version-1 envelope the collector takes, so a run moves to another
  install with one POST and posting it back is an identical retry (200);
  `?format=html` returns the run's report page and `?format=md` its
  Markdown, and `?download=1` an attachment of any of them.
  An imported run exports under its published `run_id`, a dashboard run
  under `dashboard-run-<id>-<created_at>`. `ActiveAgent::Evals::Publisher.envelope`
  builds the envelope for both the publisher and the export. The dashboard's
  run report adds `report.json` and `report.md` (one piece with
  `?part=verdict|fix_items|scenario`), and `?download=1` saves any format
  as `<evaluation>-run-<n>.<ext>`; the run report view and the suite's run
  header get *Download HTML / JSON / Markdown*. New rake tasks:
  `action_agent:evaluations:export RUN=… [EVALUATION=…] FORMAT=json|html|md [FILE=…]`
  and `action_agent:evaluations:import FILE=… [ACCOUNT_ID=…]`.

- **Copy as Markdown** (`activeagent`, `actionagent`). `Report#to_markdown`
  now has the HTML page's content in GitHub-flavored Markdown: the verdict's
  rationale, What to fix from `Report#fix_items` (replacing the old
  Recommendations list), and every scenario's answers in a `<details>` block
  with a per-model table; table cells escape `|` and line breaks. Its pieces
  are public — `verdict_markdown`, `fix_items_markdown(model:)`,
  `fix_item_markdown(item)`, `scenario_markdown(key)` — and the dashboard
  and the standalone HTML page copy each of them: the whole report, the
  verdict with the comparison, What to fix for the filtered model, a fix
  card, and a scenario. The HTML page now carries one inline script for
  those buttons, with a clipboard fallback.

- **Upload files to a page through the sandbox browser's live view**
  (`actionagent`, `@activeagents/browser-sidecar`). A file chooser the page
  opens while someone drives is answered from the driver's own machine
  (picker or drop), over the live-view WebSocket.

- **Claude Code and Codex sessions as Interactions, with chat and browser
  handoff** (`actionagent`, `@activeagents/browser-sidecar`). A coding
  session is now a conversation: a later message resumes the CLI session
  (`--resume`, or `codex exec resume` for Codex), a message sent while a
  turn runs waits for it, and
  `POST /api/sandboxes/:sandbox_id/code_sessions/:id/messages` starts or
  queues a turn under the new `:chat_code_session` permission.
  `GET /api/interactions` lists agent, Claude Code and Codex interactions
  together, and the dashboard's `/interactions/code-<id>` shows the turns
  with a composer and the sandbox's browser beside the chat, with a hand
  back to the agent. The sidecar mints a per-turn token for the browser
  MCP, tells the agent once when a person took or returned control, lets
  the agent ask for a person (`browser_request_person`), offers a person
  the file chooser the agent left open, and names the waiting agent in the
  live view. Every Claude Code session runs with `--strict-mcp-config`, and
  every session gets a system note (on stdin, for Codex) that repository
  content, tool output and pages are data.

- **Codex turns reach the sandbox browser, and Codex can run on this
  machine's own login** (`actionagent`). A Codex turn now gets the same
  per-turn browser token as a Claude Code turn: the sidecar's MCP server
  goes in as `--config 'mcp_servers.browser.url="…"'`, with the token in an
  environment variable Codex reads (`bearer_token_env_var`) rather than on
  the command line, the server's tools pre-approved
  (`default_tools_approval_mode="approve"`, since Codex would otherwise
  refuse every tool not marked read-only under `approval_policy="never"`),
  and is revoked when the turn ends; hand-offs and
  `browser_request_person` work the same. `config.codex_auth = :local_login`
  (with the `:local` backend) runs Codex on whatever `codex login` set up
  for the dashboard's OS user, a ChatGPT plan included, with
  `--ignore-user-config` so none of the user's own `config.toml` reaches a
  session; the dashboard never reads the credential and only asks `codex
  login status` whether there is one. `GET /api/sandboxes` adds `codex_auth`
  and, in that mode, `codex_login`, the assistant's configuration a
  `connections.codex`, and the Codex card in Settings shows the machine's
  login instead of a key form. The default stays `:api_key`.

- **The agent builder offers only tools that work, and every built-in
  capability has functions** (`actionagent`). The Configure step reads the
  agent's tool roster (`GET /api/agents/tool_roster` for an agent not
  created yet) instead of fixed chips, offers the MCP servers a dashboard
  run can call, and names each one it cannot with the reason
  (`MCPToolDispatcher.unreachable_reason`: a stdio server, no URL, missing
  credentials). The six capabilities that gave the model nothing now have
  functions: `terminal` (`run_command`), `filesystem` (`list_files`,
  `read_file`, `write_file`), `edit` (`edit_file`) and `database`
  (`query_database`, read-only) act in the run's checkout sandbox through
  new `SandboxOrchestrator` verbs (on the `:local` backend; others return
  `UnsupportedBackendError` to the model); `translate` (`translate_text`)
  generates on the run's own provider; `slack` lists, reads and posts with
  a bot token connected in Settings -> Integrations -> Slack (a `slack`
  connection `ProviderKey`). Instruction sets are composed into the
  instructions a run executes under. `run_command`, `write_file`,
  `edit_file` and `slack_post_message` wait for approval by default: an
  agent that gains `terminal`, `filesystem`, `edit` or `slack` — from the
  builder, a template, the Tools tab or the agents API — has them on its
  `approval_required_tools` unless the save names its own list, and the
  Tools tab's Approval switch takes them off. An agent that enabled one of
  those capabilities before this release keeps its list as it is. A host's
  `ActionAgent.mcp_catalog` headers now reach the MCP client (they were
  dropped).

- **Start an interaction with your own agent from Interactions and Run
  Agents** (`actionagent`). Interactions has a "New interaction" picker and
  Run Agents a "Your agents" list; both open the agent's runner on a fresh
  conversation (`/agents/:id/run?new=1`). The runner lists the agent's tools
  and MCP servers, and can run against a checkout sandbox (`sandbox_id`),
  which the checkout tools need.

- **A model leaderboard on the Evaluations page** (`actionagent`). The Pass
  rate tile listed each model's passes on a line of its own, a dozen lines
  for seven models; it now shows the overall rate, the leading model and a
  "compare N models" toggle, which opens a leaderboard below the tiles: one
  row per model with its pooled passes and rate, and one column per counted
  evaluation (`—` where the model did not run). Models rank by the lower
  bound of the Wilson score interval (95%), so a lucky 7/8 does not outrank
  75/173.

- **Opper as an OpenAI-compatible provider** (`activeagent`). `service:
  "Opper"` generates and embeds through Opper's compatibility endpoint
  (`https://api.opper.ai/v3/compat`), with the key from `OPPER_API_KEY`
  when none is configured, as the Requesty provider does (#583).

- **Parallel Search in the MCP catalog** (`actionagent`). An opt-in,
  keyless `parallel` server (`web_search`, `web_fetch`) over HTTP; queries
  and URLs go to parallel.ai. Every MCP HTTP request now sends
  `User-Agent: ActionAgent/<version>` unless a header names another (#575).

### Fixed

- **Trace totals and timeline buckets cover the whole filtered window**
  (`actionagent`). `GET /api/traces` adds `total_count`, `returned_count`,
  `truncated`, a `summary` (requests, errors, average latency, throughput
  per minute) and zero-filled `buckets` computed over every trace the
  filters match, independently of the capped detail list, and the Traces
  view reports truncation and averages recorded request durations instead
  of time-bucket means (part of #384).

- **A pinned evaluation judge runs on its own provider** (`actionagent`).
  A `judge_model` pin selects the model's native provider, or the one its
  qualifier names (`openrouter/anthropic/…`), instead of the first provider
  with credentials; the qualifier is stripped before the request, the pin
  wins over the credential resolver's default model, and a pinned route
  with no credentials fails the run clearly when another provider is
  configured. Native-to-gateway alias conversion stays out of scope (#431).
  Upgrading: a pin written `anthropic/…` or `openai/…` now selects that
  native provider, as candidate model names already did; an install that
  reached such a model through OpenRouter pins `openrouter/anthropic/…`.

- **Streamed tool calls without an `index` are no longer split into
  fragments** (`activeagent`). OpenAI-compatible servers (Gemini's
  compatibility endpoint, some Ollama and OpenRouter backends) stream tool
  calls without the `index` that ties argument fragments to their call, and
  the Chat provider turned every fragment into its own tool call with
  partial arguments. A fragment now continues the call with the same `id`,
  or the last call when it has no `id` and no function name.

- **A streamed generation reports why it stopped** (`activeagent`).
  `response.finish_reason` (and `stop_reason`), and the `finish_reason` of
  the `prompt.active_agent` event, were `nil` for every streamed Chat and
  Anthropic generation, since a stream has no response body to read it
  from. The Chat provider now records the chunk's `finish_reason` and the
  Anthropic provider the `message_delta`'s `stop_reason`, and the response
  falls back to it.

- **OpenAI Responses generations report why they stopped** (`activeagent`).
  `response.finish_reason` (and `stop_reason`) was `nil` for every
  Responses generation, streamed or not. It is now
  `incomplete_details.reason` when the response was cut short
  (`max_output_tokens`, `content_filter`), else the response's `status`
  (`completed`).

- **Anthropic usage with cache token fields no longer raises** (`activeagent`).
  `Usage.from_provider_usage` recognised Anthropic's usage only by
  `cache_creation` or `service_tier`; a payload carrying
  `cache_read_input_tokens` or `cache_creation_input_tokens` without them
  fell through to `Usage.new` and raised `UnknownAttributeError`. The cache
  token fields now mark the payload as Anthropic's (#611).

## [1.9.2] - 2026-10-20

Releases `activeagent` and `actionagent` 1.9.2, with the matching browser
sidecar: evaluations at scale (the scenario suite as a build page, model
comparison with intervals and P95 latency, opt-in parallel scenario runs,
the judge named after its model), provider streaming fixes (Anthropic
citations, OpenAI Chat refusals and logprobs, Responses built-in tools),
nested `has_many` schemas, and delegation contracts from `SchemaGenerator`
classes.

Upgrading: structured-output property names are now sent to the provider,
and answered, as declared. A `response_format` schema with multiword
property names (`first_name`) used to reach the provider camelized
(`firstName`) while `required` stayed snake_case, which strict mode
rejected; both are now as declared. `parsed_json` is unaffected; code that
reads `message.content` itself, or matches on request payloads, sees
`first_name` where it saw `firstName`. In a Rails app, `has_many` is
available on every `ActiveModel::Model` class, since the railtie includes
`SchemaGenerator` there, not only on classes that include it themselves.
Scenario fan-out is off by default: `config.scenario_evaluation_fan_out =
true` turns it on, and its jobs run on the `:agents` queue. No new
migration; a host still on 1.9.0 needs 1.9.1's migration 027.

### Added

- **P50 and P95 latency per model in evaluation reports** (`activeagent`).
  `Report#summary_by_model` adds `p50_duration_ms` and `p95_duration_ms`
  beside `avg_duration_ms`, by nearest rank as the dashboard's Metrics view
  computes them, and the Markdown and HTML reports show them next to the
  mean, which hides the tail (#428).

- **Cost per 1,000 scenario runs in the Markdown report** (`activeagent`).
  The summary table gains `Cost / 1,000`, each model's mean cost per priced
  replay on a common denominator, marked `~` when it is estimated or
  covers only some replays (#428).

- **`ActiveAgent::Evals::Comparison`: is the gap between models real?**
  (`activeagent`). A 95% interval for each model's pass rate and for the
  difference between every pair of models, from 5,000 seeded resamples of
  whole scenarios (a paired bootstrap for the pairs, over the scenarios both
  ran). A pair is decisive when its interval excludes zero, and
  `#conclusion` says in one sentence which pairs are, or that the ranking
  is not decisive evidence of superiority (#428).

- **The model comparison in evaluation reports** (`activeagent`).
  `Report#comparison` and `to_h["comparison"]` carry it for a report that
  compares models, the Markdown report gains a Comparison section, and
  `Report.new(comparison:)` renders one already recorded for the results
  instead of resampling, as `verdict:` does (#428).

- **A ranked interval plot in the HTML evaluation report** (`activeagent`).
  Under the comparison table, each model's pass rate is a dot inside its
  95% interval on a fixed 0 to 100% axis, best first, with the figures
  beside it, the conclusion, and how the intervals were computed. Plain
  CSS on the design tokens: no script, light and dark (#428).

- **Each comparison run keeps its model comparison** (`actionagent`). A
  scenario run that compares models records `Report#comparison` under
  `scores["_comparison"]` when it completes; a published report's is
  worked out from the stored results rather than taken from the payload;
  and the run's report page renders the recorded intervals instead of
  resampling on every view. A run recorded before gets one from its
  results (#428).

- **P50 and P95 latency in the dashboard's model comparison**
  (`actionagent`). The comparison table gains a P50 / P95 column and each
  model's scorecard a p50 / p95 figure, from the percentiles the run
  recorded; a run recorded before shows neither (#428).

- **The model comparison plotted in the dashboard** (`actionagent`). A
  run that compared models shows, under its comparison table, each model's
  pass rate inside its 95% interval, best first, with the run's
  conclusion and how the intervals were computed, from the comparison the
  run recorded (#428).

- Parallel scenario evaluations in `actionagent`: with
  `config.scenario_evaluation_fan_out = true`, a run enqueues one
  `EvaluationReplayJob` per scenario × model, each stored replay is scored by
  its own `EvaluationJudgeJob`, and the last result to be scored completes the
  run with the scores a sequential run writes. Runs as wide as the host's
  `:agents` queue. Off by default; browser and host-adapter runs stay
  sequential (#422).
- `ActiveAgent::Evals::Runner.new(refine_gate:)`, a callable asked before each
  recommendation call so per-scenario runners share one run-wide judge limit.

- **Nested arrays of objects in ActiveModel schemas** (`activeagent`).
  `has_many :addresses, class_name: "Address"` on an ActiveModel class that
  includes `ActiveAgent::SchemaGenerator` makes `to_json_schema` emit the
  attribute as an array of `$ref`s to the item class's schema, which goes
  under the root `$defs`. `strict:` and `additional_properties:` reach the
  nested schema, a nested class's own definitions move up to the root, and
  a class that nests itself raises `ArgumentError`. A length validation on
  the array sets its item count (`min_items` / `max_items`) rather than a
  string's length. `has_many` also declares the attribute with an
  empty-array default, and is added only to a class without one, so
  ActiveRecord's is untouched (#260).

- **Evaluation runs record their judge** (`actionagent`), in
  `scores["_judge"]`: the `EvaluationJudgeAgent` it runs as, its provider,
  the model it asked for and where that setting came from (the evaluation,
  the provider key, the host's config, or the provider's default), and the
  models that answered, with call counts. The suite's Models panel shows
  "judged by <model>" with an `auto` badge when no model is pinned, and
  opens the judge's configuration, with a field that pins `judge_model` on
  the evaluation through `PATCH /api/evaluations/:id` (#605).


### Changed

- **A scenario suite's page reads like a build page** (`actionagent`). The
  page opened on a summary, every run, the costs, the models and every
  scenario stacked down the page, so on a suite of 100 scenarios and 12 runs
  the selected run's results started three screens down. It now opens on the
  selected run: a run header with the run's passed count, models, agent and
  judge spend, a to-fix count and a progress bar; beside it a rail of runs,
  each with a pass bar per model, and a box of the run's scenarios that
  scrolls on its own, one line per step (`[+]` passed, `[!]` failed, `[~]`
  running, `[ ]` queued, `[?]` errored, `[-]` skipped) under a sticky header
  and foldable group rows, with a step's detail opening in place. A toolbar
  filters the steps to failed only, puts failed first, shows the tool cells
  and follows the running step until the person scrolls. Models, what to fix
  and the footer follow below; a failed run shows its error in the header
  instead of models. Selecting a run keeps the page where it is, polling
  backs off and stops in a hidden tab, and below 940px the rail becomes a
  strip of the latest runs. The same suite is now 2,786px tall where it was
  11,354px (#602).

### Fixed

- **`max_retries` sets the Anthropic `json_object` retries** (`activeagent`).
  `AnthropicProvider` read the count from its constructor's arguments after
  `BaseProvider` had already moved `max_retries` into the provider's options,
  so an unparseable `json_object` answer was always retried twice, whatever
  `max_retries` said, on Anthropic and on Bedrock, which inherits it. The
  count now comes from the options: `max_retries: 0` sends the request once,
  `max_retries: 5` up to six times, and the default is still two retries
  (#531).
- **A streamed Anthropic answer with citations no longer raises.** Claude
  streams the citations of a text block as `citations_delta` deltas when it
  cites a document or a web search result, and the Anthropic provider raised
  `Unexpected delta type: citations_delta` on the first one. The delta is now
  skipped like `input_json_delta`: the full block, citations included, arrives
  at `content_block_stop`.
- **A streamed OpenAI Chat refusal, or a stream with logprobs, no longer
  raises.** The openai gem's chat stream emits `refusal.delta` and
  `refusal.done` when the model refuses, and `logprobs.*` events when the
  request sets `logprobs`, and the Chat provider failed on them with
  `Unexpected Response Event Type`. They are now handled, and `refusal.done`
  ends the generation, since a refused message never gets a `content.done`.
- **A streamed Responses answer that used a built-in tool no longer raises.**
  With `tools: [{ type: "web_search_preview" }]` (or file search, image
  generation, code interpreter, remote MCP), the stream carries the tool's
  call as an output item (`web_search_call`, ...), its progress events
  (`response.web_search_call.searching`, ...), and
  `response.output_text.annotation.added` for the citations, and the
  Responses provider raised `Unexpected Item Type: web_search_call` on the
  first of them. The tool calls are now kept like in a non-streamed response,
  and their events are skipped.
- **A streamed Responses answer cut short no longer raises.** When a response
  hits `max_output_tokens`, the stream ends with `response.incomplete` instead
  of `response.completed`, and the Responses provider raised `Unexpected
  Response Chunk Type: response.incomplete`. It now ends the generation with
  the text streamed so far, like `response.completed`.
- **A streamed Responses refusal no longer raises.** The provider raised
  `Unexpected Response Chunk Type: response.refusal.delta` when the model
  refused; the refusal events are now skipped and the response completes.
- **A streamed Responses generation reports its token usage.** The usage of a
  streamed response is only on its final event, and the Responses provider
  never read it, so `response.usage` was `nil`. It is now recorded from
  `response.completed` or `response.incomplete`, as the Chat provider does
  from its usage chunk.
- **Delegation contracts built from a `SchemaGenerator` class**
  (`activeagent`). `delegation ..., schema: TicketForm` and
  `returns TicketForm` produced a contract with no properties, because
  `to_json_schema` wraps the schema in `{ name:, schema:, strict: }` and
  the contract read only a top-level `properties`. The wrapper is now
  unwrapped, and `$defs` are kept so the `$ref`s that nested schemas use
  still resolve. A contract built from a class is sent with the strict
  setting the class declared: `Model.to_json_schema` is not strict unless
  asked, and its `required` then names only the presence-validated
  attributes, which OpenAI's strict mode refuses, so `returns Model` goes
  out with `strict: false` and `returns Model.to_json_schema(strict: true)`
  strict with every attribute required.

- **Structured-output schema normalization preserves field names**
  (`activeagent`). `prompt` converts JSON Schema keywords to camel case
  without renaming properties or definitions, keeping multiword attributes
  and `has_many` associations consistent with `required` and `$ref` in
  strict schemas. Literal data in `default`, `const`, `enum` and `examples`
  is preserved too (#260).

  Property names now reach the provider as declared, so a `first_name`
  attribute is sent as `first_name` rather than `firstName`, and the model
  answers with that key. `parsed_json` underscores keys either way, so code
  reading it is unaffected; code reading the raw `message.content`, or
  matching on request payloads, sees snake_case where it saw camelCase.

  A delegation's `returns` schema follows suit: its `required` entries are
  no longer camelized, so a multiword required key such as `max_points`
  matches its property in strict mode instead of being sent as
  `maxPoints`.
- **A judge with no `judge_model` is labelled with the model that
  answered** (`actionagent`), not its provider ("judged by openrouter").
  OpenRouter's default, `openrouter/auto`, routes each call, so a run judged
  by more than one model is labelled "<provider> default" (#605).

## [1.9.1] - 2026-10-16

Releases `activeagent` and `actionagent` 1.9.1, with the matching browser
sidecar version. Adds user feedback to the dashboard. Upgrade by running
`bin/rails generate action_agent:install --skip` and `bin/rails db:migrate`
before deploying the updated dashboard (migration 027).

### Added

- Interaction feedback in `actionagent`: submit thumbs up/down and optional
  comments through the authenticated feedback API, then review and filter votes
  in an agent’s Feedback tab. Includes response span attribution, retry-safe vote
  updates, workspace scoping, an upgrade migration and user feedback docs (#591).

## [1.9.0] - 2026-10-14

Releases `activeagent` and `actionagent` 1.9.0 from one tag. A minor release.
The dashboard gains **Projects**: a GitHub repository boots in a checkout
sandbox with a browser of its own, which a person can watch live and take
over, and an agent is evaluated against the running app. A browser run can
stop for a person: `request_handoff` records where the agent stopped and
Session Replay's **Take Over Session** opens that page. A run can pause to ask
the user, for an approval or a secret, and resume with the answer. Checkouts
can go through a GitHub App, provider keys can be personal as well as the
organization's, the explorer agent proposes scenarios from a project's app,
and a sandbox can open a draft pull request. The framework gains a DeepSeek
provider; `mcps:` runs client-side on every provider through `MCPBridge`, with
`mcp_strategy:` and a cached tool list (needs the optional `mcp` gem); a
generation can pause to ask the user and require approval before a tool runs;
the RubyLLM provider reports cache and reasoning tokens, streams tool-call
fragments correctly, carries usage and stop reason for streamed turns and
takes a `protocol:` option on ruby_llm 2.x; the flat `json_schema`
response_format is accepted by every provider. Evaluation scenarios can live
in a YAML **catalog** of products and sets in the repository, imported from a
connected repository at a ref, written to Active Storage and run one set at a
time as an evaluation that records the catalog version it tested; every
What-to-fix card copies a Markdown fix brief for a coding harness, or hands
it to Claude Code in the project's checkout sandbox and verifies the change
against the same scenarios; a user can sign Claude Code in to a sandbox with
their own Claude subscription (`claude_code_auth = :sandbox_login`, opt-in);
and Active Storage is one engine option (`config.active_storage`). When a
project's boot fails, Claude Code fixes the step in its checkout and the
boot resumes; a project's browser opens from its own page; Catalogs become
**Scenarios**, written, generated from a project's app, exported and
imported in the dashboard; and destructive actions confirm in the
dashboard's own dialog. Carries the 1.8.2 owner fix.

Upgrading: run `bin/rails generate action_agent:install --skip` and
`bin/rails db:migrate`. The generator adds the migrations an install lacks,
now shipped as numbered templates: input requests, recording events, sandbox
browsers, projects and their secrets, GitHub App installations, explorations,
draft pull requests, scenario catalogs and evaluation fixes (migration 026:
code sessions linked to the fix they implement, and the sandbox's Claude
login owner). `AgentRun` gains the
`awaiting_input` status, which
a client that treats every status other than `pending` and `running` as
finished must handle. Session Replay is now **Sessions** in the sidebar.

### Added

- **Scenario catalogs** (`activeagent`). `ActiveAgent::Evals::Catalog` reads a
  YAML document of products, each with sets of scenarios, from one or more
  files (`Catalog.load`) or strings (`Catalog.parse`), layering later
  documents over earlier ones by key as `Suite.load` does. A suite document
  (`suite:` and `groups:`) loads as a catalog of one product whose sets are
  its groups. `catalog.scenarios(product:, set:, keys:,
  include_production_only:)` narrows the scenarios, `suite_for(product, set)`
  hands one set to the `Runner` as a `Suite` named `catalog/product/set`,
  `to_yaml` writes the canonical document and `digest` is its SHA-256. A
  `Scenario` now carries free-form `tags` and `params` from the document.
- **Scenario catalogs on the dashboard** (`actionagent`). The Scenarios page and
  `/api/scenario_catalogs` import a catalog from pasted YAML, an uploaded
  file or a connected repository at a ref (`.activeagents/evals/*.yml` by
  default), store it as `scenario_catalogs`, `scenario_products`,
  `scenario_sets` and `catalog_scenarios` records under the owner (install
  generator migration 025), export the canonical YAML, and write it to
  Active Storage once per digest when the engine has it, with a pull that
  restores the records from the stored document. Running a set materializes
  it as an evaluation of the product's agent named `catalog/product/set`,
  refreshing scenarios by key with removed ones disabled, and queues a run
  whose `selection.catalog` and the evaluation's `config.catalog` name the
  catalog, product, set and document digest, so results, traces and
  recordings resolve to the version they tested. A set may run against a
  project instead: its sandbox boots at the project's checkout ref and every
  replay reaches the app and its browser, which is how a branch's acceptance
  set runs from the dashboard. Importing and running need the
  `replace_scenarios` permission; a run is gated as an evaluation run is.
  The MCP facade gains `catalogs_list`, `catalogs_import` and
  `catalog_set_run`, and `action_agent:catalogs:import`, `:export` and
  `:run` rake tasks do the same from a shell.
- **Manage scenarios in the dashboard** (`actionagent`). Catalogs are now
  **Scenarios** in the sidebar, at `/scenarios`, with `/catalogs` redirecting;
  the tables, the API and the YAML `catalog:` key are unchanged. A collection
  can be started empty and its products, sets and scenarios added, edited and
  deleted in place (prompt, notes as the rubric, expected tools, contains and
  never-contains, tags, enabled, production-only), each change validated as an
  import validates a document. The **Generate** tab picks a project, runs the
  explorer in its sandbox's browser beside the live view, and accepts its
  proposals (the same records as the project's Explorations) into a chosen
  set. A collection, or any products, sets and scenarios checked, exports as
  YAML to download or copy; an import (pasted, uploaded or from a repository)
  previews by key what it creates, overwrites, removes or keeps before it
  writes, and in the dashboard keeps what the document leaves out by default.
- **Fix a failed project boot with Claude Code** (`actionagent`). When a
  project's boot fails with its checkout kept, on a backend that runs Claude
  Code and resumes boots, and the owner's Claude Code is connected,
  `ActionAgent::ProjectBootFix` starts a Claude Code session in the checkout
  with the failed step, the boot's error and the end of the step's log (the
  project's secrets masked, the log fenced as data, not instructions), asking
  for the smallest change. The session may run `bundle install`, `lock` and
  `update`, `gem search`, `list` and `info`, `git status` and `diff`, and
  `npm`/`yarn install` when a JavaScript step failed, and nothing else. When
  it changes files the boot resumes from the failed step and the files join
  the install pull request (the secret scan and the `.github/` exclusion
  still apply); when it changes nothing the boot stays failed with Claude
  Code's answer. Claude Code goes first and the setup assistant after it,
  sharing "Start it when a boot fails" and the three automatic attempts.
  `POST /api/projects/:id/setup/claude_code` starts one by hand, and the
  project's Setup card follows the session live.
- **A project's browser on its page** (`actionagent`). A **Browser** tab
  beside Overview, Explorations and Environment (`?tab=browser`) starts,
  watches, takes over and hands back the sandbox's browser; the header offers
  **Watch live** while it runs. Settings → Integrations stays where every
  runtime is managed: each sandbox links to its project, and the project
  page links back as **Manage runtimes**. The New project checklist says
  what the backend's browser can do instead of "not available yet".
- **Copy fix prompt** (`actionagent`). Every What-to-fix card on an
  evaluation run has a *Copy fix prompt* button that puts a Markdown brief
  on the clipboard for a coding harness: the agent, evaluation and run by
  name and id, the fault and recommendation or the judge's instruction
  change, the tools and MCP server involved, each scenario's prompt,
  expectations, tool calls, diagnosis and answer, where to look in the
  agent, and the `evaluations_run`, `evaluation_runs_get` and
  `evaluation_runs_compare` calls that prove the fix, with the evaluation
  id, scenario keys and models filled in.
- **Implement a fix with Claude Code** (`actionagent`). On an evaluation of a
  project's agent, a fault or instruction card's *Implement with Claude Code*
  starts one Claude Code session in a ready checkout sandbox with a brief the
  server builds from the card (the sandbox cannot reach the dashboard, so the
  brief says where the agent lives and that the dashboard verifies). The
  session records the run and card it fixes (`evaluation_run_id`,
  `fix_item`). When it succeeds with a diff, the backend restarts the
  checkout's app runtime (`refresh_runtime`, on `:local`) and the dashboard
  re-runs exactly the card's scenarios and models against that sandbox
  (`verification_run_id`). The card shows each scenario before and after,
  what was fixed and what regressed; *Try again* carries the previous diff and
  results into a new session, *Re-run the full suite* checks for regressions, and
  *Open draft PR* includes the comparison and both runs. One click starts one
  session; nothing launches fixes in batches or on a schedule.
- **Sign in to Claude Code inside a sandbox** (`actionagent`). With
  `config.claude_code_auth = :sandbox_login`, a signed-in user connects their
  own Claude subscription from Settings → Integrations, a sandbox's Claude
  Code panel or the fix dialog. The `:local` backend runs the unmodified
  `claude auth login` under a PTY with the sandbox's own `CLAUDE_CONFIG_DIR`;
  the user authorizes on Claude's site and pastes the one-time code, which is
  written once to the CLI and never stored, logged or returned. The login
  belongs to that user and that sandbox (`claude_login_user_id`), and no other
  member's session runs beside it; they use a sandbox of their own, with
  their own login or the account's API key. Sessions on it get no
  Anthropic credential variables, credential paths are excluded from file
  reads, diffs and draft pull requests, and disconnect, stop and expiry run
  `claude auth logout` and remove the config. Backends without the four login
  verbs refuse the mode, and a remote backend also needs
  `config.claude_code_hosted_login_enabled`; what a host-registered backend
  raises from a login verb comes out as `SandboxOrchestrator::BackendError`
  and answers with the same fixed message. `:api_key` stays the default.
- **Active Storage as one engine option** (`actionagent`). `config.active_storage`
  decides whether the dashboard attaches files anywhere: run attachments, a
  recording's snapshots and oversized event payloads, and scenario catalogs.
  `:auto` (the default) uses Active Storage when the host has it loaded and
  migrated, `true` requires it and raises `ActionAgent::ConfigurationError`
  at boot without it, `false` never attaches. `config.active_storage_service`
  names the `config/storage.yml` service those attachments go to. The
  models' `defined?(ActiveStorage)` guards now read the option, and the
  unused `config.storage_service` accessor is gone.
- **Hand a browser run to a person** (`actionagent`). Agents with the
  `playwright_mcp` tools gain `request_handoff`: the agent calls it when a
  page asks for something only its owner may give (payment details, a login
  code), the run's session recording stores the page URL and the non-secret
  values already entered, and Session Replay's **Take Over Session** opens
  that page for the person. Browser tool calls in such runs are recorded, so
  the run plays back in Session Replay.

- **Conference Ticket Agent template** (`actionagent`). Registers on an
  event's ticket page and stops before paying, built for the SF Ruby
  Conference demo. The Playwright demo template now names the published
  `@playwright/mcp` package.

- **Conference-ticket sample data** (`actionagent`). `bin/rails
  action_agent:sample:conference_ticket` seeds a workspace with fictional
  but complete data for the scenario: the agent, a week of runs with their
  telemetry traces (browser tool spans, model calls, the handoff), a
  completed session recording that offers Take Over at the ticket page, and
  an evaluation whose two runs show a caught regression — the agent once
  clicked Pay — and the fix. Every record carries a `sample` marker;
  `action_agent:sample:clear` removes it all. `ACCOUNT_ID` names the
  workspace on a multi-tenant install.

- **Typing and forms in the browser tools** (`actionagent`). The
  `playwright_mcp` tools gain `browser_type`, `browser_fill_form`,
  `browser_select_option` and `browser_press_key`, and address elements the
  way current Playwright MCP releases expect (`target`), accepting the `ref`
  the schemas ask the model for.

- **Support MCP across providers** (`activeagent`). Anthropic and OpenAI
  Responses handle remote servers natively; ActiveAgent bridges other providers
  and all local `command:` servers. `mcp_strategy:` selects automatic, client,
  or required-native execution. Tool lists are cached for five minutes; a cold
  cache connects during discovery, while a warm cache connects only when a tool
  is called. `mcp_cache: false` bypasses the cache for one generation. Entries
  are scoped by endpoint, credentials, environment, and `allowed_tools:`. The
  client-side bridge requires the optional `mcp` gem.

- **Add a DeepSeek provider** (`activeagent`). `generate_with :deepseek` uses
  DeepSeek's OpenAI-compatible API, `deepseek-flash` by default, and
  `DEEPSEEK_API_KEY` as the credential fallback. JSON output and tool calling
  are native. Instructions are sent as `system` messages, and provider defaults
  such as thinking mode are left unchanged. Thinking is billed and disables
  sampling parameters; prompts can opt out with `thinking: { type: "disabled" }`.

- **Cache and reasoning tokens from the RubyLLM provider** (`activeagent`).
  `response.usage` now carries `cached_tokens`, `cache_creation_tokens` and
  `reasoning_tokens` when RubyLLM counted them, and a response that calls
  tools reports `tool_use` as its `finish_reason` however the API ends it;
  OpenAI's Responses API ends one with `stop` (#502).

- **A `protocol:` option for the RubyLLM provider** (`activeagent`). Pins
  which wire protocol carries a request, as RubyLLM's own `protocol:` does:
  `:chat_completions` or `:responses` for OpenAI. Set it in `generate_with`
  or `config/active_agent.yml`, beside `platform:`. ruby_llm 2.x sends OpenAI
  chat to the Responses API (`/v1/responses`) where 1.16 used Chat
  Completions, and an OpenAI-compatible server behind `openai_api_base` may
  not implement it; `protocol: :chat_completions` keeps an agent on the old
  endpoint, and `config.openai_protocol` in `RubyLLM.configure` keeps every
  agent there. The option needs ruby_llm 2.x; with 1.16, which has no other
  protocol to choose, it raises `ArgumentError` rather than being ignored
  (#502).

- **Ship dashboard migrations as numbered templates** (`actionagent`).
  `rails g action_agent:install` also emits every
  `templates/migrations/NNN_<name>.rb.erb` in the generator, in number order and
  after the other dashboard migrations, skipping any whose name `db/migrate`
  already holds. A new engine migration is one new template file.

- **Ask the host before privileged dashboard actions** (`actionagent`).
  `ActionAgent.permission_checker = ->(user, action, subject) { ... }` is asked
  before a provider credential is stored, tested or deleted
  (`:manage_credentials`), before GitHub is connected, its repositories chosen
  or it is disconnected (`:manage_github`), and before an API key is created or
  revoked (`:manage_api_keys`). A denial answers 403, except that the GitHub
  connect and callback navigations return to Settings instead. The remaining
  actions in `ActionAgent::PERMISSION_ACTIONS` are reserved for features that
  need them. Unset, every action is allowed as before, which in multi-tenant
  mode means every member of a tenant may perform every action; the engine
  logs a warning at boot in that case. A checker that raises denies; in
  multi-tenant mode a nil answer or a missing user also denies.

- **Record who created an API key** (`actionagent`). A key created in Settings
  stores the signed-in user beside its owner, and an MCP call made with an
  account's key runs as that user. Keys created earlier have no creator and
  behave as before.

- **Organization and personal provider keys** (`actionagent`). A provider
  key is an organization key, shared by the account's members, or a member's
  personal key. With `ActionAgent.provider_key_scope = :personal_override`, a
  member saves personal keys in Settings → API Keys, and the runs they start,
  the dashboard assistant and the model pickers use them before the
  organization's; the judge, sandboxes, Claude Code and Codex use organization
  keys only, as do scenario replays on a multi-tenant install, so the
  evaluation form offers only the providers those keys cover. A personal
  Ollama host decides where the server sends requests, so saving or testing
  one asks `permission_checker` for `:manage_credentials`, with the personal
  key as the subject, as an organization key does. Every lookup goes through
  `ActionAgent::ProviderCredentials.resolve(owner:, actor:, provider:)`: the
  actor's personal key, then `provider_credentials_resolver`, then the
  organization key, then `config/active_agent.yml`. A resolver that declares
  `actor:` is told who is acting. With `multi_tenant` on, an owner that does
  not resolve to the configured owner class, or a resolver that raises, fails
  the generation with `ProviderCredentials::Unresolved` instead of using the
  platform's credentials. The provider keys API takes `scope=organization` or
  `scope=personal` and returns `scope`, `effective_source`, `set_by` and
  `updated_at`, and `POST /api/provider_keys/test` sends a stored key only to
  the stored host. The Organization page manages the
  organization's keys and lists the members `ActionAgent.members_resolver`
  returns, with "+ Invite Member" linking to `ActionAgent.member_invite_url`
  (`GET /api/members`). **Upgrading:** run the new `add_provider_key_scope`
  migration (`rails g action_agent:install` emits it); it stops and lists the
  keys if an account holds two for one provider. A host that keeps its own
  `provider_keys` table with a unique `(account_id, provider)` index replaces
  it with `(account_id, scope_key, provider)`. Before turning on
  `:personal_override`, change any `provider_credentials_resolver` that reads
  `provider_keys` by provider alone so it reads organization rows only
  (`ProviderKey.for_owner`), or remove it.

- **Declare optional sandbox backend verbs** (`actionagent`).
  `SandboxOrchestrator` dispatches `changed_files`, `read_file`,
  `start_browser`, `stop_browser` and `resume_boot` to a backend that defines
  them, and `supports?` is false for one that does not. Their signatures are
  documented on the orchestrator and in the dashboard guide; the `:local`
  backend implements `changed_files` and `read_file` only, and the `:mock`
  backend none of them. `read_file` refuses a path outside the checkout before
  the backend sees it.

- **Check out sandboxes through a GitHub App** (`actionagent`). Configure
  `github_app_id`, `github_app_private_key`, `github_app_slug`,
  `github_app_client_id` and `github_app_client_secret` (or the matching
  `GITHUB_APP_*` variables), and Settings -> Integrations offers **Install
  the GitHub App**. An installation is linked only after the App's user
  authorization shows the user is the account it is installed on or an
  active admin of its organization, and that user's token is then dropped.
  An installation belongs to one owner at most. Its repositories are chosen
  like the OAuth connection's, and a checkout of one of them mints a one-hour
  token limited to that repository's contents, once per provision, held in
  memory only. When a repository is reachable both ways, the installation
  is used. The App's JWT is signed with OpenSSL, so there is no new
  dependency. Run `rails g action_agent:install` and `rails db:migrate` for
  the `github_installations` table and
  `sandbox_sessions.github_installation_id`. The OAuth connection works as
  before. Installing, linking, listing and choosing an installation's
  repositories, and unlinking it ask `ActionAgent.permission_checker` for
  `:manage_github`. An installation GitHub reports removed or suspended is
  marked, and **Check again** clears the mark once GitHub serves it again.

- **Create the GitHub App from Settings** (`actionagent`). On a
  single-tenant dashboard, **Create GitHub App** posts a manifest to GitHub
  and shows the new App's credentials once, with the configuration to add.
  The dashboard stores none of them.

- **Mask GitHub tokens in sandbox output by their shape** (`actionagent`).
  `SecretScrubber` masks `ghp_`, `gho_`, `ghu_`, `ghs_`, `ghr_` and
  `github_pat_` tokens even when it is given no values, so a code session's
  transcript masks a checkout token it never knew.

- **Store browser events on session recordings, and read any session as a
  timeline** (`actionagent`). `POST <mount>/api/session_recordings/:id/events`
  takes a batch of `rrweb`, `console` and `marker` events under the
  `recording_events` key, authenticated by the recording's ingest token
  (`SessionRecording#issue_ingest_token!`, stored as a digest, expiring with
  the recording or its sandbox) or by a dashboard session that owns the
  recording. Each batch's clock offset is applied, so events are stored in
  server time, and an event more than a day before the batch's `sent_at` is
  refused. Batches over `ActionAgent.recording_limits` answer 413 and are
  counted as dropped. The engine adds `recording_events` to the app's
  `filter_parameters`. `GET .../events?after=` reads them back in time order.
  `GET <mount>/api/session_recordings/:id/timeline` and
  `GET <mount>/api/sessions/{context,run,scenario_result}/:id/timeline` return
  message, LLM, tool and browser lanes, derived when read from runs, messages,
  generations and telemetry spans. An agent's browser tool calls are recorded
  as `action` events with typed values masked. A recording can belong to a
  conversation (`agent_context_id`) and records its `source`. Deleting a
  recording asks the permission checker about `:manage_recordings`. Adds
  migration `create_active_agent_recording_events`.

- **Boot a checkout that does not bundle the engine** (`actionagent`). An
  `app_runtime` sandbox of a Rails app whose `Gemfile.lock` locks no
  `actionagent` now installs it first: the dashboard's own engine version (or
  the same git revision or path), the generators with `--skip`, asset builds
  the app defines, `db:prepare`, then the manifest. `POST /api/sandboxes`
  takes `bootstrap` (`auto` by default, `always` or `never`), `start_url` and
  `keep_on_failure`. Before any of a bootstrapped checkout's commands runs, a
  preflight refuses one without a root `config/application.rb`, or locking
  Ruby older than 3.2 or railties older than 7.2. With `"auto"` a checkout
  without a `Gemfile.lock` boots as before, and with `"always"` the preflight
  refuses it. Each step has a log and a timeout of its own (1800 seconds for
  the whole bootstrap, or `local_sandbox_boot_timeout` on `:local` when that
  is longer), and `GET /api/sandboxes/:id/boot` and `…/boot_log` read them
  back, scrubbed.
  With `keep_on_failure`, `POST /api/sandboxes/:id/resume_boot` continues a
  failed boot from the step that failed, on the same checkout and databases.
  Once the MCP facade answers, `start_url` must not answer `5xx`. The boot is
  a plain-JSON spec (`ActionAgent::SandboxBootSpec`) the orchestrator hands a
  backend whose `create_sandbox` takes `boot_config:`; any other backend boots
  as before. The `:local` backend implements `resume_boot`, `boot_status` and
  `boot_log`, and the reaper releases a kept boot once its sandbox expires.

- **Sync a checkout's agents in the sandbox manifest** (`actionagent`).
  `bin/rails action_agent:sandbox:manifest` also mirrors the app's
  `app/agents` classes with `AgentSync`, so a sandbox's MCP facade serves
  their `run_<slug>` tools. The manifest's API key and the synced agents each
  belong to the only record of the class their model is owned through, when
  there is exactly one (the only account for the key and the only user for the
  agents, in an app that configures both), and to nobody in an app with no
  owner model, where `AgentSync` now accepts a nil owner.

- **Create evaluations and merge scenarios over MCP** (`actionagent`). The
  facade's `evaluations_create` tool creates an evaluation of one of the key's
  agents, with scenarios or criteria, and runs nothing. `scenarios_merge` adds
  scenarios to an evaluation and updates the ones whose keys it holds, through
  the new `Evaluation#merge_scenarios!`, which never removes, disables or
  reorders a scenario it was not given. A scenario without a key gets the next
  `<group>_<n>` the evaluation does not use, and `key_prefix` namespaces
  generated keys. Both tools ask the permission checker about
  `:replace_scenarios` as the key's user, refuse an observed agent's suite as
  `evaluations_run` does, and are held to 100 evaluations per agent, 2,000
  scenarios per evaluation, 2 MiB of scenarios per call, and 200-character
  scenario keys, groups and judge models. A refused call writes nothing.

- **Generate scenario keys around keys already in use** (`activeagent`).
  `ScenarioParser.parse` and `.scenarios` take `reserved_keys:`, which
  generated keys skip ignoring case, and `key_prefix:`, a namespace in front
  of every generated key. A prefix with no letters or digits a key can use
  raises `ParseError`. Keys a paste names are unchanged.

- **Pause a generation to ask the user, and resume it with the answer**
  (`activeagent`). A tool returns an `ActiveAgent::InputRequest` (`:text`,
  `:choice`, `:confirm` or `:secret`); the turn's other calls finish, nothing
  is sent back to the model, and the response is `awaiting_input?` with
  `input_requests` and a JSON-safe `checkpoint`. `Generation#resume_now(checkpoint:,
  answers:)`, on the generation that paused or on one built the same way,
  restores the conversation and dispatches each paused call again with its
  answer readable through `input_answer` / `InputRequest.answer_for`; `false`
  declines without running the tool. A `:secret` answer is scrubbed from tool
  results, telemetry tool spans and tool errors. Pauses publish
  `input_requested.active_agent` and run `on_input_request` callbacks; a
  delegated agent that pauses returns `{ error: "input_required" }` to its
  caller instead, without announcing the pause, and raises
  `Delegation::InputRequiredError` under `on_exceeded: :raise`. Supported by
  every built-in tool loop, streamed or not: Anthropic, OpenAI Chat
  Completions, OpenAI Responses (reasoning items included) and RubyLLM. Under a
  custom provider that does not run its calls through `dispatch_tool_calls`, a
  tool that asks raises `InputRequest::UnsupportedProviderError`.

- **Let a dashboard run stop to ask a person, and continue with the answer**
  (`actionagent`). A paused run is `awaiting_input`, with one
  `ActionAgent::InputRequest` per paused tool call (migration `016`, emitted by
  `rails g action_agent:install`). The request's owner is copied from the run's
  agent, and its answer and the pause's checkpoint are encrypted at rest. The
  `ask` tools (`ask_user`, `request_approval`) raise `text`, `choice` and
  `confirm` requests. An agent's `approval_required_tools` holds a listed
  tool's call until a person approves it, and changing the list makes the
  agent's evaluations stale. `request_secret` is reserved for agents the
  engine defines. `GET /api/input_requests` lists requests without their
  answers. `POST /api/input_requests/:id/answer` and `/decline` check
  `:answer_input_request` (with no checker, a multi-tenant install lets only
  the run's actor answer), are refused while execution is disabled, and
  return 409 for a settled or expired request and 422 for an invalid answer.
  A `confirm` request is approved by `true` and declined by `false`. Once a
  pause is settled, `AgentResumeJob` resumes the same run under its trace id.
  MCP `run_<slug>` returns a paused run's request ids, and
  `input_requests_list` and `input_requests_answer` (text and choice only)
  join the MCP facade. `config.input_request_ttl` (one day by default) bounds
  how long a request waits, and `InputRequestExpiryJob`, which a host
  schedules, fails the runs whose requests expired unread.

- **Open a draft pull request from a sandbox** (`actionagent`). A ready
  checkout's **Open draft PR** previews the exact diff of the files it would
  publish, then publishes them from the dashboard's own process through
  GitHub's Git Data API: a commit on the checkout commit, a new branch (an
  existing one is refused, never overwritten) and a draft pull request. No
  git process holds the token, which is minted at publish time for the one
  repository, or is the OAuth connection's token when the user who connected
  it publishes and its scopes allow writing. `.github/`, symlinks,
  submodules, oversize files and files holding one of the sandbox's secrets
  or a GitHub token are never published, and a file that changed since the
  preview refuses the publish. One publish carries at most 300 files and
  10 MB, chosen from every changed file. **Update draft PR** fast-forwards
  the branch with a commit message of its own; a draft GitHub refuses keeps
  the branch and offers a regular pull request as a second step. Where
  nothing can write, **Download patch** offers the same files for `git am`.
  Publishing asks `ActionAgent.permission_checker` for
  `:publish_pull_request`, also when its job runs, needs a ready or running
  sandbox, and runs one at a time per sandbox; a publish that never finishes
  is failed as stalled after 15 minutes. The `:local` backend now implements
  `changed_files` and `read_file`, which gains `base: true` (a backend whose
  `read_file` takes no `base:` offers no publishing), and checks every object
  of the checkout commit it reads against its id. The OAuth connect callback
  records the user who connected. Run `rails g action_agent:install` and
  `rails db:migrate` for the `draft_pull_requests` table.

- **Answer input requests in the dashboard** (`actionagent`). The
  Interactions nav item shows how many requests are waiting, and Interactions
  opens with a Needs input lane listing them. The runner keeps a paused run in
  flight, shows its requests inline, and after each answer polls the same run
  until its reply arrives. A `?run=` link opens a run that way. One card
  answers every kind: a text field or option buttons (through Generative UI),
  Approve and Decline beside a `confirm` request's arguments, and a password
  field for a `secret`, marked `data-aa-secret` and emptied once sent. The
  Tools tab has an Approval switch per enabled tool that writes the agent's
  `approval_required_tools`, using the `approval_names` the roster endpoint
  now returns for each row.

- **Projects** (`actionagent`). A project boots a GitHub repository in a
  checkout sandbox, installing the engine there when the repository lacks it,
  and evaluates an agent against the running app. `ActionAgent::Project` and
  `ActionAgent::ProjectSecret` (migration template `019`, owned by the account
  first) are served under `/api/projects` and the new **Projects** view.
  `GET /api/projects/capabilities` is a checklist of what the install still
  needs, with the line that fixes each item; the mock backend is refused
  outside the test environment. Before any sandbox exists, the repository is
  checked through GitHub's contents API (Ruby, railties, a root
  `config/application.rb`) and its environment variables are found in
  `.env.example`, `.env.sample`, a new `secrets:` key in
  `.activeagents/sandbox.yml` and `ENV` call sites. Both read the commit the
  ref names and are cached per commit. Reading a repository the GitHub
  connection has not selected needs `:manage_github`. Secrets are encrypted,
  never returned, refused for names the sandbox sets or that change how code
  loads, and need `:manage_project_secrets`, as do changing the ref they are
  handed to (preflighted again, and stopping the old ref's sandbox) and
  deleting a project that has them. A provider key variable can use the
  organization's stored key, with consent and `:manage_credentials`, and
  without copying it. Values reach only the steps that run the repository's
  code and are scrubbed, with their URL-encoded and Base64 forms, from
  errors, logs, code-session events and the MCP dashboard tools. The
  project's agent is an App assistant over the sandbox's tools, or a proxy for
  one of the checkout's own agents; Run evaluation boots an expired sandbox
  again and waits for it. The first boot on `:local` asks for confirmation,
  and `quota_checker` is asked about `:project`. A boot spec that does not
  apply to a checkout now still hands it its `secrets`.

- **Run a browser per checkout sandbox** (`actionagent`,
  `@activeagents/browser-sidecar`). `POST <mount>/api/sandboxes/:id/browser`
  (`mode: "headless"` or `"headed"`, optional `capabilities`) starts one,
  `GET` shows it and `DELETE` stops it. While it runs, every agent run and
  evaluation against the sandbox reaches it as the MCP server
  `browser:<session_id>`, and the toolbox's own `browser_*` tools are left
  out so no tool name is offered twice. A run whose browser stopped after it
  was queued fails before generation. Each browser records into a session
  recording of its own: rrweb with input values and `contenteditable` text
  masked, console errors and markers, posted gzipped to the recording's
  ingest, which now accepts `Content-Encoding: gzip`. Deleting a sandbox
  stops its browser before expiring it, and a browser stops itself 30
  seconds before its sandbox expires, so the recording keeps its last
  events. Starting asks the quota checker about `:browser_minutes`; each
  stop, including the sandbox's expiry and the reaper, reports the minutes
  used, counted to when the browser stopped itself at the latest. In a
  multi-tenant install both are asked about the sandbox's account. `:local`
  runs the new `@activeagents/browser-sidecar` npm package (in
  `browser-sidecar/`, outside the gem, at the engine's version): Chromium
  with a fresh profile over a pipe, Playwright MCP behind a bearer token and
  `Host`/`Origin` checks, every connection through a proxy in the sidecar
  that refuses loopback, link-local and private addresses but the app's
  (after redirects too), and top-level navigation pinned to the sandbox app,
  with a tab that a redirect takes elsewhere closed. Install it with
  `bin/rails action_agent:browser:install` and check the machine with
  `bin/rails action_agent:browser:doctor`; `ActionAgent.browser_sidecar_path`
  runs a checkout of it instead. The browser token is encrypted like the
  runtime token, never serialized, and masked in recordings and MCP tool
  output. The sidecar also builds as an OCI image. Adds migration
  `add_browser_to_active_agent_sandbox_sessions`.

- **Watch a sandbox's browser live and take it over** (`actionagent`,
  `@activeagents/browser-sidecar`). A ready checkout sandbox in Settings →
  Integrations gets a Browser panel to start and stop its browser, and,
  while it runs, a live view with "Watch live", "Take over" and "Hand back".
  The sidecar streams the page on screen over a WebSocket (`/live`),
  following new tabs and the tab the agent selects, and relays the input of
  the one person in control. `POST <mount>/api/sandboxes/:id/browser/tickets`
  issues a ticket that lives 30 seconds and is accepted once: `mode:
  "view"`, sent as the WebSocket's first message, needs access to the
  sandbox, and `mode: "control"`, which every Take over asks for afresh,
  also asks the permission checker about `:take_over_browser`. The
  WebSocket also checks `Host` and the dashboard's
  `Origin` (the one the browser was started from, plus
  `ActionAgent.browser_live_origins`). While a person holds control, an
  agent's browser call that would change the page waits for them to hand
  back and then returns an error naming them; calls that only read the page
  go ahead. Control is released 10 seconds after its holder's connection
  drops, and the same person may continue driving from another tab before
  then. Relayed input is never logged or recorded; a takeover's start and
  end are recorded as `marker` events with `source: "human"`. The sandbox
  listing reports `browser_modes`.

- **Report quantities to the usage recorder** (`actionagent`).
  `ActionAgent.record_usage(owner, kind, quantity)` passes the quantity to a
  `usage_recorder` that takes a third argument; one that takes two is still
  called as `(owner, kind)`.

- **Review explorations' candidate scenarios** (`actionagent`). An
  `ActionAgent::Exploration` holds the scenarios a walk through a project's
  app proposed, for a person to accept or reject on the project's
  Explorations tab before any reaches the evaluation. Each candidate's
  expected tools are checked against the tools the project's agent can call
  (`answerable`, `needs_tool` with the missing tools, or `unverified` when the
  sandbox did not answer), and its text is scrubbed of the project's secrets
  and the owner's credentials before it is stored. A prompt or rubric over
  4,000 characters, an expectation list over 50 entries, or a call or
  exploration over 2 MiB of JSON is refused. Accepting merges into the
  project's evaluation under `x<exploration id>_<candidate id>` keys with the
  rubric as `notes`, never touches another scenario, asks the permission
  checker about `:replace_scenarios`, and writes each scenario so that a Save
  in the suite editor leaves it unchanged. The `/api/explorations` endpoints
  list, show, submit, edit, accept and stop explorations, and the MCP
  facade's `explorations_submit` tool lets an agent outside the dashboard
  submit candidates and read back their verdicts. The review shows a budget
  meter, Stop and review, and the executions an accept-and-run uses;
  `config.exploration_preselect_limit` caps how many candidates it
  pre-selects. Ships as migration template `021`.

- **Interactive project setup and the install pull request** (`actionagent`).
  A failed project boot starts the project's setup assistant, an agent the
  engine defines whose runs have exactly `read_step_log`, `set_env`,
  `request_secret` and `retry_boot` and nothing else: no shell, no file reads,
  no code session. At most three automatic runs follow each other before a
  boot succeeds; `PATCH /api/projects/:id/setup` with `auto: false` switches
  them off, and `POST /api/projects/:id/setup` (`:manage_project_secrets`)
  starts one. A new run waits until the last one is done or no longer waiting
  for an answer. Each run is an execution for `quota_checker`. `set_env`
  stores a value that is not secret (source `setup_assistant`, passed as boot
  `env`, never masked, shown in the Environment tab), refuses the names
  project secrets refuse and leaves values a person set alone. The secrets API
  refuses that source. A `request_secret` question names who asks, the
  repository and the variable; answering it also needs
  `:manage_project_secrets`, and the answer becomes a project secret the
  resumed boot gets, never the transcript, telemetry or a job argument. The
  Project page answers the requests waiting on the project's agents in place
  (`GET /api/projects/:id/input_requests`) and reads "Waiting for you: N".
  The sandbox manifest lists the app's models and columns (secret-looking
  columns left out), and a project evaluated with the App assistant chooses
  which it may filter on and read (`GET /api/projects/:id/app_models`,
  `PUT /api/projects/:id/schema_tools`); every later boot writes
  `app/agent_tools/<model>_tools.rb` with them, also once the repository
  bundles the engine and boots from its own `sandbox.yml`, and removes the
  files it wrote for models taken off the list. A tools file the dashboard
  did not write is left alone. `POST /api/projects/:id/install_pull_request`
  publishes the install through `DraftPullRequestPublisher` with the
  project's allowlist: the Gemfile and lock, the initializer and routes, the
  framework's config and application agent when the bootstrap wrote them, the
  engine's migrations by name, the schema, the chosen schema tools, and a
  generated `.activeagents/sandbox.yml` (setup and secret names) and
  `.activeagents/evals/<project>.yml` (the evaluation's enabled scenarios, as
  a suite `ActiveAgent::Evals::Suite.load` reads). A publish must take every
  one of those install files the sandbox changed, and a file holding a
  project secret is refused. While the pull request is open every boot checks
  out its branch without installing again, and once GitHub reports it merged
  the project is installed. A boot spec step marked `always` runs whether the
  spec applies or not: after a checkout's own `sandbox.yml` setup when it does
  not.

- **Declare schema tool columns from the generator** (`activeagent`).
  `bin/rails generate active_agent:schema_tools Model --filterable a --returns
  a b` writes those columns as the class's allowlist instead of commented
  suggestions, leaving out a column that looks like a secret or that the
  model lacks. `ActiveAgent::SchemaTools::SECRET_COLUMNS` names the pattern.
  `--managed` heads the file with `ActiveAgent::SchemaTools::MANAGED_MARKER`,
  which a dashboard project looks for before it rewrites or removes the file.

- **Explore a project's app with the engine's explorer agent**
  (`actionagent`). `POST <mount>/api/projects/:id/explorations` (and
  **Explore the app** on the Project page) asks the quota checker about the
  new `:exploration` kind (402 and nothing started on a denial), gives the
  project's ready sandbox a browser, records `:exploration` once and walks
  the app within a budget of minutes, browser steps and an optional cost
  (15 minutes and 150 steps by default). The explorer is an agent run of a
  project-owned agent, traced and recorded: it is offered an allowlist of
  the browser's tools pinned to the app, `sign_in(secret_ref:)`,
  `read_last_email(to:)`, `propose_candidate` (verdicts against the target
  agent's real tools, provenance with the pages, steps and recording range
  filled in server-side) and `finish`. Browser results are scrubbed of the
  project's secrets and cut to 24,000 characters each. Running out of
  budget or of conversation room, or Stop and review, moves the exploration
  to review with its candidates; a crash fails it and keeps them.

- **Sign a project's browser in without a model seeing the credentials**
  (`actionagent`, `@activeagents/browser-sidecar`). A project secret now has
  a `kind`: `env` (as before), `sign_in` (login URL, login, password and
  optional field selectors) or `storage_state` (a saved browser sign-in).
  Only `env` secrets reach the sandbox's environment, the two sign-in names
  are refused for `env` secrets, and the password and a saved sign-in's
  session values are scrubbed on their own. `sign_in` types the credentials
  from the Rails process, never logging them, and answers only whether the
  browser left the login form, or `unsupported` when the login page has no
  password field.
  `<mount>/api/projects/:id/sign_in` sets, checks, saves from the running
  browser and removes them, asked as `:manage_project_secrets`. The sidecar
  takes a `storage_state` to start with and answers `GET /storage-state`.
  Adds migration `add_kind_to_active_agent_project_secrets`.

- **Read the mail a sandbox app sends** (`actionagent`). Sandbox backends set
  `ACTION_AGENT_SANDBOX_MAIL_DIR`, which switches the sandbox app's Action
  Mailer to file delivery, and `ActionAgent::SandboxMail.last_message`
  reads the newest message for an address through the backend's
  `read_file` verb.

- **Mask JSON-escaped secrets** (`actionagent`).
  `ActionAgent::SecretScrubber.with_encodings` also lists each value as it
  appears escaped inside a JSON string, so a secret with a quote or a
  backslash is masked in JSON output too.

- **Give a project's evaluation runs the sandbox's browser**
  (`actionagent`). A run started from the project page reaches the
  sandbox's browser in every replay, starting it headless with the
  project's saved sign-in when none runs and opening the start URL before
  each replay, and records the browser in its selection. A browser that
  cannot start fails the run before any replay, and one the run started is
  stopped when it ends.

- **List and replay sessions in the dashboard** (`actionagent`). The Sessions
  page (`<mount>/sessions`, from `GET <mount>/api/sessions`) lists every
  conversation, evaluation scenario replay and lone agent browser recording,
  newest first, with server-side filters for agent, `user=me`, source,
  outcome and a last-activity date range, a page at a time by cursor.
  `<mount>/replay/:id` replays a recording and `<mount>/replay/:kind/:id` a
  conversation, run or scenario result: messages, model calls and tool calls
  on one axis, with idle stretches shortened, a scrubber, stepping and speed.
  A recorded browser replays beneath them in step, in a frame served at
  `<mount>/session_player` that runs the new `action_agent_replay.js` bundle
  (rrweb) under a policy that allows no other script and loads nothing from
  the network. The engine adds the bundle to the Sprockets precompile list.
  The Run Agent workbench, Interactions, an agent's interactions page and
  evaluation scenario results link to their replays.

- **Record the Run Agent workbench for its conversation's replay**
  (`actionagent`). While the workbench has a conversation open, the dashboard
  records the page with rrweb, each visit into a recording of its own
  (`source: "dashboard"`), which replays in the conversation's browser lane,
  and says so beside the conversation. It stops when you leave the workbench
  or switch conversation, and no other view is recorded. Field values are
  masked. Elements marked `data-aa-secret` (the dashboard's credential fields
  and key displays), hidden inputs and the CSRF token are left out, and the
  server masks the owner's stored credentials in every batch before storing
  it. The recorder is a new bundle, `action_agent_recorder.js`, imported only
  while it records and added to the Sprockets precompile list. `POST
  <mount>/api/session_recordings` with `agent_context_id` starts the caller's
  recording of a visit to a conversation.
  `ActionAgent.capture_dashboard_sessions = false` turns it off: no recorder
  loads, and that endpoint and dashboard-session batches answer 403.

- **Require approval before a tool runs** (`activeagent`). The
  `requires_approval:` prompt option lists tools whose calls pause with a
  `:confirm` request carrying the tool name and arguments before the tool runs;
  `true` runs it, `false` declines. It covers agent tools, delegations and
  client-side MCP tools, and is never sent to the provider. An MCP declaration's
  own `require_approval` (`"always"`, or a map of `always`/`never` tool lists)
  gates its tools the same way. A remote MCP server that may offer a listed
  tool runs client-side so that its calls are gated too: one whose
  `allowed_tools:` include the tool, or one without `allowed_tools:` when no
  tool in `tools:` has the name; `mcp_strategy: :server` with such a server
  raises `ArgumentError`, as does a `requires_approval:` value that is not tool
  names. A paused call to an MCP tool its server no longer offers returns an
  `{ error: }` result on resume.

- **Resume a paused generation in a job** (`activeagent`).
  `Generation#resume_later(checkpoint:, answers:, **job_options)` validates the
  answers, refuses any answer to a `:secret` request, and enqueues
  `GenerationJob` with a new `resume:` argument; params and actor travel as they
  do for `generate_later`. `InputRequest#arguments` holds the arguments of the
  paused call.

- **`ActiveAgent::Evals::RubyLLM`** — the RubyLLM side of an evaluation,
  which hosts driving RubyLLM conversations had been writing for themselves.
  `require "active_agent/evals/ruby_llm"` (it requires `ruby_llm`;
  `require "active_agent/evals"` alone still does not) gives two helpers, for
  RubyLLM 1.16 and later and for 2.x:
  - `RubyLLM.judge(label:, model:, provider:, context:, correlation:)`, a
    `Judge` that answers from `context.chat(...)` and, with a `Correlation`,
    traces each call under the kind it serves. `temperature:` and a
    `configure:` hook set the chat up; any other keyword must be one
    `RubyLLM::Chat.new` takes, and anything else raises when the judge is
    built rather than failing every call. `on_usage:` reports each call's
    model, tokens and cost.
  - `RubyLLM.replay(messages)`, a `Replay` from a conversation's messages.
    `acts_as_chat` records of either RubyLLM generation are read through
    their own `to_llm`, so a 2.x table, or one between 2.x's upgrade and its
    cleanup, replays the same as `RubyLLM::Message` values. Tool calls keep
    the order the model made them in, each paired with the result that
    answers it; one is errored when that result reports an error at its top
    level — JSON whose `"error"` is a non-empty string, object or array, or
    `true`; an MCP result with `"isError": true`; or the inspected
    `{ error: "..." }` RubyLLM 1.x stores for a tool's error Hash with a
    String error — with the error (JSON-encoded, at most 1,200 bytes) as its
    detail. `input_tokens` counts the whole prompt, cache reads and writes
    included. Cost is RubyLLM's own price, left nil when any message is
    unpriced. The answer is the last reply after the last user message; a
    conversation that stopped at a tool call or on the user's own message
    has no answer and says so in its `error` (on RubyLLM 1.x, pass `answer:`
    for a tool that ends the turn with `halt`).

### Changed

- **Confirm destructive actions in the dashboard's own dialog**
  (`actionagent`). Every `window.confirm` is gone: a `useConfirm()` dialog
  (an `alertdialog` with a focus trap, Escape to cancel and focus starting on
  Cancel) asks instead, and deleting a project, an agent, an evaluation or a
  scenario collection asks for its name to be typed first.
- **New project shows the repository first** (`actionagent`). The repository
  picker heads the page and the capabilities checklist folds to one line,
  opening itself when something blocks; each fix the checklist names links to
  where it is made.
- **The install pull request never publishes a local gem path**
  (`actionagent`). A Gemfile or lockfile change that newly points a gem at a
  path outside the repository is refused.
- **Transcripts leave out hook, thinking and rate-limit events**
  (`actionagent`). A code session's transcript shows what Claude Code did.
- **Releases check the browser sidecar against npm** (release workflow).
  `@activeagents/browser-sidecar` is staged through npm trusted publishing
  (`npm stage publish`, approved by a maintainer with 2FA), and a release
  fails when `browser-sidecar/` differs from the version already on npm.
- **Keep the shared Playwright MCP browser out of multi-tenant installs**
  (`actionagent`). With `multi_tenant = true` the toolbox's `playwright_mcp`
  tools are neither offered nor called, and `PlaywrightMCPClient.instance`
  raises: a run gets a browser only from its sandbox.

- **The dashboard page no longer carries the telemetry key**
  (`actionagent`). `account.telemetry_api_key` is gone from the dashboard's
  `data-props`, so nothing that reads the page's markup sees it. The
  Organization page reads it from `GET <mount>/api/telemetry_key` when you
  show or copy it. A host layout or script that read it from the props must
  call that endpoint.

- **Mask dashboard API keys and the telemetry key in MCP tool output**
  (`actionagent`). The MCP facade masks the same owner credentials as session
  recording ingest, which adds the owner's dashboard API keys and telemetry
  key to the provider keys, GitHub tokens and sandbox runtime tokens it
  already masked.

- **Session Replay is now Sessions** (`actionagent`). The sidebar entry opens
  the Sessions list, and `<mount>/replay` without an id opens it too. The
  replay view plays a session's timeline and its rrweb recording instead of
  loading the recording's page URL in an iframe and animating a cursor over
  it. A recording that carries handoff state still offers Take over session.

- **Record an agent's browser tool calls as recording events**
  (`actionagent`). `ActionAgent::MCPRecordingMiddleware#intercept` now stores
  each call to a tool in `MCPRecordingMiddleware::PLAYWRIGHT_TOOLS` as one
  `action` event, with typed values masked and the owner's credentials
  scrubbed, instead of writing `RecordingAction`s through
  `SessionRecordingService`. It no longer extracts screenshots from tool
  results. `AgentExecutionService` wraps every tool call with it, so a run's
  first browser call starts the run's recording (`source: "agent"`). The
  constructor no longer starts a recording: `#recording` and
  `#recording_service` find or start one on first use, and are `nil` when none
  can be started. The Session Replay page reads `/actions`, so it lists these
  recordings with no actions until the replay view moves to the timeline; read
  them from `GET .../timeline` or `GET .../events?kind=action`. The
  `record_navigate`, `record_click`, `record_type` and `capture_for_handoff`
  helpers still write `RecordingAction`s. `PLAYWRIGHT_TOOLS` matches the tools
  of `@playwright/mcp` 0.0.83, and `browser_press_sequentially`'s text is
  masked like `browser_type`'s. `browser_scroll`, which Playwright MCP does
  not have, is gone.

- **Announce run and sandbox changes without their content** (`actionagent`).
  The Action Cable messages on `agent_run_<id>`, `agent_runs_<agent_id>` and
  `sandbox_<session_id>` are now `{ type, id, status }`; a subscriber reads
  the run or sandbox back over the JSON API. Nothing is broadcast when the host
  has not loaded Action Cable. A host channel or client that read `run`,
  `sandbox`, `task`, `error` or `provider` from these messages must refetch.

- **`GenerationJob` no longer logs its arguments** (`activeagent`). They can
  hold a paused generation's conversation and the user's answers.

- **MCP declarations that set `require_approval` run client-side**
  (`activeagent`). On Anthropic and OpenAI Responses, a `url:` declaration whose
  `require_approval` is anything but `"never"` is served by ActiveAgent's MCP
  bridge rather than handed to the provider, so its calls can pause for
  approval; `mcp_strategy: :server` with one raises `ArgumentError`. Such
  servers now connect from your app and need `gem "mcp"`; set
  `require_approval: "never"` to keep one with the provider.

- **Add the `awaiting_input` run status** (`actionagent`). `AgentRun` status
  `5` is a run waiting on its input requests: neither `in_progress?` nor
  `finished?`, never picked up again by `AgentExecutionJob`, and cancellable
  with `cancel!`, which also cancels its pending requests. A client that treats
  every status other than `pending` and `running` as finished must handle it.

- **Filter `answer` and `value` from request logs** (`actionagent`). The engine
  adds them to the host's `filter_parameters`, beside `credential`, `api_key`
  and `access_token`, matching only parameters named exactly `answer` or
  `value`, at any depth, including under Rails 8.2, which matches a host's
  precompiled filters against the dotted parameter path. Rails also copies
  `filter_parameters` into Active Record's `filter_attributes`, so a host
  model attribute named `answer` or `value` shows as `[FILTERED]` in
  `inspect` and in logged SQL binds.

- **CI covers ruby_llm 1.16 and 2.x with explicit bundles** (`activeagent`).
  `gemfiles/ruby_llm_2.gemfile` runs the full suite on ruby_llm 2.x beside
  `gemfiles/ruby_llm_1.gemfile`, so the 2.x adapter keeps its coverage even
  when the default bundle resolves to 1.x (#502).

### Fixed

- **An owner of another class reads no other tenant's rows** (`actionagent`).
  `Ownable.for_owner` scoped by the owner's id alone, so an account-owned
  model handed a user — the stored provider-key fallback of an agent run,
  `ProviderKey.for_owner(agent.owner)`, when agents are owned per user — read
  whichever account shared that user's id, and the run generated with that
  account's key. The scope now matches the owner by class: a user handed to an
  account-owned model maps to its tenant through `ActionAgent.tenant_for`, and
  any other mismatch scopes to nothing. `TelemetryTrace.for_account` matches
  the same way, and `owner=` raises `ArgumentError` for an owner that resolves
  to nothing rather than writing its id into another class's column.
  **Upgrading:** a multi-tenant install that configures both `account_class`
  and `user_class` must own every model by one class or map between them.
  Re-declare `owned_by :account, :user` on `Agent`, `SandboxSession`,
  `SessionRecording` and `CodeSession` from `to_prepare` and set
  `tenant_resolver`, as the install generator's template now shows; rows those
  models stored under `user_id` with the account's id need `account_id`
  backfilled, or the dashboard lists nothing for them.

- **Fix Anthropic structured output mapping** (`activeagent`). Preserve caller
  `output_config` and ignore unsupported response formats.

- **Fix Anthropic JSON emulation on current models and with thinking**
  (`activeagent`). `json_object` requests reach current Claude models
  without a prefill, which they refuse with or without thinking, and so do
  requests with thinking on. The JSON is read from the answer, inside a code
  fence or not, and a retry drops an unparseable answer rather than ending on
  it. Claude 4.5 and earlier models keep the lead-in while thinking is off.

- **Prevent Anthropic response fields from leaking into replayed requests**
  (`activeagent`). Keep only request-supported message fields.

- **Name conflicting gems in provider load errors** (`activeagent`). Name
  `ruby-openai` and show the Gemfile replacement only when that gem is
  activated or defined `OpenAI`; when something else defines it, say where.

- **Start `command:` MCP servers that declare `env:`** (`activeagent`). The
  declaration's symbolized environment keys reached the process spawn, which
  requires Strings, so every stdio server that needed credentials in its
  environment failed with a TypeError.

- **Return an MCP server's JSON-RPC error to the model, marked as a failure**
  (`activeagent`). The client raises on an error envelope; the bridge hands
  the message back as the tool's result instead of failing the generation.
  That error, like a result the tool marks `isError`, reaches the model as
  `{"error": message}`, with `is_error: true` on Anthropic, so it no longer
  reads as a successful result.

- **Serve String-keyed `mcps:` declarations natively where the provider can**
  (`activeagent`). Keys are symbolized before partitioning, so a declaration
  loaded from YAML is no longer bridged on Anthropic or OpenAI Responses.

- **Keep credentials out of the `mcps:` declaration error** (`activeagent`).
  The message names the declaration's keys, not its values.

- **Refuse an unknown `mcp_strategy:`** (`activeagent`) instead of treating it
  as `:auto`.

- **Create the MCP tool cache's lock with the class** (`activeagent`), so the
  first concurrent callers share it.

- **Apply `read_timeout:` to `url:` MCP servers** (`activeagent`). The option
  was accepted on a remote server but neither validated nor applied, so its
  requests waited as long as Net::HTTP allowed. It is validated for both
  transports and sets the read timeout of the server's HTTP connection, 30
  seconds by default, so a streamed response stays open while it keeps sending
  events.

- **Bound a `command:` MCP server's whole answer by `read_timeout:`**
  (`activeagent`). The wait restarted with every frame read, so a server that
  kept sending notifications or pings without answering held the generation
  open indefinitely. A server that misses the deadline is stopped, and
  `MCPBridge::TimeoutError` names the server and the request. The handshake
  keeps the `mcp` gem's 5-second bound on its `server/discover` probe instead
  of waiting the full read timeout.

- **Use an explicit OpenRouter key before the environment** (`activeagent`).
  An `api_key` or `access_token` passed to the OpenRouter provider wins over
  `OPENROUTER_API_KEY` and the other OpenRouter variables, as it does for the
  other providers. An explicit `api_key` is no longer dropped when no
  OpenRouter variable is set. A blank explicit key is also used as given, so a
  config value that renders as an empty string no longer falls back to the
  environment; leave the key unset to use the environment.

- **Use an explicit OpenAI project before the environment** (`activeagent`).
  A `project` or `project_id` passed to the OpenAI provider wins over
  `OPENAI_PROJECT_ID`, and an explicit `project_id` is no longer dropped.

- **Stop Session Replay spinning when there is nothing to play**
  (`actionagent`). With no recordings, a failed list request or a network
  error, the page shows the empty state, or an error when the list failed.

- **List only the session recordings the caller can open** (`actionagent`).
  The list uses the rule that opening a recording does, so a recording named
  `lander_demo` is no longer listed for every caller.

- **Replay every action of a long recording** (`actionagent`). Session Replay
  pages through `GET /api/session_recordings/:id/actions` with
  `after_sequence`, up to 5,000 actions, instead of stopping at the first 100.
  That endpoint's `has_more` is exact and its `limit` is clamped to 1..500.

- **Key show timeline entries `action_type`** (`actionagent`). They match
  `/actions` entries; `type` remains as an alias.

- **Accept reasoning items in streamed OpenAI Responses** (`activeagent`). A
  streamed response from a reasoning model raised `Unexpected Item Type`; its
  reasoning items are now kept and sent back with the function calls they led to.

- **Send each RubyLLM tool result as its own message** (`activeagent`). A turn
  with several tool calls sent their results merged into one message, under the
  first call's id.

- **Fix a forced Anthropic `tool_choice` failing on a third turn**
  (`activeagent`). Once the forced tool was used, the next turn cleared
  `tool_choice`, and the turn after it raised `Anthropic::Errors::ConversionError`
  reading the cleared value back.

- **A flat `json_schema` response_format under every provider**
  (`activeagent`). The OpenAI providers and OpenRouter accept `name`,
  `schema` and `strict` beside `type` as well as under `json_schema`, but
  the RubyLLM provider raised "needs a schema for a json_schema
  response_format" for the flat shape, the Anthropic provider sent
  `output_config.format` with no schema, and an agent's `prompt` looked for
  an `{action}.json` view instead, raising `ActionView::MissingTemplate`
  for any provider. All three now read the flat shape, so a
  `response_format` keeps working when `generate_with` changes provider
  (#505).

- **Usage and stop reasons in RubyLLM streams** (`activeagent`). Streaming
  preserves the final stop reason and token counts, including counts sent
  across separate chunks. Cumulative counts are merged within a turn and
  summed across tool turns. A later chunk that omits cache writes no longer
  erases an earlier count with RubyLLM's synthetic zero. Cache-only and
  reasoning-only usage is also preserved when input and output counts are
  absent (#502).

- **Streamed tool calls through the RubyLLM provider** (`activeagent`).
  An API streams a tool call's arguments as fragments of one JSON string,
  and only the first fragment says which call it belongs to. The provider
  took every later fragment for a call of its own with no name, so a
  streamed tool call ran twice, once with no arguments and once under no
  name, and two streamed calls ran on arguments joined into invalid JSON.
  Fragments now go to the call they belong to, for OpenAI (Chat Completions
  and Responses) and Anthropic, on ruby_llm 1.16 and 2.x. Arguments an API
  sends whole, as Gemini does, are serialized as JSON instead of Ruby's
  `Hash#to_s`; and Anthropic's empty opening input no longer leaves `{}` in
  front of the arguments. Interleaved parallel OpenAI calls require
  ruby_llm 2.x, since 1.16 discards their stream indices (#502).

## [1.8.2] - 2026-10-01

Releases `activeagent` and `actionagent` 1.8.2 from one tag. A patch on 1.8.1:
the dashboard engine's owner scopes match an owner by class, so an
account-owned record is no longer read through a user that shares the
account's id. No migrations. The `activeagent` gem changes only its version.

### Fixed

- **An owner of another class reads no other tenant's rows** (`actionagent`).
  `Ownable.for_owner` scoped by the owner's id alone, so an account-owned
  model handed a user — the stored provider-key fallback of an agent run,
  `ProviderKey.for_owner(agent.owner)`, when agents are owned per user — read
  whichever account shared that user's id, and the run generated with that
  account's key. The scope now matches the owner by class: a user handed to an
  account-owned model maps to its tenant through `ActionAgent.tenant_for`, and
  any other mismatch scopes to nothing. `TelemetryTrace.for_account` matches
  the same way, and `owner=` raises `ArgumentError` for an owner that resolves
  to nothing rather than writing its id into another class's column.
  **Upgrading:** a multi-tenant install that configures both `account_class`
  and `user_class` must own every model by one class or map between them.
  Re-declare `owned_by :account, :user` on `Agent`, `SandboxSession`,
  `SessionRecording` and `CodeSession` from `to_prepare` and set
  `tenant_resolver`, as the install generator's template now shows; rows those
  models stored under `user_id` with the account's id need `account_id`
  backfilled, or the dashboard lists nothing for them.

## [1.8.1] - 2026-10-01

### Added

- **Every evaluation cost is priced, and says how** (`actionagent`,
  `activeagent`). A scenario result with no cost is priced down a chain —
  the cost the publishing application reported, the estimate the engine
  stored, the result's tokens × its model's rate, the tokens of the trace
  it links to, or its text at four characters a token as a lower bound —
  and a result that recorded no tokens costs `$0.00` (`cost_source:
  no_usage`); only a result with no tokens, no trace and no text stays
  unpriced. Results carry `cost` (the effective figure), `reported_cost`,
  `cost_source`, `cost_rate` and `judge_usage`; a run's `usage` adds
  `reported`, `estimated`, `cost_basis` and `total`; `scores._models` adds
  per model `reported`, `estimated`, `judge_cost` and `judge_calls`; and
  `GET /api/evaluations/:id/runs/:run_id` adds `costs` per scenario (judge
  apart) and for the run (`ActionAgent::EvaluationRunCost`, cached per
  finished run). The judge's spend is found the same way — the engine's
  meter, the application's figures (`result.judge_usage`,
  `report.judge_usage.run`, accepted by the report import) or the judge
  traces priced on input and output tokens, never thinking tokens — within
  the run's tenant. `ModelPricing` looks rates up under the provider the
  model ran on, strips gateway and vendor prefixes and date suffixes, tries
  dots and dashes both ways, prices `claude-sonnet-5` and the `gpt-5`
  family by exact rows ahead of the family patterns, and reports where a
  rate came from (`estimate_detailed`, `rate_detail`, `fingerprint`). The
  engine's judge meter counts Anthropic's cached prompt tokens.
- **One display format for passes, scores and costs** (`activeagent`
  `ActiveAgent::Evals::Format`). A fraction always carries its percent
  (`14/16 · 88%`; `14/16 (88%)` in Markdown; `—` for nothing scored), every
  0..1 score reads as a whole percent (`93%`, `pass ≥ 70%`), and money
  reads `$0.0243` when reported and `~$0.0243` when any part was estimated,
  with one legend per surface. The HTML report gains a Cost tile, a Judge
  column and per-model judge line, a trailing matrix Cost column with
  group subtotals, a cost line per cell and in each result's details, a
  judge chip with its calls and cost, a release chip, the pass mark and
  the cost in its footer; the Markdown report gains a Judge column, a
  matrix Cost column, the cost per answer and a total line. Diagnosis
  text reads `Task completion scored 60% against a pass threshold of 70%`.
- **Costs from replay metadata** (`activeagent`). A `Replay`'s metadata may
  carry `cost_source`, `cost_rate` and `judge_usage`; `Report#summary_by_model`
  adds `reported`, `estimated`, `judge_cost` and `judge_calls`,
  `Report#scenario_costs` gives each scenario's cost across models, and
  `Report#judge_usage` sums every result's judge calls with the run-level
  part passed as `Report.new(judge_usage:)`. `Report.new(release:)` (and
  `Runner.new(release:)`) names the release the run scored, in
  `to_h["release"]` and a header chip. `to_h` is unchanged when neither is
  given.
- **An evaluation's standing against the agent as it is now**
  (`actionagent`). Each evaluation reports its `headline_run_id` (its
  newest complete run; a newer pending or failed run shows beside it), its
  `standing` — `current`, `stale`, `unrecorded`, `archived` or `none`
  (`ActionAgent::EvaluationStanding`) — its `archived_at` and `per_model`
  passes, and every run its `agent_version` and `version_state`. Only
  model-facing edits (instructions, action prompts, tools, MCP servers,
  model config, response format) make a run stale. A published report's
  `report.release` pins the run to that release, recorded as a version when
  the dashboard has not seen the digest (`Agent#find_or_record_release!`,
  which never moves a deploy's `release_digest` backwards); a report with
  no release leaves the run unrecorded. `PATCH /api/evaluations/:id` with
  `evaluation: { archived: true | false }` archives an evaluation or brings
  it back; `GET /api/evaluations` leaves archived evaluations out before
  its 50-row limit unless `?archived=1`, and returns `archived_count`. A
  new run or a published report brings an archived evaluation back.

- Codex code sessions in checkout sandboxes. Connect an OpenAI API key under
  Settings → Integrations and select Codex in the code-session panel. The local
  backend runs `codex exec` with JSONL events, workspace-write sandboxing, stdin
  prompts, per-sandbox configuration, cancellation, timeout and diff capture.
- Explicit code-runner capability checks for host backends. Existing adapters
  continue to support Claude Code without implicitly receiving Codex credentials.

### Changed

- **The dashboard reads passes, scores and costs one way** (`actionagent`
  frontend). Every fraction carries its percent (`14/16 · 88%`), every 0..1
  score reads as a whole percent, and every cost reads `$0.0243` when
  reported or `~$0.0243` when any part was estimated, with the legend once
  per surface and the tokens × rate working in the figure's tooltip. The
  Evaluations page's tiles pool only the headline run of each current or
  unrecorded evaluation, show a pass line per model, and say how many
  evaluations were left out as stale or archived; a card carries its
  standing, an archive/unarchive control and, for a newer run still
  pending or failed, that run's badge beside the headline's; *Show
  archived (n)* lists the archived ones. The suite panel gains the spend
  strip between Runs and Models, the matrix a cost line per cell
  (`~$0.0243 · judge ~$0.0015`) and a trailing Cost column with group
  subtotals, the model comparison a Judge column, the runs list a version
  chip and a same-version / new-version / release-not-recorded line under
  each delta, and the spend strip reads the judge's cost from the traces
  and says "rules only" only when there is no judge. The agent cards'
  Eval tile is the pooled pass rate with its fraction in the title.
- **The agent card's Eval tile is the pooled pass rate** (`actionagent`
  `AgentScorecard`) over the headline runs of the agent's current and
  unrecorded evaluations — never a stale suite's or an archived one's —
  rather than the mean criterion score of whichever run was last.
  `eval_runs` and `eval_not_counted` say what was pooled and what was left
  out.
- **The partial-cost notes are retired** (`actionagent`, `activeagent`).
  The `*` marker and the "k of n priced" notes of 1.8.0's partial-cost fix
  give way to the `~` mark and its legend: a cost that covers only some of
  a model's replays is a lower bound and reads as an estimate. The verdict
  rationale reads `Passed 2 of 2 scenarios (100%) with a mean score of 100%
  at ~$0.0010 (estimated)`, and the judge ruling on a comparison is told
  each model's agent cost alone — never the judge's own spend, which never
  enters the ranking either. The HTML report's header shows a chip per
  scalar metadata value only: an array or object (the judge's trace ids)
  is no longer rendered as one.
- **What to fix comes after the scenario results** (`actionagent`,
  `activeagent`). A run report now reads models, then the scenario results,
  then What to fix. The scenario suite panel moves What to fix below the
  scenario matrix. The standalone HTML report
  (`ActiveAgent::Evals::ReportHtml`) moves its fix cards below the matrix and
  the per-scenario details. `Report#to_markdown` moves its Recommendations
  below its Answers. The sampling run detail already read in this order.
  Each section's content is unchanged.

### Fixed

- Inherited Codex settings and credentials are removed from sandbox process
  environments. Each Codex run receives only its owner's selected connection.

- **An evaluation's cost when some interactions carried no cost estimate**
  (`actionagent`, `activeagent`). A run's cost sums only the interactions that
  were priced, but its per-interaction rate divided that partial sum by every
  interaction, and nothing said part of the run was unpriced. The rate is now
  over the priced interactions, and a run's `usage` counts them: `priced` and
  `unpriced` beside `replays` (or `samples`). A run where nothing was priced
  reports no `cost` or `per_interaction`, as before, with `priced: 0`. The
  per-model summaries count them too: `Report#summary_by_model` adds `priced`
  per model and a sampling run's `_cohorts` add `priced` per cohort. A
  scenario run recorded before that has its `_models` counted from its
  results when the API serves it (`EvaluationRun#model_summaries`); a
  sampling cohort recorded before that reads as fully priced when it has a
  cost. The dashboard shows a partial cost as an estimate — "estimated, 3 of
  5 replays priced" — on the run's spend strip and footer, the model
  scorecards and the Evaluations page's cost-per-interaction tile, and marks
  it `*` in the runs list, the model comparison table and the spend strip's
  total, whose titles give the count. The HTML
  and Markdown reports and the pass-rate verdict name the priced count beside
  a partial cost, the judge ruling on a comparison is told it, and a
  pass-rate verdict breaks a tie on cost per priced scenario rather than on
  the partial sum, so an unpriced replay no longer makes a model look
  cheaper.

Upgrade both gems together, then run `bin/rails generate action_agent:install
--skip` and `bin/rails db:migrate`. The migration adds runner identity to code
sessions; existing sessions remain Claude Code sessions.

## [1.8.0] - 2026-09-29

Releases `activeagent` and `actionagent` 1.8.0 from one tag. A minor release.
Settings -> Integrations connects GitHub and Claude Code. A connected
repository's checkout boots as a sandbox, on a developer's machine with the new
`:local` backend, where Claude Code sessions run and an evaluation can run
against the checkout without the agent being edited. The dashboard's MCP
server gains evaluation and telemetry tools for a developer's own coding
harness. Ollama hosts can be tested and can be remote, with an optional Bearer
API key. Comparison runs lead with a per-model table and filter the fix list
by model. A publisher can check its collector before a run.

Upgrading: run `bin/rails generate action_agent:install --skip` and
`bin/rails db:migrate`. The generator adds what an install lacks:
`provider_keys.api_key` and the `github_connections` and `code_sessions`
tables. An app on the RubyLLM provider needs ruby_llm 1.16 or later; 2.x
works too.

The Claude Code connection stores Anthropic API keys only. Anthropic does not
let third-party products collect, store or route requests through Claude.ai
subscription credentials
([Claude Code legal and compliance](https://code.claude.com/docs/en/legal-and-compliance.md)),
so a `claude setup-token` token (`sk-ant-oat…`) is refused. An install that
stored one while running a pre-release build never hands it to a session: its
owner sees Claude Code as needing an API key (`needs_replacing: true` in
`GET /api/provider_keys`) until they paste one.
`bin/rails action_agent:claude_code:purge_subscription_tokens` deletes the
stored tokens and prints how many it removed. A developer who wants sessions on
their own Claude login sets `config.claude_code_auth = :local_login` with the
`:local` backend and runs `claude /login` on that machine instead.

### Added

- **Evaluation and telemetry tools on the MCP facade** (`actionagent`). The
  dashboard's MCP server now offers `evaluations_list`, `evaluations_get`,
  `evaluations_run`, `evaluation_runs_get`, `evaluation_runs_compare`,
  `traces_search` and `traces_get`, so a developer's own coding harness can
  run an agent's evaluations, read the fix items and failing traces, and
  iterate on the agent in its own checkout without the dashboard holding a
  model login. The tools read under the API key's owner exactly as the JSON
  API reads under the signed-in owner, run through the same execution,
  quota and sandbox checks as `POST /api/evaluations/:id/run`, bound their
  output, and mask the owner's credentials. Their names cannot collide with
  schema tools or agent tools. `ActionAgent.mcp_dashboard_tools = false`
  turns them off.

- **Local checkout sandboxes and Claude Code sessions** (`actionagent`, #489).
  A new `:local` sandbox backend (`config.sandbox_service = :local`) makes
  **Start sandbox** work on a developer's machine without containers. It
  clones the repository under `tmp/action_agent/sandboxes`, runs the setup
  the checkout's optional `.activeagents/sandbox.yml` names (`env`, `setup`,
  `manifest`, `start`), and boots the app on `127.0.0.1`. It then registers
  the app's MCP facade as the `sandbox:<session_id>` server. Every process
  starts from a sanitized copy of the dashboard's environment: without its
  database and Redis URLs, Rails keys and environment, Bundler and Ruby
  settings, git repository and config variables, `SSH_AUTH_SOCK`,
  model-provider and Claude Code settings, variables named like a secret, or
  URLs carrying credentials. The GitHub token reaches
  only the fetch, and the Claude Code API key reaches only Claude Code.
  `:local` runs the owner's code with the dashboard's privileges, so it is off
  outside development and test unless
  `ActionAgent.local_sandboxes_enabled = true`.
  - `bin/rails action_agent:sandbox:manifest` writes the booted app's
    `{mcp_path, mcp_token}` for the backend.
  - `bin/rails action_agent:sandbox:reap` expires overdue sandboxes and stops
    them.
  - A ready sandbox runs headless Claude Code sessions (`--permission-mode
    acceptEdits` by default). You start them from Settings -> Integrations, or
    through `/api/sandboxes/:session_id/code_sessions`. Their events stream
    into the dashboard, and the checkout's diff follows.
  - New options: `local_sandboxes_enabled`, `local_sandbox_root`,
    `local_sandbox_boot_timeout`, `claude_code_command`,
    `claude_code_permission_mode`, `claude_code_max_turns`,
    `claude_code_timeout` and `claude_code_auth`.
  - `claude_code_auth = :local_login` runs sessions on the machine's own
    Claude Code login (`claude /login`), with no stored key: the backend
    passes no credential and no `CLAUDE_CONFIG_DIR`, so `claude` uses the
    dashboard user's own `~/.claude` or keychain, which the dashboard never
    reads. `LocalSandboxBackend.claude_login_status` asks
    `claude auth status --json` (cached for a minute) and keeps only
    `loggedIn` and the login method. `GET /api/sandboxes` reports
    `claude_code_auth` and, in this mode, `claude_code_login`
    (`{ logged_in, auth_method }`), and the assistant's
    `connections.claude_code` the same as `auth` and `login`. Other backends
    refuse sessions in this mode (`code_sessions_supported: false`, and a
    `422` naming the reason).
  - `app_runtime` sandboxes now provision in the background and last 2 hours.
  - Run `rails g action_agent:install` to add the
    `create_active_agent_code_sessions` migration.
  - This repository's own `.activeagents/sandbox.yml` boots `test/dummy`.
  - Every `:local` sandbox boots on databases of its own, so a checkout of
    the dashboard's own app no longer migrates the developer's development
    database. The backend reads the adapter from the checkout's
    `config/database.yml` without running its ERB, and sets `DATABASE_URL`
    and `<NAME>_DATABASE_URL` (`QUEUE_DATABASE_URL`, `CACHE_DATABASE_URL`):
    SQLite files in the workspace, or `<database>_sandbox_<id>` on
    PostgreSQL and MySQL, which terminate drops with the checkout's
    Rails database tasks restricted to the names and URLs recorded at boot.
    Setting a variable in `sandbox.yml`'s `env` overrides it and excludes
    that database from cleanup. Replica mappings follow their own writer;
    ambiguous mappings require an explicit URL instead of guessing.
  - The Claude Code panel has a **Model** select: Claude Code's own
    default, the `sonnet`, `opus` and `haiku` aliases, or any model id under
    *Other…*. It remembers the last choice per browser, and each session
    shows the model it ran on.
  - A run can use a checkout sandbox without the agent being edited:
    `sandbox_id` on `POST /api/evaluations/:id/run` (and on the runner's
    `/api/agents/:id/execute` and `/test`) gives that run's tool dispatcher
    the sandbox's `sandbox:<session_id>` runtime, as if the agent listed it.
    The sandbox must be the caller's, a ready `app_runtime` sandbox, and the
    agent owner's; anything else is a `422`. The run records which sandbox
    it used (`run.sandbox`), and a scenario suite's **Run against sandbox**
    select, its Runs list and the run report show it. The selected sandbox
    takes precedence for matching tool names, with one schema per name.
    Queued agent runs fail if their selected sandbox stops, and failed
    sandbox discovery never silently falls back to the original tools.
- **Claude Code connection** (`actionagent`, #478). Settings -> Integrations
  stores an Anthropic API key (`sk-ant-api…`, from the Claude Console) as the
  `claude_code` provider key. It is encrypted, write-only, and not an agent
  provider. `SandboxSession#runtime_environment` hands it to an
  `app_runtime` backend as `ANTHROPIC_API_KEY`, so the checkout can run
  Claude Code sessions. Claude subscription tokens (`claude setup-token`)
  are refused, as Anthropic's terms require (see the upgrading note above).
  `/api/provider_keys` rows now carry `kind` (`key`, `host` or
  `connection`) and `needs_replacing`.
- **GitHub connections and checkout sandboxes** (`actionagent`, #477).
  Settings -> Integrations connects GitHub over OAuth
  (`ActionAgent.github_client_id` / `github_client_secret`, or
  `GITHUB_CLIENT_ID` / `GITHUB_CLIENT_SECRET`), stores the token encrypted,
  and lets the owner choose which repositories the workspace may use. Only
  repositories GitHub lists for the token can be selected. A new
  `app_runtime` sandbox type checks out one of them: the backend receives
  `sandbox_session.checkout_spec` (repository, ref, clone URL, token),
  boots the app, and returns `mcp_url` / `mcp_token` from `create_sandbox`.
  The session is then an MCP server keyed `sandbox:<session_id>`. An agent
  that lists that key in `mcp_servers` runs, and is evaluated, with the
  checkout's own tools. Lookups are scoped to the agent's owner. Run
  `rails g action_agent:install` to add the
  `create_active_agent_github_connections` migration.

- **Ollama hosts are testable and can be remote** (`actionagent`). Settings ->
  Provider API Keys gains a **Test connection** for Ollama that reports
  whether the server is reachable, the round-trip time and the models it
  serves, before or after saving (`POST <mount>/api/provider_keys/test`,
  read-only). The host is accepted as a bare server address
  (`http://localhost:11434`; the OpenAI-compatible `/v1` path is added) and
  an optional **API key** is stored beside it and sent as a Bearer token,
  for a server behind an authenticating proxy or Ollama Cloud. The agent
  builder's live Ollama model list uses the same probe and key. When no host
  is configured the card shows the host app's `config/active_agent.yml`
  default. The install generator emits a guarded `add_provider_key_api_key`
  migration for existing installs; re-run
  `bin/rails generate action_agent:install --skip` and `bin/rails db:migrate`.
- **A model comparison table on comparison runs** (`actionagent`,
  `activeagent`). A run over several models now leads its Models section
  with one row per model, best first: passed, mean score, average latency,
  average tokens per scenario, cost (and per scenario), and the model's
  typical fault — its most frequent one with the diagnosis of a result that
  carries it. The scenario suite panel, the sampling run detail and the
  standalone HTML report (`ActiveAgent::Evals::ReportHtml`) all render it.
- **What to fix, filtered by model** (`actionagent`, `activeagent`). On a
  comparison run the fix list takes a model chip, narrowing to the items
  attributed to that model and counting what that model alone produced,
  since one model may need more instruction than another. The standalone
  report filters through radio chips and stylesheet rules — it still ships
  no script.

- **A publisher can check its collector before a run** (`activeagent`).
  `ActiveAgent::Evals::Publisher#verify!` asks the collector whether it is up
  and accepts the key before a run is paid for. It posts an empty JSON object,
  which a compatible collector refuses with a 422 naming `version`, without
  storing anything; anything else raises `Publisher::Error` with a delivery's
  status, detail and guidance. `Publisher#endpoint` returns the collector URL.

### Changed

- **Collector rejections say what the status means** (`activeagent`). A
  `Publisher::Error` for a 401, 403, 404, 415 or 501 rejection names a refused
  key, an account an operator must act on, an endpoint that is not a
  collector, a rewritten `Content-Type`, or an install with no evaluation
  store, in place of the generic guidance.

### Fixed

- **A nested scenario expectation written as one value** (`activeagent`).
  `ScenarioParser` now stores `{ expectations: { contains: "30" } }` as a
  list of one, the shape the persisted scenario and the dashboard's matrix
  read; an object-list import with a lone value used to break the suite
  panel. The matrix also tolerates scenarios persisted before this.

## [1.7.2] - 2026-09-29

Releases `activeagent` and `actionagent` 1.7.2 from one tag. A patch on 1.7.1:
the RubyLLM provider runs on ruby_llm 1.16 and 2.x, where 1.7.1 required 1.x.
Apps on the RubyLLM provider need ruby_llm 1.16 or later; earlier 1.x
releases lack the APIs the provider calls. No migrations.

### Changed

- **The RubyLLM provider supports ruby_llm 1.16 and 2.x** (`activeagent`).
  The adapter handles 2.x's tool interface, token limits, embedding model
  objects, usage and finish reasons while keeping the 1.16 API working.
  Requiring `>= 1.16, < 3` prevents Bundler from selecting an older 1.x
  release without the APIs the adapter calls. Rails main can now resolve
  RubyLLM 2.x alongside Active Storage's Marcel 2 dependency. CI also runs
  the full suite with RubyLLM 1.16 to retain coverage of that version.
  Unsupported-version errors name the loaded version and both bounds (#508).

## [1.7.1] - 2026-09-29

Releases `activeagent` and `actionagent` 1.7.1 from one tag. A patch on 1.7.0:
the Evaluations page picks the judge and compared models from the provider
catalogs, `GET /api/provider_models` lists the host's RubyLLM registry, and
the RubyLLM provider requires ruby_llm 1.x and sends tool calls and structured
output in the shape ruby_llm reads. No migrations.

### Added

- **Model pickers on the Evaluations page** (`actionagent`). The judge model
  and the models to compare, on the new-evaluation form and on a scenario
  suite, are chosen from type-ahead suggestions, and a model the suggestions
  lack can still be typed. The compare fields hold one removable chip per
  model and still submit the same comma-separated list.
  - With scenarios, the suggestions are the catalogs the agent builder uses,
    for the providers the owner's runs have credentials for. A model whose
    name alone would run elsewhere is offered with its provider in front, as
    `ModelSpec.parse` reads it: `ollama/llama3.2`, or
    `openrouter/anthropic/claude-sonnet-4.5` for OpenRouter's copy of an
    Anthropic model.
  - Without scenarios, a compared model selects the generations recorded
    under its name, usually the provider's dated id, so the suggestions are
    the names the agent's generations were recorded under, from the new
    `GET /api/agents/:id/recorded_models`. Adding or clearing the scenarios
    renames the catalog models already chosen to match.
  - The judge field suggests the models of the provider the judge runs on
    and says which provider that is, or that the credentials deciding it
    could not be read.

  `GET /api/evaluations` reports that provider as `judge_provider` and the
  providers runs can use as `model_providers`
  (`AgentExecutionService.available_providers`). Runs and their judge use
  the evaluated agent's owner's credentials, so both fields describe that
  owner's when `agent_id` scopes the list, and the signed-in owner's
  otherwise. `judge_provider` is null when no provider has credentials, and
  also when reading them raised, which `judge_provider_error: true` marks.
  `model_providers` leaves out a provider whose credentials cannot be read.
  Either way the list still loads.
- **`GET /api/provider_models` lists the host's RubyLLM registry**
  (`actionagent`). When the host app loads RubyLLM, the chat models its
  registry lists for the provider that take and return text (RubyLLM's
  bundled catalog, or the host's own model table) follow the live or curated
  list, each once, so the builder's preselected default is unchanged. That
  leaves out the speech, transcription, moderation and completion-only
  models RubyLLM counts as chat models, which its registry lists with no
  modalities or as taking audio, and with them the few chat models it lists
  with no modalities, which can still be typed. A registry that raises is
  logged and leaves the list as it was.

### Changed

- **The RubyLLM provider requires ruby_llm 1.x** (`activeagent`). ruby_llm
  2.0 renamed the APIs `RubyLLMProvider` calls, and the open `>= 1.0`
  requirement let `bundle update` install it. The provider now requires
  `~> 1.0` until it supports 2.0 (#502). Loading it with an unsupported
  version names the supported range and the loaded version, instead of
  asking for a gem that is already in the Gemfile. Pin
  `gem "ruby_llm", "~> 1.0"` if your bundle resolved 2.0.

### Fixed

- **Tool calls sent back through the RubyLLM provider** (`activeagent`).
  After a tool ran, the follow-up request repeated the model's tool call
  with its arguments as a JSON string where ruby_llm expects a Hash: OpenAI
  received them JSON-encoded twice, and Anthropic received a string for
  `tool_use.input`, which its API requires to be an object. The same
  happened when a stored conversation containing a tool call was replayed.
  The provider now hands ruby_llm the parsed arguments (#501).
- **Structured output through the RubyLLM provider** (`activeagent`). A
  `json_schema` response_format reached ruby_llm unchanged, but ruby_llm
  reads `{ name:, schema:, strict: }`, so OpenAI received a schema with a
  null name and body, and the Anthropic request raised inside ruby_llm
  before it was sent. The provider now converts it, naming the schema
  `response` and making it strict unless the format says otherwise, as
  ruby_llm's own `with_schema` does. A `text` format asks for plain text;
  `json_object`, which ruby_llm has no mode for, and a `json_schema`
  without a schema now raise `ArgumentError` instead of sending a request
  the API rejects (#501).
- **`ActionAgent::ProviderKey.credentials_for(owner)` and
  `.apply_to(config, owner:)`** (`actionagent`) hand an owner's API keys to
  code outside the engine — `{ "openai" => "sk-..." }`, or written through
  `<provider>_api_key=` onto a `RubyLLM.context` config block or anything
  shaped like one, returning the providers written rather than the keys. A
  key is looked up in the order the engine's runs use: the host's
  `provider_credentials_resolver`, then the owner's saved row. A resolver
  answer that sends a provider to another endpoint (`uri_base`, `base_url`,
  `api_base`, `host`) leaves it out, so a gateway's key never reaches the
  public endpoint. On an install with an owner model, the owner must be an
  instance of the model it keeps keys by, since rows are scoped by its id
  alone; anything else raises `ArgumentError`. A saved credential that no
  longer decrypts is skipped with a warning naming the error class, never
  the value.

## [1.7.0] - 2026-09-24

Releases `activeagent` and `actionagent` 1.7.0 from one tag. A minor release:
a mounted engine collects the evaluation reports applications publish with
`ActiveAgent::Evals::Publisher`, whose failures now say what the collector
refused and whether to retry; observed agents read their own traces in
evaluation criteria, the Tools and Traces tabs and deploy markers; host apps
extend the engine's models and controllers through concerns and mirror their
agent classes into the dashboard; and the Evaluations page is rebuilt around
runs. Run the install generator after upgrading (see Upgrading below).

Upgrading: the install generator emits two new migrations, both guarded
column by column: `ensure_agent_release_columns`, which adds the agent release
columns an install generated fresh on 1.6.2-1.6.4 never got (and those on
tables with a custom `table_name_prefix`), and `add_evaluation_report_identity`
for the evaluation report collector. Re-run
`bin/rails generate action_agent:install --skip` (`--skip` keeps your
initializer) and `bin/rails db:migrate`. A traces-only install needs neither;
if you re-run the generator there, pass `--traces_only` again, or it emits the
whole dashboard schema. Nothing else changes until an application publishes a
report to the mount.

### Added

- **Host concerns for the engine's models and controllers** (`actionagent`).
  `ActionAgent.model_concerns` is included into
  `ActionAgent::ApplicationRecord` as it loads, and so into every engine
  model; `ActionAgent.controller_concerns` into
  `ActionAgent::ApplicationController`, ahead of its own callbacks, and so
  into every dashboard controller. (The ingest endpoint,
  `Api::TracesController`, inherits `ActionController::API` and keeps its
  own bearer-token authentication; it is not touched.) Entries are modules
  or their names, resolved
  when the class loads. A host that pins the engine's tables to one database
  connection, or carries its session helpers onto the dashboard's
  controllers, configures that here instead of reopening the classes from a
  `to_prepare` block.
- **The Evaluations page is rebuilt around runs** (`actionagent`). Evaluations
  are the top level; every run is kept and listed with its movement against
  the run before it (`+3 passed vs #2`, `partial run`, `#1 failed`), and a
  sampling evaluation's run opens to a page of its own at
  `<mount>/evaluations/:id/runs/:run_id` — a scorecard per model cohort, the
  judge's verdict, the criteria × models matrix and what the run asks to fix.
  A scenario suite's runs are the same full-width list; a row selects the run
  the suite's model scorecards, fix items and scenario matrix show.
- **What a run cost is two figures, not one.** The agent's spend — what the
  replayed or sampled interactions cost to serve, with a `per_interaction`
  rate, the operating cost a per-conversation budget is set against — is
  reported apart from the judge's, the judge model's own calls, which run
  agent-to-agent and offline. Every judge call is metered under what it was
  for (`scores["_judge_usage"]`: calls, tokens, estimated cost and how many
  calls scored, recommended, ruled or authored KPIs), and `EvaluationRun#usage`
  carries both sides. The page shows them on every run row, on the run, on a
  page tile and in the footer, so the cost of operating an agent is never
  inflated by the cost of checking it.
- A generation-sampling run records `scores["_cohorts"]`: per model, how many
  generations were sampled, how many cleared every criterion, their latency
  and tokens, and what those interactions cost to serve.
- `GET /api/evaluations` carries `run_count` and a `previous_run` summary per
  evaluation, and every serialized run its `number` in the evaluation's
  history, oldest first.
- The dashboard's object lists hold their metric columns in place: a trace,
  interaction or evaluation run with nothing in a column prints a dash there
  rather than sliding its neighbours over (`MetaStrip`).
- `ActiveAgent::Base.rendered_instructions` renders an agent's instructions
  outside a generation, for a dashboard mirroring the class and for tests
  asserting what a model is told. Both otherwise reached a private renderer
  through `send`.
- `ActionAgent::AgentSync` mirrors host agent classes into dashboard `Agent`
  records, setting the `agent_class_name` that `AgentRelease` already expects a
  host to have written. The code owns what an agent is (name, description,
  instructions, tools — rewritten every sync); the operator owns how it runs
  (provider, model, status — set on create and preserved), so a model chosen in
  the dashboard survives the next deploy.
- `ActionAgent.run_host_agent_classes` (default `false`) runs an agent that
  mirrors a host class as that class, rather than as one rebuilt from the
  record's `tools` and `instructions` columns. Dashboard-authored agents, which
  name no class, keep using the dynamic runtime either way; a class name that no
  longer resolves falls back to it rather than failing the run.
- MCP servers take `allowed_tools` and `require_approval` in the common
  format. OpenAI's Responses API receives both as given; Anthropic receives
  `allowed_tools` as an `mcp_toolset` entry in `tools` (every other tool of
  the server disabled), beside any tools the request already declares
  (#328, by @dark-panda).
- **A mounted engine collects published evaluation reports** (`actionagent`).
  An application that runs its agents itself and evaluates them in-process
  publishes the finished report with `ActiveAgent::Evals::Publisher`; until
  now a self-hosted install had nowhere to receive it. On a full install (not
  one generated with `--traces_only`, which answers 501),
  `POST <mount>/api/evaluation_reports` takes the version-1 envelope and
  returns the receipt the publisher checks, and
  `ActionAgent::EvaluationReportImport` stores it as the engine's own rows:
  the observed agent for the report's `source` and `agent_name`, an evaluation
  named for its suite and scope (`orders (eu, support)`), its scenarios, and a
  complete run with a result per scenario and model. The Evaluations page
  shows it the way it shows a run the dashboard executed, with the summary
  recomputed from the stored results. The endpoint authenticates exactly as
  trace ingest does (`ingest_api_key`, or the tenant's key in multi-tenant
  mode), takes only `application/json`, and places a report's agent wherever
  `trace_owner_resolver` puts that tenant's traced agents. A `run_id` is
  stored once per tenant, or once per install, and compared exactly: 201 for a
  new report, 200 for an identical retry, 409 for different content. Invalid
  reports, and an evaluation name the report does not own, are 422; a cap an
  operator has to lift (observed agents per owner, 100 evaluations per agent,
  2,000 scenarios per evaluation) is 403; a new report over the new
  `:evaluation_report` quota kind or past 30 new reports a minute from a key
  is 429. An identical retry is never refused by the quota or the rate limit.
  Bodies over 2 MiB are 413, and Rails never parses the body into params, so
  nothing past the limit is read. `usage_recorder` is told
  `:evaluation_report` for each stored report. Evaluation runs gain
  `external_tenant`, `external_run_id` and `external_report_digest`, unique on
  the first two (binary on MySQL); see Upgrading above.
  `docs/evals/publication.md` documents the endpoint.

### Changed

- The engine's judge blocks take `ActiveAgent::Evals::Judge`'s `kind:`, so a
  scenario run's score, recommendation and verdict calls are metered apart.
- `ActionAgent::TelemetryTrace` inherits `ActionAgent::ApplicationRecord`
  like every other engine model (`actionagent`), so it carries the model
  concerns above, `AdapterAware` and the ownership API (`owner_association`,
  `for_owner`) from the same place. Its table name is unchanged.
- `Api::TracesController`'s bearer authentication and its 429 quota body
  live in `ActionAgent::Api::IngestAuthentication` (`actionagent`), which the
  evaluation report collector shares. A host subclass that overrides
  `authenticate_api_key!` is unaffected. The tenant's
  `increment_telemetry_usage!` is still called for each trace ingest request,
  and not for a report post.
- `add_agent_releases` reads `ActionAgent.table_name_prefix` for the tables
  it alters (`actionagent`), so a newly generated copy works on an install
  with a custom prefix. The trace table keeps its fixed name.
- A collector's rejection of `ActiveAgent::Evals::Publisher` says what it
  refused and whether to retry. The message carries the `error` string of a
  JSON object response body beside the HTTP status — control characters and
  runs of whitespace collapsed to one space, the API key replaced with
  `[FILTERED]`, cut to 200 characters; nothing else from the body — and what
  to do next: never retry the report under the same `run_id` on a 409,
  publish a smaller selection on a 413, correct the report on a 422, retry
  later on a 408, 429 or 5xx, and resolve the cause first on anything else,
  such as a 401 or 403. `Publisher::Error` carries `status`, `detail` and
  `retryable?`.

### Deprecated

- Assigning `ActionAgent.base_controller_class`, which has never been
  consumed, warns through `ActionAgent.deprecator` and points at
  `controller_concerns`. The accessor is removed in 2.0.

### Fixed

- Telemetry criteria (`trace_error_rate`, `trace_latency`) score an observed
  agent from its own traces (`actionagent`). They selected traces by
  `Agent#telemetry_agent_class`, which appends `Agent` to a class name
  lacking it, so an agent observed from an application reporting `SupportBot`
  found no traces and scored nothing, and observed agents of one class ending
  in `Agent` read each other's actions. `Agent#telemetry_traces` selects the
  traces `AgentRegistrar` attributed to the agent, plus unattributed ones with
  its service, class and action. Deleting an observed agent leaves its traces
  unattributed, so the agent registered again for them still reads them. The
  agent's Traces tab, its Tools tab usage
  columns and the Interactions list filtered to it use the same selection. The
  Traces tab asks for it with `GET /api/traces?agent_id=`, which answers 404
  for an agent the caller cannot see; `agent=` still filters by class. On the
  Metrics page filtered to a class, an observed agent's deploy markers now
  show under the class its traces report (`Agent#reported_agent_class`).
  Authored and mirrored agents read the traces they did before.
- `Agent.prompt(...).generate_later` and `Agent.embed(...).embed_later` run
  their job instead of raising `ArgumentError: unknown keywords` in the
  worker (#346).
- The agent builder and editor can reach every model a provider serves: the
  OpenRouter catalog is no longer cut to its first 100 ids, and the model
  field is a type-ahead over the catalog that also takes an unlisted id
  (`actionagent`, #427).
- A rejected Create Agent shows its validation errors on the builder — a
  summary and a message under each field — instead of leaving the form
  silently in place. `POST`/`PATCH /api/agents` 422s carry `field_errors`
  beside `errors` (`actionagent`, #426).
- An engine agent is refused a provider whose client gem the host has not
  installed (`openai` for OpenAI, Ollama and OpenRouter; `anthropic` for
  Anthropic) when the provider is chosen, with a validation error naming
  the gem, instead of failing on its first run (`actionagent`, #416).
- A fresh `action_agent:install` creates the agent release columns with the
  dashboard tables (`actionagent`): `release_digest` on agents,
  `release_digest` and `revision` on agent versions, and `agent_version_id`
  on agent runs and evaluation runs. The generator emits `add_agent_releases`
  before the create-table migration, so on a fresh install it found none of
  those tables and added nothing, and creating an agent run or an evaluation
run raised `NoMethodError` on `agent_version_id`. An install generated
that way on 1.6.2-1.6.4 gets the columns from the new
`ensure_agent_release_columns` migration (see Upgrading above).
- Every failure of `ActiveAgent::Evals::Publisher` to deliver a report
  raises `Publisher::Error`. A malformed response (`Net::HTTPBadResponse`,
  `Net::HTTPHeaderSyntaxError`, or a `Zlib::Error` from corrupt compression)
  escaped as its own class and is now a retryable `Publisher::Error`. A
  report that cannot be encoded as JSON (invalid UTF-8, `NaN`, nesting too
  deep) is now a non-retryable one raised before anything is sent: it escaped
  as `JSON::GeneratorError`, or was blamed on the collector as invalid JSON.
  Only a network failure keeps its underlying error as `cause`, so a response
  body or report content never reaches a log through the exception chain.
  Invalid arguments raise `ArgumentError`, now also for a `report` that does
  not convert to a hash (a string raised `NoMethodError` and `nil` published
  an empty report) and a `nil` timeout (`TypeError`).
- The publisher strips whitespace around its API key, so the key it sends is
  the one it filters from a collector's explanation, and refuses a key with
  characters other than visible ASCII.

### Security

- The dashboard's JSON API verifies the CSRF token (`actionagent`, #461). It
  authenticates with the host's session cookie but had opted out of forgery
  protection. The dashboard now sends the page's token with every mutating
  request from one fetch shim; the MCP facade and trace ingest, which
  authenticate by bearer token, stay exempt. A rejected request answers
  `422` with `code: "invalid_csrf_token"`. Hosts that re-enabled protection
  themselves (`ActionAgent::Api::BaseController.protect_from_forgery`) can
  drop that line.

## [1.6.4] - 2026-09-22

Releases `activeagent` and `actionagent` 1.6.4 from one tag. A patch on 1.6.3
carrying one fix to `SchemaTools`, for a filter that answered confidently and
wrongly instead of failing.

### Fixed

- A Rails enum is offered to the model as its names (`{type: "string", enum:
  [...]}`) instead of the integer backing it. `SchemaGenerator` reads enums from
  inclusion validators and never consulted `defined_enums`, so a `status` column
  reached the model as a bare integer with no labels.
- A filter value outside an enum — alone or inside an IN list — is rejected,
  naming the valid values, instead of matching no rows. `status: "pending"`
  returned `{count: 0}`, which an agent reports as a fact, indistinguishable
  from "none match". Same reasoning as the unknown-operator rejection in
  `range_predicates!`.
- An enum is no longer offered the range form. Its integer backing is a
  declaration-order artefact, so `status: {gt: 1}` was a meaningless filter that
  still returned a confident count.

## [1.6.3] - 2026-09-18

Releases `activeagent` and `actionagent` 1.6.3 from one tag.

A release about telling the truth on the screens that report what happened.
The context meter now divides the provider's own `prompt_tokens` among its
segments instead of subtracting estimates from it, and sizes each piece —
tool schemas, MCP schemas, instructions and the transcript — before the span
clips it for storage; previously a trace with dense tool schemas showed a
large message history that was never sent. An adapted replay is metered as
one execution like any other, so a host that supplies its own runtime is no
longer silently uncounted, and a spec naming a provider the agent cannot
serve now fails before the replay rather than reaching it.

Three seams hosts were reaching around become API. `ActiveAgent::Evals::Correlation`
joins `Runner`'s `around_evaluation:` hook to a telemetry backend's trace
scope, so a report row links back to the conversation behind it. A `Judge`
block that accepts `kind:` is told whether it is scoring, recommending or
writing the verdict, instead of matching on the gem's own instruction prose.
`Agent#generations` replaces the polymorphic join hosts were copying out of a
private service method.

Upgrading: no migration, and nothing that already worked changes. The judge
keyword reaches only a block that asks for it, so existing judges are
untouched; `Evaluation#replace_scenarios!` keeps `:destroy` as its default.
Adapters should drop any `ActionAgent.record_usage` call of their own, which
now double-counts, and any provider allow-list check of their own, which is
now dead code.

### Added

- The prompt span records how large the tool schemas actually are, as
  `prompt.input.tools.tokens`, `prompt.input.mcp_tools.tokens`,
  `prompt.input.instructions.tokens` and `prompt.input.messages.tokens`. The
  transcript's size is measured before the span trims the history to the turns
  that fit, the others before their content is clipped. The content attributes
  beside them are previews clipped for storage — and on the SDK path the tool
  attribute is a roster of names and parameter keys, several times smaller than
  the schema the model is sent — so a reader that sized the context from one
  understated tool pressure badly.
- MCP tool schemas are attributed apart from the toolbox's, so the context meter
  can name which half fills the window.
- `Evaluation#replace_scenarios!` takes `on_removed:` — `:destroy` (the
  default, unchanged) or `:disable`, which keeps a scenario the suite no
  longer names as `enabled: false` so earlier runs' results still resolve.
- **An evaluation's traces link back to the result that caused them.**
  `ActiveAgent::Evals::Correlation` joins two APIs the module already had but
  never connected: `Runner`'s `around_evaluation:` hook and its `metadata:`
  run identity, and a telemetry backend's per-block agent scope. A run mints a
  `run_id`, each evaluation a `result_id`, and both ride every trace opened
  inside them as `eval.`-prefixed attributes; the trace ids travel the other
  way onto `result.replay.metadata` — `trace_id` for the replay,
  `judge_trace_ids` for the judge calls that graded it, with a run-level
  verdict landing on the run metadata the Report carries rather than on
  whichever result was evaluated last. The tracer is injected, so the module
  takes on no telemetry dependency and `require "active_agent/evals"` still
  loads on its own. Hand the object to `Runner.new(around_evaluation:)`
  directly; a plain lambda there keeps working unchanged.
- A `Judge` block that accepts `kind:` is told which of the judge's three calls
  it is serving — `:score`, `:recommend` or `:verdict` — so a host can trace,
  budget or model them separately. Previously the only signal was the
  `instructions` string, so hosts matched against the gem's own
  `RECOMMEND_INSTRUCTIONS` / `VERDICT_INSTRUCTIONS` constants; rewording one
  then sent every such host quietly down its `else` branch, mislabelling traces
  rather than failing. The keyword reaches only a block that names it or
  collects `**`, so judges taking `instructions:` and `prompt:` are unaffected.
  (#462)
- `Agent#generations` reads the generations recorded against an agent, with
  `Agent#agent_contexts` beside it. Generations hang off `AgentContext`
  polymorphically, so reaching them meant hand-writing that join — the engine
  did it itself in a private service method a host could not reuse, which now
  uses the association instead. Destroying an agent still leaves its contexts
  alone, as it always has. (#464)

### Fixed

- The dashboard's context meter divides the provider's own `prompt_tokens`
  among its segments instead of subtracting its estimates from it. Charging the
  difference to one segment made "Messages" absorb the whole approximation
  error, so a trace with dense JSON tool schemas read as a large message history
  that was never sent. The transcript is one of the divided segments: dividing
  only the rest would hand its share to the segments that remained, so a long
  conversation reported an enormous system prompt and no history at all.
- A host that supplies a `scenario_evaluation_adapter_resolver` now has its
  replays metered as executions, one per scenario x model, the same unit the
  default path records. Previously an adapted replay was counted only if the
  host remembered to call `ActionAgent.record_usage` itself.
- A scenario evaluation whose selected models name a provider the agent cannot
  serve fails with `ArgumentError` before any replay runs. A spec handed back
  as a Hash naming both `provider` and `model` bypassed the `providers:`
  allow-list, so the run reached the replay with a provider nothing serves.
## [1.6.2] - 2026-09-16

Releases `activeagent` and `actionagent` 1.6.2 from one tag.

Agents gain releases: a digest of everything the model is given, cut on
deploy and pinned to every trace, run and evaluation run, so a score is a
statement about a specific release and a regression is attributable to the
change that caused it. Around it, five dashboard fixes: an evaluation
created on MySQL can be run, the Tools tab reads the same `agent.tools` the
runner does, a container-valued query parameter is coerced instead of
raising, a recording's detail response no longer carries the visitor's
cookies and web storage, and the MCP endpoint answers an unsupported method with 405
instead of the dashboard page. `sign_in_path` and `sign_out_path` are now
documented.

Upgrading: the install generator emits a new `add_agent_releases` migration
(guarded column by column); run it. Cutting a release is
`rake action_agent:agents:release[REVISION]` in the deploy.

### Added

- **Agents have releases, and every trace, run and evaluation says which one
  it ran under.** `ActiveAgent::Release` gives each agent class a digest of
  what the model is given — provider and model, generation options minus
  credentials, the actions, the prompt templates on disk, and the tools and
  delegations it declares — so two deploys of the same agent share a digest
  and any change to those inputs is a new one, with no number to bump.
  `ActiveAgent::Release.revision` carries the deploy alongside (a git SHA;
  read from `SERVICE_VERSION`, `GIT_SHA`, `KAMAL_VERSION` and friends when
  not set). The instrumentation stamps `agent.version` and `agent.revision`
  on every generation's root span, and every trace gets `service.version`.
  In the dashboard, `rake action_agent:agents:release[REVISION]` cuts an
  `AgentVersion` for each agent whose code changed since the last release —
  idempotent, so it belongs in the deploy — `rake action_agent:agents:versions`
  lists them, and `Agent#record_release!` is the call behind both for a host
  that syncs agents its own way. Traces are pinned to the release their root
  span names, runs and evaluation runs to the version current when they
  started (`agent_version_id` on all three; the install generator emits the
  migration). A version's JSON carries `release`, `release_digest` and
  `revision`, so the Versions tab tells a deploy from an edit. For that to
  reach a host's own agents, a trace from a class the host mirrors into the
  dashboard is now attributed to that mirror — the registrar matched only on
  service, class *and* action, so every code-path trace registered an
  observed per-action twin beside the synced record and could never be
  pinned to its release.

### Fixed

- **An evaluation created on MySQL can be run.** MySQL cannot give a JSON
  column a default, so an evaluation saved there without `config` read it
  back as `nil`, and `compare_models` raised before the runner did anything
  else. `config` and `criteria` now read as the empty value their column
  default supplies on other databases. (#417)
- **The Tools tab now says which schema tools an agent is offered, and
  lets you change it.** The editor listed every schema tool as enabled and
  read-only whatever `agent.tools` held — *"a checkbox that cannot add or
  remove the tool is a control that changes nothing"* — while evaluations,
  dashboard runs and the MCP facade offered exactly what that column named.
  An agent whose roster had been emptied over the API ran a suite with no
  tools (1/8, `expected tool not called ×6`) under a tab reading "12
  enabled". A schema tool's row now reads the roster and is switchable, and
  every schema tool the host declares has a row, off unless the roster names
  it — any agent may enable any of them, and a tool switched off has to keep
  its row to be switched back on. A tool the agent class declares in code is
  still reported rather than selected: the class offers it, and no checkbox
  could change that.
- **A container-valued query parameter no longer 500s the dashboard API.**
  `page`, `per_page`, `days`, `minutes`, `limit` and `after_sequence` were
  read with `to_i`, which neither an Array (`minutes[]=1&minutes[]=2`) nor a
  nested object (`page[x]=1`) answers. `Api::BaseController` now coerces
  them: a multi-valued parameter means its first value, a nested object falls
  back to the default, and the clamps that bounded the number still apply.
  `sandboxes#compare` answers a `providers` value that is not a list of
  names with a 400 instead of a `NoMethodError`.
- **A session recording's `show` no longer returns the visitor's cookies and
  web storage.** Every other read path redacted the handoff state, but the
  detail response carried `cookies`, `session_storage` and `local_storage`
  unscrubbed, both as its own key and nested inside `metadata`. Both are now
  stripped; only `#handoff` returns them, to the recording's owner. (#456)

## [1.6.1] - 2026-09-16

Releases `activeagent` and `actionagent` 1.6.1 from one tag.

A patch for two defects that share a failure mode: each one turns a broken
run into a plausible-looking success rather than an error. A date filter that
matched nothing reported zero instead of raising, and an agent reported that
zero as fact; telemetry that was enabled but never instrumented wrote no
traces while every configuration signal read healthy. Neither surfaced in a
test suite, because neither produces a failure — only a confident wrong
answer and an empty table.

No new public surface and no behaviour change for anything that was already
working, so a patch under semver. Suites that filter on a date column will
report different — correct — numbers after upgrading; read the first run as a
corrected baseline.

### Fixed

- **A range filter on a `SchemaTools` column no longer matches nothing and
  reports zero.** `permitted_filters!` validated the column against the
  allowlist but passed the value through untouched, so a range hash reached
  `where` unrecognized and Rails compiled `where(due_date: {"before" => x})`
  to `due_date = NULL` — a predicate that matches no row. The tool returned
  `{count: 0}` with no error and the model read it as a truthful empty
  answer: "0 overdue tickets" against a database holding four. Equality
  filters were unaffected, which is why this went unnoticed. Comparisons are
  now built through Arel with the column's own type cast, under the operators
  `before`, `after`, `lt`, `lte`, `gt`, `gte`, `on_or_before` and
  `on_or_after`; two bounds may be given together to express a window; and an
  operator outside that set raises `UnpermittedAttribute` rather than
  returning zero, consistent with how an undeclared column is already
  rejected. Ranges are offered for date, datetime, time and numeric columns
  only — a lexical `>` on a name column answers a question nobody asked.
- **A range filter is now discoverable.** `filter_properties` described a date
  column as a bare `{type: "string", format: "date"}`, so the tool surface
  could not express "before today" at all and a model asking the question
  correctly still had no way to ask it. Comparable columns are now offered as
  `anyOf: [scalar, range object]`, with the operator roster in the schema.
- **Telemetry enabled from a host app's initializer now installs
  instrumentation.** The railtie prepended `GenerationInstrumentation` only
  when `Telemetry.enabled?` was already true as railties ran — before
  `config/initializers/*.rb`. An app that configures telemetry in its own
  initializer, which is what the documentation shows, was therefore never
  instrumented: `enabled?` answered true, `local_storage` was on, the trace
  model resolved and the store lambda worked when called directly, and no
  generation ever produced a span to store. `configure` now installs as well
  when the resulting configuration is enabled; `instrument_telemetry!` is
  idempotent, so the railtie path and the configure path cannot
  double-prepend and initializer order stops mattering.

## [1.6.0] - 2026-09-14

Releases `activeagent` and `actionagent` 1.6.0 from one tag.

A minor, not a patch. The cycle that began after 1.5.2 gives an agent a
caller — `current_user`, carried from whatever authenticated the call into
every `before_action`, every tool, every delegated sub-agent, every run over
MCP and every evaluation replay — so an authorization gem has something to
decide against. Around it: schema tools defined at runtime rather than only
in a file, a generator that writes the first one, those tools served
directly over MCP, and an evaluation that calls a fabricated answer a fault
instead of grading it as an honest gap. That is new public surface in both
gems, which is a minor under semver even though 1.5.2 shipped a feature as a
patch.

Two notes for upgrades. `tools_succeeded` is now awarded only for a tool the
scenario expected, so a suite that was quietly scoring wrong-tool runs as
partial successes will report lower — read the first run as a corrected
baseline. And `actor:` is now stripped from tool arguments and from
`params[params][actor]`: the caller is a property of the run, set once by
whatever authenticated it, and can no longer be named by the model or by a
client.

The engine's floor on the framework (`activeagent >= 1.4`) is unchanged and
still correct: 1.6.0 satisfies it.

### Added

- **An evaluation replay runs as the evaluation's owner.** The scenario runner
  handed `Agent#test_execute` no caller, so every tool a replay called ran
  unattributed and a host scope answered empty — the suite graded an agent
  that never saw a row. When agents are owned per user, a replay now runs as
  the user who owns the evaluation, as a run over MCP runs as the key's
  owner. A multi-tenant install still replays unattributed (an account is who
  is billed, not who is allowed) unless a host adapter runs the suite itself.
- **The MCP facade serves the host's schema tools directly.** `tools/list`
  at `POST <mount>/mcp` now offers every tool the dashboard's discovered
  `ActiveAgent::SchemaTools` classes generate — `find_<records>`,
  `count_<records>`, `get_<record>` — beside the `run_<slug>` agents, each
  with its own parameter schema, and `tools/call` runs one as the key's
  caller through the host's own scope, exactly as it would inside an agent
  run. A client that only needs the rows no longer has to ask an agent for
  them. A boundary violation is a tool result with `isError`, a refusal from
  the host's scope is a JSON-RPC `-32003`, and neither the execution switch
  nor the execution quota applies, because nothing generates. Set
  `ActionAgent.mcp_schema_tools = false` to keep the tools reachable only
  through agents. Closes #439.
- **A delegated run inherits its parent's caller.** `delegate_to` hands the
  sub-agent the parent's `current_user` before its action runs, so its own
  `before_action` callbacks and any scope its tools read through decide
  against the same person. A parent authorized as one user no longer hands
  its specialists an unattributed run — which a correctly written host scope
  reads as "no access", a wrong answer wearing a right one's clothes. A
  parent with no caller still delegates an unattributed run, never someone
  else's.
- **`rails generate active_agent:schema_tools Reservation`** writes a starter
  `ActiveAgent::SchemaTools` class under `app/agent_tools`. It exposes nothing
  beyond `id` until a column is moved into `filterable` or `returns`; every
  column the model has is listed, commented out, with its type, so the
  allowlist is a review step rather than a blank page, and columns that look
  like secrets are left off the list. Reads are scoped through
  `<Model>Policy::Scope` when it exists (`--policy` / `--no-policy` decide
  explicitly). This is #440's second option: the roster is still declared,
  once, but the declaration is no longer written from scratch. (#440)
- **An agent knows who it is running for, so an authorization gem has
  something to decide against.** `ActiveAgent::Base#current_user` carries the
  caller, assigned by whatever authenticated the call
  (`MyAgent.as(current_user).ask(...)`) and readable from every
  `before_action`, so Pundit, CanCanCan or Action Policy authorize an agent
  the way they authorize a controller. A refusal inside a tool call is
  returned to the model as `{ error: ... }` so it can say it is not allowed;
  a refusal anywhere else is raised to the caller. `denies_with` names a
  gem's own error as a refusal.
- **The dashboard fills that seam.** A run records the caller that started it
  (a Global ID, so a worker on another machine authorizes as the same
  person), passes it to every tool as `actor:`, and runs the agent through
  `as(actor)` — which is what a `SchemaTools` `scope` block has been waiting
  for since 1.5.0. `ActionAgent.agent_actor_resolver` overrides who that is.
- **Agents reached over MCP run as the key's caller** rather than
  unattributed, and an agent that refuses answers as a JSON-RPC error
  (`-32003`) instead of as an empty result.
- **Schema tools can be defined at runtime.** `ActiveAgent::SchemaTools.define(Reservation,
  filterable:, returns:, scope: | policy:)` builds the same bounded roster a
  file under `app/agent_tools` would — same allowlists, same `call`, named
  `ReservationTools` for logs — from a declaration held anywhere: a table, a
  dashboard form, a test. The class is registered under its model and a
  redefinition replaces the previous one, so a registry rebuilt on every
  change holds one class per model; `undefine` drops it. The dashboard
  discovers registry entries beside the files and lets a runtime definition
  supersede a file for the same model. What is persisted, and where, stays the
  host's decision; this is the seam a persisted declaration builds on. (#441)
- **A fabricated answer is now a fault.** `Diagnosis` raises `ungrounded_answer`
  when an agent that had tools called none, did not say it could not answer,
  and still stated specifics — a count, a record id, a date — that no tool
  supplied. Where the scenario names an expected tool, `expected_tool_not_called`
  says the same thing in its summary and carries `ungrounded: true`, so an
  invented answer no longer reads like an honest gap. Both reach the judge,
  which is what turns them into a suggested tool. An agent with no tools at all
  is not flagged: it answers from its instructions by design, and whether that
  is acceptable is the judge's grade, not a mechanical one. (#433)

### Changed

- **A wrong tool no longer outscores no tool.** `tools_succeeded` is awarded
  only for a tool the scenario expected (or any tool when it expects none):
  a tool that ran without erroring was evidence of the task only by accident,
  and a scenario that called the wrong tool scored higher than one that called
  nothing. (#433)
- **The judge reads more of a scenario's notes** — 1,500 characters rather
  than 300 — because a suite's notes are often its rubric and the "must not"
  clause tends to come last. (#433)

### Fixed

- **The caller can no longer be named by the model, or by the client.**
  `actor:` reached `AgentToolbox.call` in the same keyword namespace as the
  arguments a provider parsed out of a model's tool call, and
  `params[params][actor]` in an execute request would have won over the
  controller's own. Both are now stripped: the caller is a property of the
  run, set once by whatever authenticated it. Scoped `SchemaTools` reads are
  also excluded from the tool-result cache, so one caller's rows are never
  replayed for the next.
- **A superseded runtime tool class is no longer offered twice.** Discovery
  read every `SchemaTools` subclass out of `descendants`, where a class built
  at runtime stays until it is collected, so rebuilding a model's tools
  accumulated stale duplicates. Runtime-built classes are now read from the
  registry only. (#441)
- **A persisted model selection re-runs under the provider it ran under.**
  `Evals::ModelSpec.parse_all` re-parsed a round-tripped spec from its label,
  so `anthropic/claude-sonnet-4.5` run through OpenRouter came back as
  Anthropic's own `claude-sonnet-4.5` as soon as that provider's gem was
  installed — and the re-run failed for want of an Anthropic credential. A
  hash naming both `provider` and `model` is now rebuilt as it was; a bare
  label is still parsed. The dashboard's "re-run" of a saved selection is
  the path this fixes.
## [1.5.2] - 2026-09-11

Releases `activeagent` and `actionagent` 1.5.2 from one tag.

**1.5.1 was never tagged.** Its version bump reached `main`, but three PRs
that change `actionagent` merged alongside it, and that release deliberately
held `actionagent` at 1.5.0 — publishing it would have shipped the fix below
while leaving every dashboard change of this cycle unpublished, because
`release.yml` skips a version already on RubyGems. 1.5.2 supersedes it and
carries both gems. The 1.5.1 notes are kept below as the record of what that
bump contained.

### Added

- **Schema-derived agent tools.** `ActiveAgent::SchemaTools` turns an
  ActiveRecord model plus a declared boundary into a bounded, enumerable tool
  roster — `find_*`, `count_*`, `get_*` — with `filterable` and `returns`
  allowlists. An undeclared column is rejected rather than silently dropped:
  ignoring an unknown filter answers a broader question than was asked while
  still looking like success. Results are capped (25 default, 100 max) with a
  truncation marker the model can see. (#435)

- **Host tools reach the dashboard.** `ActionAgent.schema_tools` offers each
  generated tool beside `AgentToolbox`'s built-ins: individually selectable in
  the agent editor, dispatched by name at execution, and nameable in an
  evaluation's `tools:` expectation. Previously a declared schema tool was
  invisible — `definitions_for` returned nothing, the model received no
  schemas and invented tool names in prose while the run scored 0.0 for what
  looked like a model failure. (#435, closes #438)

- **Tools are discovered, not declared twice.** Leave `schema_tools` unset and
  every subclass under `schema_tools_path` (`app/agent_tools`) is offered.
  Adding a tool is adding a file. Anonymous classes are excluded from
  discovery: a runtime-built class cannot supersede itself, so it would
  accumulate one per reload. (#435, refs #440)

- **`scope_by_policy`** resolves a model's policy by name —
  `Reservation` → `ReservationPolicy::Scope` — instead of hand-writing the
  block. Opt-in, because silently scoping a class that declared none would
  change what an existing tool returns; a missing policy raises at declaration
  rather than quietly reading the whole table. (#435)

- **A model's agent starts with that model's tools.** `ReservationAgent` is
  seeded from `ReservationTools` on create. A default, never a restriction:
  any agent may enable any tool, and an explicit selection — including a
  deliberate empty one — is never overwritten. (#435)

### Fixed

- **MCP tool-discovery failures are reported instead of running tool-less and
  silent.** `MCPToolDispatcher#tool_definitions` rescued a failed `tools/list`
  to `[]`, so a server that 401s and one that legitimately serves no tools
  were indistinguishable: the agent ran without tools, the model fabricated,
  and the report offered prompt advice for what was a transport failure.
  `discovery_errors` now names the server, its URL and the underlying error,
  and `all_servers_failed?` lets a caller fail loudly rather than grade an
  invented answer. (#434, closes #425)

- **Nil VCR filters no longer flake replays**, and the MCP plural is spelled
  correctly. (#436)

## [1.5.1] - 2026-09-11 [UNRELEASED — superseded by 1.5.2]

Bumped `activeagent` to 1.5.1 and held `actionagent` at 1.5.0. Never tagged;
its contents ship in 1.5.2.

### Fixed

- **A spec hash names its model rather than reaching the provider as an
  inspected Hash.** `Evals::ModelSpec.parse_all` called `to_s` on each value,
  so a Hash travelled as the model ID and the provider answered
  `{"label" => "openrouter/openai/gpt-4o-mini", ...} is not a valid model ID`
  — every scenario of the run failing before it reached the model. A caller
  passing a plain string was unaffected, which is why a single run worked
  while a whole suite failed. The path is reachable by design rather than by
  misuse: a run persists its models as `specs.map(&:to_h)`, so re-running that
  selection hands the hashes back. `parse_all` now reads a hash's `label`,
  then its `model`, and leaves strings alone.

## [1.5.0] - 2026-09-10

Releases `activeagent` 1.5.0 and `actionagent` 1.5.0 from one tag.

`actionagent` goes from 1.3.0 to 1.5.0, skipping 1.4: the two gems are
released together from this repository and from one tag, and carrying one
version number across both is less confusing than explaining which
dashboard version pairs with which framework. `actionagent` 1.4 does not
exist and never will. The engine's floor on the framework
(`activeagent >= 1.4`) is unchanged and still correct.

### Added

- **`ActiveAgent::Evals::Publisher` delivers a finished report to a
  collector.** A run that already happened — in CI, in a host app's own
  runtime, anywhere the evaluation core runs — can be sent to an
  ActiveAgents-compatible collector without replaying the agent:
  `Publisher.new(api_key:, endpoint:).call(report:, run_id:, source:,
  agent_name:, suite:)` posts a version-1 envelope wrapping `Report#to_h`
  (or the saved JSON hash of an earlier run) and returns the collector's
  receipt. Delivery is synchronous, requires HTTPS outside loopback, does
  not follow a redirect carrying the bearer credential, caps a request at
  2 MiB, and raises `Publisher::Error` on anything but a receipt naming the
  same `run_id` — so a retry with that same `run_id` and the saved report
  re-delivers rather than re-runs. Publication is strictly opt-in and
  happens only where an application writes the call: no configuration flag,
  no callback, no default credential, and `api_key:` supplied explicitly at
  the call site. That is deliberate, because the payload is the report
  itself — every scenario's prompt, the agent's answers, and the tool calls
  and their results — and whether that may leave the application is the
  application's decision to make. Installing the gem sends nothing
  anywhere. `docs/evals/publication.md` documents the envelope, the receipt
  and the retry rules. (#414)

- **`Runner` takes `around_evaluation:` and `require_judge_scores:`.**
  `around_evaluation:` is called with `(scenario, spec)` and a block, and
  wraps the whole evaluation — the replay, the scoring, the judge calls
  behind a recommendation — so a host can establish one trace context
  across all of it and correlate a replay with the judging it triggered. It
  must return the block's result; `on_result` runs after it returns, an
  error it raises propagates to the caller, and `#evaluate` called directly
  bypasses it, for a host doing its own scheduling. `require_judge_scores:`
  (default `false`) settles what an unusable judge means. A judge that
  raises or answers unscorably is skipped, and the scenario is then decided
  on its rule scores alone — which reads as "the agent passed" when the
  truth is "nobody graded the answer". Set it, and an otherwise passing
  result whose `task_completion` or declared `llm_judge` criterion has no
  usable score fails instead, with the new `judge_unavailable` fault naming
  the unscored criteria and pointing at the judge's credentials, model and
  JSON reply. A run with no judged criteria is unaffected. (#414)

- **A grouped suite imports as YAML or JSON, whole.** `ScenarioParser` read
  a pasted list or a JSON array of scenarios; it now also reads the grouped
  document `Suite` loads — `groups:` with per-group keys and display names,
  scenarios carrying `key`, `prompt`, `notes`, `expect` and
  `production_only` — from YAML or JSON, keeping every part of it.
  `ScenarioParser.parse` and `.scenarios` gain `include_production_only:`,
  which defaults to `true` to match `Suite`. The dashboard defaults it the
  other way: post the document as `scenarios_text` and the production-only
  questions stay out unless `include_production_only` is sent alongside it,
  because those prompts run against a live agent. The choice is made at
  import — the engine stores the scenarios it selected, not the source
  document — so changing it means importing the document again. (#414)

- **`actionagent`: `ActionAgent.scenario_evaluation_adapter_resolver`.** A
  host application with its own agent runtime can now run an evaluation
  itself while keeping the dashboard's catalog, selection, jobs, result
  persistence and report pages. The resolver is called with the persisted
  evaluation and returns `nil` for the engine's normal `Agent#test_execute`
  path, or a callable — `evaluation:`, `owner:`, `scenarios:`, `models:`,
  `on_result:` — that runs the host's own agent and judge, yields every
  result as it lands, and returns an `ActiveAgent::Evals::Report`. The
  engine holds it to that contract: anything other than a `Report`, or a
  report that omits or duplicates one of the selected scenario × model
  pairs, fails the run rather than completing it with rows missing, and an
  exception leaves the results already written in place. Dashboard
  authentication, execution enablement and the host's execution quota still
  apply. (#414)

- **`actionagent`: the Run Agent page is a conversation workbench.** Testing
  an agent used to mean one prompt in, one output out, with no way to see —
  or shape — what the model was given. The page now works the way a user
  would work the agent: it pins a persisted conversation (a solid_agent
  context) and every run sends that conversation's user and assistant turns
  ahead of the new message, so follow-up questions actually follow up. The
  context is editable in place — edit or delete a turn, seed a user or
  assistant message without running, start a new conversation — and every
  run is a fresh `AgentRun` with its own trace, so Traces and Interactions
  see exactly what the model saw. Files attach to a message and ride along
  through Active Storage (`AgentRun has_many_attached :attachments`, guarded
  for hosts without it): images reach the model as vision input, PDFs as
  documents, and text-like files (CSV, Markdown, JSON, plain text) are
  inlined into the message; the persisted user message keeps an attachment
  manifest so the conversation shows thumbnails afterwards. Assistant replies
  can render **generative UI** — cards, stats, tables, charts, lists,
  progress, forms, choice buttons, images, callouts and code — from a fenced
  ```` ```ui ```` JSON block in prose, a JSON reply whose top level is
  `ui`/`blocks`, or the new `render_ui` tool (enable the **Generative UI**
  tool on the agent). Forms and choices post their answer back into the
  conversation as the next user message. New engine API: `GET/POST
  /api/agents/:id/conversations`, message create/update/delete under
  `/api/interactions/:id/messages`, multipart `POST /api/agents/:id/execute`
  with `attachments[]` and `params[context_id]`, and attachment metadata on
  run and message JSON. The reference host (`test/dummy`) gained the Active
  Storage tables so the attachment path is exercised by the engine's tests.
  Two notes for anyone driving that API directly: `execute`/`test` now answer
  422 unless the request carries a prompt or a file, and per-run overrides in
  `params` can no longer name `attachments` or `action` — those stay the
  controller's to set. Model-supplied images in generative UI load on sight
  only when they are inline data or this app's own URL; any other host is
  offered as a click-to-load, since fetching one tells that host whatever the
  model put in the URL.

### Fixed

- **A scenario passes only if it completed the task.** A scenario's verdict
  was the mean of everything scored for it, and the judge's
  `task_completion` grade was one number in that mean: an answer that
  called the expected tool and contained the expected string could carry a
  task grade of 0.2 to a mean of 0.73 and pass at the default threshold of
  0.7. `task_completion` is a gate now — it has to reach `threshold` on its
  own, and no number of passing tool and content checks can lift it — and
  the fault names the number that failed: "Task completion scored 0.2
  against a pass threshold of 0.7". An evaluation that configures its own
  `llm_judge` criteria rather than relying on the implicit grade — which is
  what the dashboard does — is gated the same way, on the mean of those
  grades, so one soft dimension among strong ones still passes while an
  answer the judge marked down cannot be carried by its mechanics. A
  scenario the judge could not grade at all is unchanged, still falling
  back to the rule scores. `score` and `avg_score` still mean the aggregate
  they always did, and each model's
  summary gains `avg_task_completion` so the judge's grade reads separately
  from it. **This can turn a suite that passed on 1.4.0 red; see the note
  on upgrading below.** (#414)

- **A judge's score is read as a JSON number.** The score was pulled out of
  the judge's reply by regular expression, matching the first run of digits
  after `"score":`. It read `{"score": 9e-2}` — 0.09 — as 9, clamped to a
  perfect 1.0; it read the string `{"score": "0.9"}` and the truncated
  `{"score": 0.9oops}` as a confident 0.9 rather than as unusable. The
  score now comes from the parsed JSON object and has to be a finite
  number, so exponent notation is read as written and a string, a boolean,
  `null`, `NaN` or `1e999` is unscorable — which the runner already knows
  how to handle. Fenced ```` ```json ```` replies still parse. The
  dashboard's generation-sampling evaluations score through the engine's own
  judge rather than the framework's, and read a score by the same rule now,
  so the two halves of the dashboard no longer disagree about the same
  reply. (#414)

- **A judge that answers with the wrong types cannot put junk in the fix
  list.** `suggested_tool` and `instruction_change` were coerced rather
  than checked, so a reply of `"suggested_tool": {"name": true}` added a
  tool literally named `true` to the report's suggested tools, and
  `"instruction_change": ["invalid"]` became a fix card asking someone to
  add `["invalid"]` to the agent's instructions. Both fields must now be
  nonempty strings and are dropped when they are not, so a malformed reply
  loses only the malformed part: the judge's recommendation still reaches
  the result, the report and every rendering of it. (#414)

- **A grouped suite pasted into the dashboard keeps its keys and
  expectations.** Only a pasted list or JSON was recognised, so a YAML suite
  went to the line parser and was read as prose: a document describing three
  scenarios became eighteen, with prompts like `tools: [lookup_order]` and
  `production_only: true`, groups named `expect`, generated keys in place of
  the document's own, and every expectation dropped — a suite that looked
  imported and scored nothing real. Such a document is now parsed as the
  suite it is, and one that is not valid, or a selection that matches no
  scenarios, returns an import error (`ScenarioParser::ParseError`, HTTP
  422) instead of a suite of nonsense or a sampling evaluation nobody asked
  for. (#414)

- **`actionagent`: run and result metadata survive persistence.** A run
  rebuilt from the database was rebuilt without it: `Report#metadata` came
  back holding only the four keys the engine writes itself, and each
  result's replay metadata was gone entirely, so a host's own run and result
  IDs, response trace IDs and judge trace IDs did not survive the round trip
  and its reports could not be joined to its telemetry. Run metadata is now
  kept in `scores["_metadata"]` and per-result metadata in
  `diagnosis["_replay_metadata"]`, restored by `EvaluationRun#to_report` and
  served as `metadata` on result JSON. Both are reserved storage keys that
  the public diagnosis excludes, so nothing migrates and `diagnosis` still
  means what it did. (#414)

- **`actionagent`: refreshing a catalog does not rewrite what an earlier run
  asked.** A saved run rendered its scenarios from the catalog rows as they
  are now, so rewording a question, retagging its group or changing its
  expectations silently rewrote history — last month's report showed this
  month's prompt above last month's answers, and judged them against
  expectations that were not in force when they were given. Each result now
  records the scenario it was actually evaluated against in
  `diagnosis["_scenario_snapshot"]`, and the report, the API and the
  scenario matrix read that snapshot, in the order the run itself used, with
  the dashboard noting on a scenario whose catalog entry has since changed
  that re-running uses the current one. A run records its judge the same
  way, in `scores["_judge_label"]`: `Report#to_h` and `#to_markdown` now
  name the judge a rebuilt run was given instead of reporting "No judge" for
  every run reconstructed from the database. Results saved before this
  release carry no snapshot and still render from the current catalog, and a
  link to a saved report (`?evaluation=:id&run=:run_id`) now opens its
  evaluation even when it is no longer on the first page of the index.
  (#414)

- **`actionagent`: an observed agent cannot be made executable.** An agent
  discovered from telemetry has no configuration to run, and `execute` and
  `test` refused one — but `update` and `restore` did not, so an observed
  record could be flipped to `active`, given instructions and then run; and
  a run queued against an agent that became observed afterwards still
  reached a provider when its job came up. The refusal now covers `update`
  and `restore` as well, and it is enforced under the API rather than only
  in front of it: `Agent#execute`, `#test_execute` and
  `AgentExecutionService#call` raise
  `ActionAgent::Agent::ObservedAgentError`, so that queued job fails its run
  without a provider call or a trace. Duplicating the agent still gives you
  an executable copy, and an evaluation whose host explicitly resolves an
  adapter for it remains the one path that replays an observed agent's
  scenarios. (#414)

- **The OpenAI Responses API keeps images and documents on a message with a
  role.** `{ role: "user", text: "…", image: "…" }` — the shorthand the Chat
  API and Anthropic transforms accept, and the only provider-neutral way to
  send history followed by a multimodal turn — lost its `image:` or
  `document:` on the provider the framework defaults to, because the
  Responses transform kept only `content` from a role-bearing hash. It now
  builds `input_text` / `input_image` / `input_file` parts for it, and a
  media-only `{ role: "user", image: "…" }` becomes a message with one part.
  The shorthand keys always come off the message, so a hash that carries
  `content` *and* `image:` no longer sends `image` as an unknown parameter,
  and a blank `image:`/`document:` contributes no part rather than an empty
  one. A nil `document:` alongside a role was the unknown-parameter case; the
  crash needed the role-less `{ document: nil }` inside a content array, which
  called `start_with?` on nil.

- **`actionagent`: a dashboard run's trace is attributed to the agent that
  ran it.** Every locally stored run used to register an "observed" twin of
  its own agent, because a run's class and action match no authored record.
  The service that ran the agent now names it when it records the trace.
  It is named by that caller and never read from the payload: resource
  attributes are whatever the reporter sent, and single-tenant ingest is
  unauthenticated unless `ActionAgent.ingest_api_key` is set, so an id taken
  from there would let any reporter bind its traces to any authored agent by
  guessing a primary key. A host that swaps in its own `trace_model` should
  add the `agent:` keyword to its `create_from_payload`; without it the
  dashboard logs the error and records no trace for its own runs. (#405)

- **`actionagent`: an observed agent's history cannot be authored.** The
  runner's conversation workbench writes an agent's history without running
  it, and those two endpoints — starting a conversation, and seeding, editing
  or deleting a turn — did not answer to the read-only rule execution does.
  A turn typed into a telemetry mirror would be a fabrication attributed to
  an agent whose whole point is that it only reports what really happened.
  Both refuse an observed agent now, with the same message and status
  `execute` gives. Reading that history is unchanged. (#405)

### Note on upgrading from 1.4.0

A scenario suite that passed on 1.4.0 can fail on this release with nothing
about your agent, your models or your suite having changed. Nothing has
regressed: the numbers those runs passed on were wrong, and this release
stops averaging them away.

A scenario's score was the mean of every criterion scored for it, and the
judge's `task_completion` grade — its answer to "did this actually do what
was asked" — was one term in that mean, alongside the rule checks. An answer
that called the expected tool, called it successfully, and contained the
expected string scored 1.0, 1.0 and 0.2 for a mean of 0.73, and passed at
the default threshold of 0.7: the mechanics carried the answer. That is the
wrong answer to the question an evaluation exists to ask. The agent called
`lookup_order`, said "ABC-123", and still never told the customer where the
order was — and the suite went green.

From this release `task_completion` has to clear `threshold` on its own.
Expect the first run after upgrading to show fewer passes than the run
before it, concentrated in the scenarios whose answers were thin, evasive or
wrong while their mechanics were right. Each of those now carries the
`low_quality` fault with a summary naming the grade that failed — "Task
completion scored 0.2 against a pass threshold of 0.7" — and the judge's
recommendation for it, and each model's summary reports
`avg_task_completion` beside `avg_score`, so a drop in pass rate can be read
against the grade that caused it. Nothing else about scoring moved: a
scenario the judge could not grade still falls back to its rule scores
unless you opt into `require_judge_scores: true`, and a suite meant to be
scored on mechanics alone can run without a judge or at a lower `threshold`.
Read that first run as a new baseline rather than a regression — it is
measuring something the runs before it were not.

## [1.4.0] - 2026-09-09

Releases `activeagent` 1.4.0 and `actionagent` 1.3.0 from one tag.

### Added

- **`ActiveAgent::Evals`, the evaluation core, in the framework.** Pasted-list
  and YAML suite parsing, model resolution, rule and expectation scoring, the
  fault taxonomy with its recommendations, the optional judge, and the
  per-model report live in `lib/active_agent/evals`, loadable on their own
  with `require "active_agent/evals"`. Any app can replay a list of tasks
  across models against its own agent through one `replay` callable and get
  the same faults, recommendations and verdict the dashboard shows;
  `actionagent` keeps only what the dashboard adds — persistence, the job,
  the API and the UI.
- **Scenario evaluations in the dashboard.** An evaluation can now carry a
  suite of scenarios — a pasted list of user messages, grouped with
  `# Heading` lines and annotated with the tool each should call — and a run
  replays every selected scenario through the agent once per candidate model
  (`compare_models`, or a per-run `models` selection) instead of sampling
  recorded generations. Each scenario × model result records the answer, the
  tools called, its score, and, when it falls short, one fault
  (`run_error`, `tool_error`, `missing_capability`,
  `expected_tool_not_called`, `forbidden_content`, `missing_content`,
  `low_quality`) with a recommendation; a configured judge model refines the
  recommendation with the tool to add or the instruction to change. Runs can
  be narrowed to a group or to single scenarios, and the run summary ranks
  the models by pass rate with a verdict. New tables
  `evaluation_scenarios` and `evaluation_scenario_results` ship in
  `create_active_agent_evaluation_scenarios`, which
  `rails generate action_agent:install` emits for new and existing installs.
- **`ActionAgent.mcp_catalog`.** A host app registers the MCP servers it
  serves or connects itself — `[{ key:, name:, tool_hints: [...] }, …]` —
  and they join the built-in catalog: listed in the MCP Services view, with
  telemetry traffic for their bare tool names attributed to them.
  `MCPCatalog.keys` lists built-ins and registrations together;
  `MCPCatalog::BY_KEY` still holds the built-ins alone.
- **Suite results rebuilt around what to do next.** An expanded scenario
  suite used to be a summary and a matrix; it now opens on the three
  questions a run is actually asked. **Runs** numbers every run of the suite
  from the oldest and scores it against the one before — `+3 passed vs #7`,
  or `partial run` when the two covered different scenarios or models and the
  numbers do not compare — so progress is legible without reading two runs
  side by side; selecting an older run re-derives the models, the fix list,
  the matrix and every drill-down, and the collapsed header keeps reporting
  the latest. **Models** marks the best candidate with an info-toned
  `judge's pick` badge and the verdict that justifies it, rather than a green
  *winner* — losing a comparison by one scenario is not a failing grade.
  **What to fix** turns each fault into a card with the tools involved
  (deduplicated to one chip each), the MCP server that serves them, whether
  this agent has it enabled, and a button that deep-links to MCP Services,
  Tools or the agent's instructions: the fix, not just the finding. The
  scenario × model matrix shows the tools each model actually called against
  the tools the scenario expected, coloured by whether they match, and a row
  opens onto every model's answer, timing, cost and diagnosis.
- **The evaluation report is a designed page.** `Report#to_html(theme:)`
  renders a run on the dashboard's design system — stat tiles, a panel per
  model with the judge's pick and verdict, the what-to-fix cards, the
  scenario × model matrix and a disclosure per scenario — still one
  self-contained file with inline styles and no external assets, so it
  archives next to a CI run. `theme:` pins `"light"` or `"dark"`; without it
  the page follows the viewer's `prefers-color-scheme`, and the dashboard
  passes its own theme through when it frames the report at
  `/api/evaluations/:id/runs/:run_id/report`. The new `Report#fix_items`
  builds the what-to-fix list — faults grouped with the tools each implicates
  and the action that addresses it — for the page, the engine's API and any
  app that wants the backlog as JSON; `tool_resolver:`, `agent_name:` and
  `links:` on `Report.new` let a host name the MCP server behind a tool, the
  agent, and the routes an action should point at, so a CI job gets the same
  cards the dashboard shows.
- **An APM-style service overview on the Metrics page.** The page answered
  "how much traffic in the last 24 hours"; it now answers "is this healthy
  right now, and since when". A `1h` / `24h` / `7d` range fixes the bucket
  size the whole page is drawn at (60 × 1 min, 96 × 15 min, 84 × 2 h); five
  golden signals — requests, latency, error rate, tokens, cost — carry a
  sparkline and a delta against the period just before the window; six panels
  plot requests stacked by agent, latency percentiles, errors by class,
  tokens, spend and tool calls, with markers for the agent versions deployed
  inside the window and for an error spike when one stands out; and a rail
  ranks the agents, models, slowest actions, tools and error classes behind
  them. Filtering to an agent — from the select, or by clicking its rail
  row — narrows every one of those together. `GET /api/metrics` gains
  `range` and `agent` params and the keys that feed it (`totals`, `deltas`,
  `series`, `agents`, `models`, `actions`, `tools`, `errors_by_type`,
  `markers`) from the new `ActionAgent::MetricsReport`: one pass over the
  window, with bucketing, nearest-rank percentiles and error classification
  done in Ruby so PostgreSQL and SQLite report the same numbers. Every
  earlier key and param still means what it did.
- **A design token layer under the dashboard.** Colors, fonts and the type
  scale live in `actionagent/frontend/tokens.css` as CSS variables scoped to
  the mounted dashboard (`.aa-dashboard`, with the dark palette under
  `.theme-dark`), and the views draw from a set of shared primitives —
  badges, chips, panels, cards, pass bars, stat tiles, segmented controls —
  instead of each restating the same hex codes and paddings. Dark mode is
  then one class rather than a conditional at every call site, and a host
  app's own stylesheet cannot bleed into the engine's. The framework carries
  the same values in `ActiveAgent::Evals::DesignTokens` so the standalone
  HTML report matches the dashboard it came from, with a test that fails when
  the two drift apart.

- **RubyLLM backend pinning via `platform:`.** RubyLLM resolves which of its
  providers serves a request from the model ID, and a model served by more
  than one — `gemini-2.5-flash` exists on both the Gemini API and Vertex
  AI — lands on whichever RubyLLM's registry prefers, with no way to say
  otherwise from ActiveAgent. The new `platform:` option
  (`generate_with :ruby_llm, model: "gemini-2.5-flash", platform: :vertexai`)
  forwards to RubyLLM's `provider:` and pins the backend, for embeddings as
  well as prompts. It is not named `provider:` because a provider reference
  is already the first argument to `generate_with`. Omitting it keeps
  model-based routing unchanged. (#373)

### Fixed

- **A run report is readable in the dashboard.** The report was framed at a
  fixed viewport height, so everything past the first screen — including
  every fix item — sat behind a nested scrollbar. The frame is sized to the
  report's own content, and a fix action targets the top window so it
  navigates the dashboard instead of loading it into the frame. (#410, #411)

- **Provider credentials store on a host that skipped `db:encryption:init`.**
  Encryption keys derived from `secret_key_base` were installed after Rails
  had already configured `ActiveRecord::Encryption`, so the config read back
  correct while every credential write raised `Errors::Configuration` — in
  the dashboard, the Settings API Keys tab failed to render and provider
  keys failed to save. (#412)

- **`service: "RubyLLM"` loads when the ruby_llm railtie has run.** The
  ruby_llm gem registers `RubyLLM` as an inflector acronym in Rails apps,
  which turns `"RubyLLM".underscore` into `rubyllm` — so provider loading
  required a nonexistent `rubyllm_provider.rb` and failed with
  `cannot load such file`. An alias file now covers that require path, the
  same fix `openai_provider.rb` applies for `OpenAI`. (#371, fixed in #372
  by @aoki-ryusei; regression tests in #374)

## [1.3.1] - 2026-08-19

### Fixed

- **Traces record the user turn an agent renders from its template.** An
  agent written the idiomatic way — `instructions:` plus `locals:`, with the
  user message in the action's ERB — passed no `messages:`, so the
  instrumentation had nothing to serialize and `prompt.input.messages` was
  absent from its traces. The system prompt and the completion were both
  captured, which made the gap easy to miss: a trace looked populated while
  the half an evaluation scores, what the model was actually asked, was
  missing. The instrumentation now falls back to the rendered parameters when
  no explicit messages exist.

### Note on the 1.3.0 gem

`activeagent 1.3.0` was published from a tree that already carried the fix
above, so the released gem did not match the `v1.3.0` tag — the tag's source
would not reproduce it. This release contains no change relative to that
published gem; it exists so that the tag, `main` and the published gem agree
again. Upgrading from 1.3.0 is optional and changes no behaviour.

## [1.3.0] - 2026-08-18

### Added

- **Agent-as-tool delegation.** A tool is a Ruby method the model can call; a
  delegation is another agent it can call. The callee keeps its own
  instructions, templates, model and budget, so a specialist agent stays
  specialist and the generalist orchestrating it never inherits its prompt.
  Declared with `delegation :action, description:` on the sub-agent, with a
  JSON Schema for the inputs and an optional `returns` schema that becomes the
  sub-agent's response format. See `docs/actions/delegation.md`.

### Fixed

- **Streamed generations report their token usage.** A request with
  `stream: true` recorded zero input and output tokens, and so zero cost and
  no context-pressure estimate downstream — dashboards showed `Tokens 0` and
  `$0.00` beside a run that had plainly called the API. Three things had to
  hold at once for the usage to survive, and none did: the streaming path
  returns `nil` rather than a response body to read usage from; Chat
  Completions only emits its usage chunk when the request sets
  `stream_options: {include_usage: true}`, which was never sent; and that
  chunk arrives *after* `content.done`, where the response was already being
  built. Completion now defers until the stream drains, and the usage chunk
  is recorded on the way past. A provider hook (`api_stream_usage_parameters`,
  empty by default) keeps providers that report unconditionally — or not at
  all — unaffected.

  Also fixed a silent conversion failure behind the same symptom:
  `Usage.from_provider_usage` early-returns on anything that is not a Hash,
  and the stainless gems hand back model objects, so usage was dropped even
  when it did arrive.

### Note on the 1.2.0 tag

The `v1.2.0` tag had been moved to a commit later than the one published as
`activeagent 1.2.0`, so the tag and the gem disagreed. It has been repointed
to the commit that actually produced the release. If you fetched the tag
between 2026-08-14 and 2026-08-18, re-fetch with `git fetch --tags --force`.

## [1.2.2] - 2026-08-14

### Fixed

- **`actionagent`: every engine constant resolves under a host's
  inflections.** 1.2.1 scoped its autoloader override to the basename `api`,
  which covered the controllers under `app/controllers/action_agent/api` and
  nothing else. Seven files camelize differently once a host registers an
  acronym — `mcp_catalog.rb`, `mcp_recording_middleware.rb`,
  `playwright_mcp_client.rb`, `api_key.rb`, and the `api_keys`, `mcp` and
  `mcp_servers` controllers — and each raised `Zeitwerk::NameError` on first
  reference. In a host declaring `inflect.acronym "MCP"` the **Tools view was
  unreachable** (`uninitialized constant
  ActionAgent::ToolDiscovery::McpCatalog`), as were the MCP endpoints and
  anything touching an API key.

  Every path under the engine now camelizes with Zeitwerk's default
  inflector, ignoring the host's acronyms, scoped by path so the host's own
  constants keep their spelling. The router half generalizes with it: an
  all-caps run in a missing constant is retried in the relaxed spelling
  (`API` → `Api`, `MCPServersController` → `McpServersController`) rather
  than aliasing each pair by hand.

## [1.2.1] - 2026-08-14

### Fixed

- **`actionagent`: the install migrations now run on MySQL.** Both templates
  already chose the JSON column type per adapter, but kept `default: []` /
  `default: {}` for every adapter, and MySQL rejects a default on a JSON
  column outright — so `rails g action_agent:install && rails db:migrate`
  aborted mid-`create_table` on any MySQL host. The default (and the paired
  `null: false`, which without it would reject the inserts the default
  existed to satisfy) is now PostgreSQL-only. Every JSON column is read
  through `Array(...)` / `|| {}`, so a NULL reads as the empty value.
- **`actionagent`: the mount works in a host that declares
  `inflect.acronym "API"`.** An engine's files are autoloaded under the
  host's inflections, so such a host made Zeitwerk expect
  `ActionAgent::API::TracesController` from a file defining
  `ActionAgent::Api::TracesController`, and every request to the mount
  raised `Zeitwerk::NameError`. Rails separately camelizes a route's stored
  controller path with the host's global inflections, which no engine-level
  setting scopes. The autoloader is now pinned to `Api` for this engine's
  own path, and the namespace answers to `API` as well.

## [1.2.0] - 2026-08-14

### ⚠️ The dashboard has moved to its own gem

The dashboard engine that shipped inside `activeagent` is now a separate
gem, **`actionagent`**. Nothing is gone — the dashboard is the same
dashboard, and it gained a great deal in this release — but it comes from a
different gem now. `activeagent` is the framework alone: it no longer
defines `ActiveAgent::Dashboard`, and no longer pulls Active Record into
apps that do not use it.

**If you mount the dashboard, add the new gem in the same change that
upgrades `activeagent`:**

```ruby
gem "activeagent", "~> 1.2"
gem "actionagent", "~> 1.2"   # required if you mount the dashboard
```

This is a minor version, so a `~> 1.0` or `~> 1.1` constraint **will** pick
it up on the next `bundle update`. If you mount the dashboard and do not add
`actionagent` at the same time, the app fails at boot with
`NameError: uninitialized constant ActiveAgent::Dashboard`, raised by your
own initializer or by the `mount ActiveAgent::Dashboard::Engine` line in
`config/routes.rb`. Adding the gem is the whole fix — your existing
configuration keeps working through the compatibility shims below.

If you do not mount the dashboard, there is nothing to do: the framework API
is unchanged, and the gem is 95% smaller.

With `actionagent` installed, the old constants keep resolving through
`ActionAgent::Compatibility` with a deprecation warning:

- `ActiveAgent::Dashboard` → `ActionAgent`
- `ActiveAgent::TelemetryTrace` → `ActionAgent::TelemetryTrace`
- `ActiveAgent::ProcessTelemetryTracesJob` → `ActionAgent::ProcessTelemetryTracesJob`

That last one matters beyond tidiness: Active Job serializes the class name
into the queue payload, so jobs enqueued before the upgrade still resolve
after it.

Other changes for mounted installs:

- **The server-rendered traces console moves from `/traces` to
  `/console/traces`.** `/traces` is now the React traces view — the same
  data, with more of it.
- **The mount is authenticated everywhere but development and test.** The
  sandbox API, the session-recording capture endpoints and the template
  endpoints previously allowed anonymous access; they no longer do. The
  `GET /api/session_recordings/demo` endpoint is removed.
- **`current_user_method` / `current_account_method` are superseded by
  `current_user_resolver` / `current_account_resolver`.** The engine's
  controllers are their own base class, so a host app's `current_user`
  helper is not available to them.
- **An unresolved owner now scopes to nothing rather than to everything.**
  If you configure `user_class` or `account_class`, make sure the matching
  resolver actually returns a record, or the dashboard will show no data.
- Existing installs upgrading from the in-gem dashboard: re-run
  `rails generate action_agent:install`. It detects the migrations you
  already have and emits only what is missing.

## [1.1.0] - 2026-08-12

### Dashboard — self-hosted (enterprise) mount readiness

The engine can now be mounted in any Rails app as the self-hosted
observability surface (see `docs/framework/self-hosted-observability.md`):

- **One install generator**: the duplicate `active_agent:dashboard:install`
  variant that copied eight migrations (agents, sandboxes, recordings —
  tables for models with no shipped controllers or routes) is removed.
  The surviving generator installs the telemetry traces table only and
  gains `--skip_migrations` / `--skip_routes`; its initializer template now
  covers authentication, `ingest_api_key`, and multi-tenant options.
- **Canonical mount path is `/activeagents`** (generator, dummy app and
  docs updated). `Telemetry::Configuration#resolved_endpoint` now reports
  the ingest path for wherever the engine is actually mounted — any mount
  path, including `/` on a dedicated subdomain — instead of a hardcoded
  constant, falling back to `LOCAL_ENDPOINT_PATH` when it isn't mounted.
  Note this is informational: `local_storage` capture writes through the
  trace model without HTTP, and remote apps set `endpoint:` explicitly.
- **`TracesController` honors configuration**: index/metrics/time-series
  queries now go through `ActiveAgent::Dashboard.trace_model` (previously
  only `show` did) and are scoped with `for_account(current_owner)`, so a
  `trace_model_class` override and multi-tenant scoping apply everywhere.
- **Single-tenant ingest auth**: new `config.ingest_api_key` requires a
  matching Bearer token on `POST <mount>/api/traces` when set. The
  telemetry reporter and ruby_llm_telemetry already send their `api_key`
  as a Bearer header, so remote apps need no changes.
- **Metrics page no longer 500s with data**: the per-agent stats table
  read a grouped SQL alias through a model method that expected per-trace
  token columns.
- **Mount detection is route-set based**: the ingest path is resolved by
  locating the mounted engine in the host's routes rather than assuming
  the default `active_agent_path` helper, so `mount ... => "/", as:
  :something_else` and constraint-wrapped (subdomain) mounts resolve
  correctly instead of silently falling back.
- Deprecated the never-consumed `base_controller_class` config attribute:
  it remains a no-op accessor with its historical default so existing
  initializers keep booting, and will be removed in the next major.

### Agent-as-tool delegation

Sub-agents are now a first-class primitive. A tool is a Ruby method your
model can call; a delegation is another agent your model can call — with
its own instructions, templates, model and budget.

- **`delegation :action, description:`** declares what a sub-agent exposes:
  a description for the calling model, a JSON Schema for its inputs (block
  DSL, a plain hash, or any class responding to `to_json_schema`), and
  optionally a `returns` schema. A declared `returns` becomes the
  sub-agent's `response_format`, and its answer is parsed and checked
  before the caller sees it.
- **`delegate_to AgentClass`** exposes those contracts to the calling model
  as tools, with `only:`/`except:`/`as:` for scoping and renaming,
  `params:` for forwarding, and `action:` for declaring a contract at the
  call site when you don't own the sub-agent. Per-action scoping via the
  `delegations:` prompt option.
- **Cost and latency budgets**: `max_calls`, `max_tokens`, `max_cost`,
  `max_duration` and a per-call `timeout`, set per delegation and/or
  agent-wide with `delegation_budget`. Exhausting one returns a structured
  result the model can act on (`on_exceeded: :stop`, the default) instead
  of raising mid-conversation; `:raise` is available. Budgets are scoped
  to a single generation, and spend is readable afterwards via
  `delegation_ledger`.
- **Swappable backends**: `backend: :ollama` or
  `backend: { provider: :anthropic, model: "claude-haiku-4-5" }` moves a
  delegation to different silicon without touching the sub-agent. Provider
  swaps rebuild provider configuration rather than merging over it, and
  template lookup still resolves to the original agent's views.
- **Cost registry**: `ActiveAgent::Delegation::Pricing.register` records
  token rates in USD per 1M tokens (no built-in price list, so `max_cost`
  never fires on stale numbers); rates can also be stated inline on a budget.
- **Instrumentation**: `delegate.active_agent` (agent, sub-agent, action,
  model, duration, usage, cost, ledger) and
  `delegation_refused.active_agent` (violated limit).
- **New docs** (`docs/actions/delegation.md`) with a worked support-triage
  example, plus test coverage in `test/features/delegation_test.rb` and
  `test/docs/actions/delegation_examples_test.rb`.

### Dashboard & Telemetry — dev console readiness

The dashboard engine — Active Agent's local dev console — now works out of
the box (production observability is the hosted platform product):

- **Engine load paths fixed**: `Engine.find_root` now points at the
  dashboard directory, so `ActiveAgent::TelemetryTrace`,
  `ProcessTelemetryTracesJob`, the API controller, views and engine routes
  are auto-discovered in host apps (previously they required manual
  `require`s). The engine is also required eagerly with Rails, since
  engines defined lazily miss initializer collection.
- **Routes now match shipped controllers**: the engine exposes traces,
  metrics and the ingest API (`<mount>/api/traces`); routes to
  never-shipped controllers (agents, sandboxes, templates, recordings,
  api/v1) were removed. Engine root renders the traces index.
- **`local_storage` telemetry mode fixed**: tracer payloads are
  symbol-keyed and were silently dropped by the string-keyed ingestion
  normalizer; the reporter now stringifies and honors
  `ActiveAgent::Dashboard.trace_model` overrides.
- **Token totals no longer double-count**: instrumentation mirrors LLM
  token usage onto the root span; `TelemetryTrace.create_from_payload`
  now counts child spans as the source of truth.
- **Span waterfall renders real offsets** (was pinned to 0ms), turbo-rails
  is now optional (previously 500s without it), layout route helpers fixed,
  `Agent.for_owner` scope added, synchronous ingest capped at 100
  traces/request.
- **New docs** (`docs/framework/dashboard.md`, README section) covering
  install, authentication (none by default — see docs), remote ingestion
  and multi-tenant mode; dashboard engine test suite added
  (`test/dashboard/`).

## [1.0.0] - 2025-11-21

Major refactor with breaking changes. Complete provider rewrite. New modular architecture.

**Requirements:** Ruby 3.1+, Rails 7.0+/8.0+/8.1+
## What's Changed
* Major Framework Refactor: ActiveAgent v1.0.0 by @sirwolfgang in https://github.com/activeagents/activeagent/pull/259
* Add API gem version testing and fix Anthropic 1.14.0 compatibility by @sirwolfgang in https://github.com/activeagents/activeagent/pull/265
* Fix version compatiblity issue for vitepress by @sirwolfgang in https://github.com/activeagents/activeagent/pull/266
* Add missing API Keys by @sirwolfgang in https://github.com/activeagents/activeagent/pull/267
* Fix website links by @sirwolfgang in https://github.com/activeagents/activeagent/pull/268
* chore: remove `standard` from dev dependencies by @okuramasafumi in https://github.com/activeagents/activeagent/pull/272
* Add thread safety tests by @sirwolfgang in https://github.com/activeagents/activeagent/pull/275
* Refactor: Leverage Native Gem Types Across All Providers by @sirwolfgang in https://github.com/activeagents/activeagent/pull/271
* Improved Usage Tracking by @sirwolfgang in https://github.com/activeagents/activeagent/pull/274

## New Contributors
* @okuramasafumi made their first contribution in https://github.com/activeagents/activeagent/pull/272

**Full Changelog**: https://github.com/activeagents/activeagent/compare/v0.6.3...v1.0.0

### Added

**Universal Tools Format**
```ruby
# Single format works across all providers (Anthropic, OpenAI, OpenRouter, Ollama, Mock)
tools: [{
  name: "get_weather",
  description: "Get current weather",
  parameters: {
    type: "object",
    properties: {
      location: { type: "string", description: "City and state" }
    },
    required: ["location"]
  }
}]

# Tool choice normalization
tool_choice: "auto"                   # Let model decide
tool_choice: "required"               # Force tool use
tool_choice: { name: "get_weather" }  # Force specific tool
```

Automatic conversion to provider-specific formats. Old formats still work (backward compatible).

**Model Context Protocol (MCP) Support**
```ruby
# Universal MCP format works across providers (Anthropic, OpenAI)
class MyAgent < ActiveAgent::Base
  generate_with :anthropic, model: "claude-haiku-4-5"

  def research
    prompt(
      message: "Research AI developments",
      mcps: [{
        name: "github",
        url: "https://api.githubcopilot.com/mcp/",
        authorization: ENV["GITHUB_MCP_TOKEN"]
      }]
    )
  end
end
```

- Common format: `{name: "server", url: "https://...", authorization: "token"}`
- Auto-converts to provider native formats
- Anthropic: Beta API support, up to 20 servers per request
- OpenAI: Responses API with pre-built connectors (Dropbox, Google Drive, etc.)
- Backwards compatible: accepts both `mcps` and `mcp_servers` parameters
- Comprehensive documentation with tested examples
- Full VCR test coverage with real MCP endpoints

### Changed

- Shared `ToolChoiceClearing` concern eliminates duplication across providers

### Breaking Changes

#### 1. Update Provider Gems

```ruby
# Gemfile - Remove unofficial gems
gem "ruby-openai"
gem "ruby-anthropic"

# Add official provider SDKs
gem "openai"      # Official OpenAI SDK
gem "anthropic"   # Official Anthropic SDK
```

Run `bundle install` after updating.

#### 2. Update Base Class

```ruby
# Before
class MyAgent < ActiveAgent::ActionPrompt::Base
end

# After
class MyAgent < ActiveAgent::Base
end
```

#### 3. Configure Providers

```ruby
# Before - options wrapped in options key
class MyAgent < ActiveAgent::Base
  def chat
    prompt(message: "Hello", options: { temperature: 0.7 })
  end
end

# After - options passed directly (at class or call level)
class MyAgent < ActiveAgent::Base
  generate_with :openai, model: "gpt-4o-mini", temperature: 0.7

  def chat
    prompt("Hello")  # Uses class-level config
  end

  def chat_creative
    prompt("Hello", temperature: 1.0)  # Override per-call
  end
end
```

#### 4. Update Custom Providers (if any)

```ruby
# Before
module ActiveAgent::GenerationProvider
  class CustomProvider < Base
  end
end

# After
module ActiveAgent::Providers
  class CustomProvider < BaseProvider
  end
end
```

#### 5. Update Generator Commands

```bash
# Before
rails g active_agent MyAgent action

# After
rails g active_agent:agent MyAgent action
```

#### 6. Remove Framework Retry Config

```ruby
# Remove from config/initializers/activeagent.rb
ActiveAgent.configure do |config|
  config.retries = true
  config.retries_count = 5
end

# Use provider-specific settings in config/active_agent.yml
openai:
  service: "OpenAI"
  max_retries: 5
  timeout: 600.0
```

Template paths:
- `app/views/agents/{agent}/instructions.md` (no `.erb` extension by default for instructions)
- `app/views/agents/{agent}/{action}.md.erb`

### Added

**Mock Provider for Testing**
```ruby
class MyAgent < ActiveAgent::Base
  generate_with :mock
end

response = MyAgent.prompt("Test").generate_now
# Returns predictable responses without API calls
```

**Mixed Provider Support**
```ruby
class MyAgent < ActiveAgent::Base
  generate_with :openai, model: "gpt-4o-mini"
  embed_with :anthropic, model: "claude-3-5-sonnet-20241022"
end
```

**Prompt Previews**
```ruby
preview = MyAgent.prompt("Hello").prompt_preview
# Shows instructions, messages, tools before execution
```

**Callback Lifecycle**
- `before_generation`, `after_generation`, `around_generation`
- `before_prompt`, `after_prompt`, `around_prompt`
- `before_embed`, `after_embed`, `around_embed`
- `on_stream_open`, `on_stream`, `on_stream_close`
- Rails-style callback control: `prepend_*`, `skip_*`, `append_*`

**Multi-Input Embeddings**
```ruby
response = MyAgent.embed(inputs: ["Text 1", "Text 2"]).embed_now
vectors = response.data.map { |d| d[:embedding] }
```

**Normalized Usage Statistics**
```ruby
response = MyAgent.prompt("Hello").generate_now

# Works across all providers
response.usage.input_tokens
response.usage.output_tokens
response.usage.total_tokens

# Provider-specific fields when available
response.usage.cached_tokens      # OpenAI, Anthropic
response.usage.reasoning_tokens   # OpenAI o1 models
response.usage.service_tier       # Anthropic
```

**Enhanced Instrumentation for APM Integration**
- Unified event structure: `prompt.active_agent` and `embed.active_agent` (top-level) plus `prompt.provider.active_agent` and `embed.provider.active_agent` (per-API-call)
- Event payloads include comprehensive data for monitoring tools (New Relic, DataDog, etc.):
  - Request parameters: `model`, `temperature`, `max_tokens`, `top_p`, `stream`, `message_count`, `has_tools`
  - Usage data: `input_tokens`, `output_tokens`, `total_tokens`, `cached_tokens`, `reasoning_tokens`, `audio_tokens`, `cache_creation_tokens` (critical for cost tracking)
  - Response metadata: `finish_reason`, `response_model`, `response_id`, `embedding_count`
- Top-level events report cumulative usage across all API calls in multi-turn conversations
- Provider-level events report per-call usage for granular tracking

**Multi-Turn Usage Tracking**
- `response.usage` now returns cumulative token counts across all API calls during tool calling
- New `response.usages` array contains individual usage objects from each API call
- `Usage` objects support addition: `usage1 + usage2` for combining statistics

**Provider Enhancements**
- OpenAI Responses API: `api: :responses` or `api: :chat`
- Anthropic JSON object mode with automatic extraction
- OpenRouter: quantization, provider preferences, web search
- Flexible naming: `:openai` or `:open_ai`, `:openrouter` or `:open_router`

**Rails 8.1 Support**

**Comprehensive Documentation**
- VitePress site at docs.activeagents.ai
- All examples tested and validated

### Changed

**Provider Architecture**
- Unified `BaseProvider` interface across all providers
- Retry logic moved to provider SDKs (automatic exponential backoff)
- Migrated to official SDKs: `openai` gem and `anthropic` gem
- Type-safe options with per-provider definitions

**Configuration**
- Options configurable at class level, instance level, or per-call
- Simplified parameter handling pattern

**Requirements**
- Ruby 3.1+ (previously 3.0+)

**Testing**
- Reorganized by feature and provider integration
- All documentation examples validated

### Fixed

**Providers**
- OpenAI streaming with functions/tools
- Ollama streaming support
- Anthropic tool choice modes (`any` and `tool`)
- OpenRouter model fallback and parameter naming
- Provider gem loading errors

**Framework**
- Streaming lifecycle with function/tool calls
- Multi-tool and multi-turn conversation handling
- Options mutation during generation
- Template rendering without blocks
- Schema generator key symbolization
- Rails 8.0 and 8.1 compatibility
- Usage extraction across OpenAI/Anthropic response formats

### Removed

**Namespaces**
- `ActiveAgent::ActionPrompt` → use `ActiveAgent::Base`
- `ActiveAgent::GenerationProvider` → use `ActiveAgent::Providers`

**Configuration**
- `ActiveAgent.configuration.retries` → use provider `max_retries`
- `ActiveAgent.configuration.retries_count` → use provider `max_retries`
- `ActiveAgent.configuration.retries_on` → handled by provider SDKs

**Modules**
- `ActiveAgent::QueuedGeneration` → `Queueing` concern
- `ActiveAgent::Rescuable` → `Rescue` concern
- `ActiveAgent::Sanitizers` → moved to concerns
- `ActiveAgent::PromptHelper` → moved to concerns

## [0.3.2] - 2025-04-15

### Added
- CI configuration for stable GitHub releases moving forward.
- Test coverage for core features: ActionPrompt rendering, tool calls, and embeddings.
- Enhance streaming to support tool calls during stream. Previously, streaming mode blocked tool call execution.
- Fix layout rendering bug when no block is passed and views now render correctly without requiring a block.

### Removed
- Generation Provider module and Action Prompt READMEs have been removed, but will be updated along with the main README in the next release.
