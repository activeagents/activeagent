# Trace evaluation branch

- Branch: `feat/trace-evaluation`
- Base: main commit `2798a674`
- Scope: grading a saved telemetry trace with a dashboard evaluation without
  running the agent again, by hand and automatically under a per-evaluation
  policy; a report of the grades by source; the `tool_called` criterion; the
  MCP tools and CLI commands for both
- Public fixtures: a synthetic `SupportAgent` with a `reply` action that
  calls a `lookup_order` tool, and a `title` action

## Commits

| Commit | Subject |
| --- | --- |
| `8b7c46d8` | Add tables, models and a tool-call criterion for grading saved traces |
| `6ad45c5f` | Read what a saved trace captured and which evaluations fit it |
| `f743dc63` | Grade a saved trace with an evaluation without running the agent |
| `d08c6c0a` | Let an operator grade a saved trace over the API |
| `0e36c34f` | Add a per-evaluation policy for grading incoming traces |
| `fc3e4bf7` | Grade incoming traces in the background under an active policy |
| `e3131c9c` | Report trace grades by source, outcome, criterion, cost and coverage |
| `8ba523c8` | Grade traces and read the report over MCP |
| `ee0f03e8` | Add traces evaluate and traces evaluations to the CLI |
| `3473a607` | Show a trace's evaluations and grade it from the trace panel |
| `16ccaa9c` | Manage trace grading policies and read the report in the dashboard |
| `8dea331e` | Match the trace grading panels to the API's responses |
| `142c8f5d` | Match the trace grading report to the API's responses |
| `5f140f13` | Document trace evaluation |
| `6c44c49d` | Record a judge call's cost when its period has rolled over |
| `424c0900` | Keep late responses from overwriting newer grades in the trace panel |
| `72ae1443` | Cover policy permissions, tenant scope and the automatic job's error paths |
| `a34deaaa` | Re-check a policy's judge guards each time it grades |
| `20eace05` | Read the last generation's answer and treat unreported tokens as missing |
| `b9458bb4` | Keep a deferred or failed enqueue from reaching trace ingest |
| `6568dc57` | Make repeat grade requests idempotent and name evaluations in the report |
| `13af3c56` | Offer a trace to every tenant that holds it and read the last nested model request |
| `c1333a09` | Name the new pause and criterion reasons in the dashboard |
| `dfe07459` | Bring the trace evaluation docs up to date |
| `a91fbeca` | Pause a zero-cap policy at once and read nested model calls in linear time |
| `611ed345` | Keep pause sentences true after a fix and order Evaluate answers as sent |
| (last) | Bring the docs in line with the zero-cap pause and refused enqueues |

The two "Match ..." commits followed a comparison of the dashboard panels
with real API responses, and corrected what the panels showed. The
commits after the documentation add tests and change behaviour it
describes; the documentation, changelog, initializer comments and these
notes follow them.

## Commands and results

Run at the checkout's root at the end of the build, on Ruby through `mise`.
The API-key values are placeholder strings that let provider clients
initialise; no provider is called.

Engine suite (on `main` at the base: 2,150 runs, no failures or errors,
7 skips):

```sh
ANTHROPIC_API_KEY=ANTHROPIC_API_KEY OPEN_AI_API_KEY=OPEN_AI_API_KEY OPEN_ROUTER_API_KEY=OPEN_ROUTER_API_KEY mise exec -- bin/test actionagent/test/*_test.rb
```

Result: 2,416 runs, 18,867 assertions, no failures or errors, 7 skips.

Whole suite, framework and engine (what CI runs):

```sh
ANTHROPIC_API_KEY=ANTHROPIC_API_KEY OPEN_AI_API_KEY=OPEN_AI_API_KEY OPEN_ROUTER_API_KEY=OPEN_ROUTER_API_KEY mise exec -- bin/test
```

Result: 5,107 runs, 28,237 assertions, no failures or errors, 31 skips.

One sandbox test that this branch does not touch
(`LocalSandboxBackendTest`, "an exception raised into a boot stops the
setup step it interrupted") reads a boot step before it is recorded and
fails now and then under load. It failed in one earlier run of each
suite at this tip, and passes when its file is run alone.

RuboCop (1,001 files and no offenses at the base):

```sh
mise exec -- rubocop --config .rubocop.yml --cache false
```

Result: 1,033 files inspected, no offenses.

Frontend (817 tests at the base):

```sh
(cd actionagent/frontend && mise exec -- npm ci && mise exec -- npm test && mise exec -- npm run build)
git status --porcelain -- actionagent/app/assets/builds
```

Result: 912 tests pass; the build reproduces the committed bundle, so the
second command prints nothing.

The documentation examples and the install generator, which renders the
initializer template and the new migration:

```sh
ANTHROPIC_API_KEY=ANTHROPIC_API_KEY OPEN_AI_API_KEY=OPEN_AI_API_KEY OPEN_ROUTER_API_KEY=OPEN_ROUTER_API_KEY mise exec -- bin/test test/docs/framework_examples_test.rb test/docs/framework/providers_examples_test.rb actionagent/test/install_generator_test.rb
```

Result: 48 runs, 487 assertions, no failures or errors.

## Running the suite locally

- The engine suite prints `MCP server returned HTTP 503` thread traces while
  passing; they come from existing tests.
- `LocalSandboxBackendTest#test_an_exception_raised_into_a_boot_stops_the_setup_step_it_interrupted`
  can fail on a loaded machine with "the running step is recorded" on a
  timing race in that existing test; it is not related to this branch.
- Empty `test/dummy/log/test.log` before a full run. Left to grow, it
  rotates into `test/dummy/log/test.log.0`, which git does not ignore.
- Logs and screenshots of local runs go under the ignored `tmp/`.
