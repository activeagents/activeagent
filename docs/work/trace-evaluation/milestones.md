# Trace evaluation milestones

One commit per milestone, in order. The suites were run at the end of the
build; their results are in `branch.md`. Test files are under
`actionagent/test/` unless they end in `.mjs` (then
`actionagent/frontend/test/`) or are under `test/cli/`.

| Commit | What it made true | How it was verified |
| --- | --- | --- |
| `8b7c46d8` Add tables, models and a tool-call criterion | Migration 040 creates the policy, result and criterion result tables; the three models; the `tool_called` criterion type; the permissions `:evaluate_trace` and `:manage_evaluation_policies` | `trace_evaluation_models_test.rb`, `evaluation_trace_criteria_test.rb`, the trace evaluations migration test in `install_generator_test.rb`, the pinned list in `permission_checker_test.rb` |
| `6ad45c5f` Read what a saved trace captured | `TraceGrading::Inputs` reads the answer, prompt, instructions, tool calls and metrics with their states; eligibility, manual refusals and compatibility | `trace_grading_inputs_test.rb`, `trace_grading_compatibility_test.rb` |
| `f743dc63` Grade a saved trace without running the agent | `TraceGrader` decides every criterion from the stored trace with the sampling runner's formulas and judge prompt; leases, attempts, the per-result judge limit and the policy budget | `trace_grader_test.rb`, `trace_grading_budget_test.rb` |
| `d08c6c0a` Let an operator grade a saved trace over the API | The index, grade, result and retry endpoints, scoped through both the trace and the evaluation; the 402, 422 and 503 answers | `trace_evaluations_api_test.rb` |
| `0e36c34f` Add a per-evaluation policy | The policy endpoints, its states and moves, the nine activation refusals, the cap period guard, `ActionAgent.trace_grading_on_host_credentials` | `trace_evaluation_policies_api_test.rb` |
| `fc3e4bf7` Grade incoming traces in the background | The trigger on trace ingest and `AutoTraceEvaluationJob`; ingest never fails and pays one lookup without a policy | `trace_grading_trigger_test.rb` |
| `e3131c9c` Report trace grades | `TraceEvaluationReport`: sources, outcomes, criteria, judge cost, coverage, versions and rows; the end-to-end acceptance tests | `trace_evaluation_report_test.rb`, `trace_evaluation_acceptance_test.rb` |
| `8ba523c8` Grade traces and read the report over MCP | The `traces_evaluate` and `trace_evaluations_report` tools | `mcp_trace_evaluation_tools_test.rb`, the pinned list in `mcp_dashboard_tools_test.rb` |
| `ee0f03e8` Add traces evaluate and traces evaluations to the CLI | The two commands, their exit codes and their tables | `test/cli/cli_test.rb`, `cli_contract_test.rb` |
| `3473a607` Show a trace's evaluations | The trace's Evaluations panel on both screens; the deep link to a trace outside the window; the wrong-trace guard | `traceEvaluationViews.test.mjs`, `traceDeepLinkViews.test.mjs`, `traceEvaluations.test.mjs`; bundle rebuilt |
| `16ccaa9c` Manage policies and read the report in the dashboard | The policy panel, the report panel, the Must call tool field | `tracePolicyViews.test.mjs`, `traceResultsReportViews.test.mjs`, two assertions in `evaluationRuns.test.mjs`; bundle rebuilt |
| `8dea331e` Match the trace grading panels to the API's responses | Scores read to three places; Retry and Grade again offered only where the API takes them; the policy panel's refusals and warnings follow the API | the same view tests, extended; bundle rebuilt |
| `142c8f5d` Match the trace grading report to the API's responses | UTC times, precise fractions and ratios, the API's sentences for skipped and never-enabled policies and for a bad range | the same view tests, extended; bundle rebuilt |
| `5f140f13` Document trace evaluation | This folder, the evaluations, dashboard and CLI pages, the changelog and the initializer comments | the documentation example tests and the install generator test; the whole suite |
| `6c44c49d` Record a judge call's cost when its period has rolled over | A judge call's cost, or its unpriced mark, is recorded on the period the policy row holds when it settles, even after the counters rolled on, and the summed cost is kept at six decimal places so the cost cap closes exactly when it is reached | `trace_grading_budget_test.rb`: "a call reserved by a clock still in yesterday is settled on the day it was counted in"; "costs that add up to the cost cap close it" |
| `424c0900` Keep late responses from overwriting newer grades in the trace panel | An answer older than the one a result card shows is dropped, a late list keeps newer rows, a grade that arrives by polling is announced; the cost cap reads to four places; the report reads a name sent with an entry first, and a page past the last one says so and leads back | `traceEvaluationViews.test.mjs`: "a read sent before a Retry was answered does not put the old result back"; `tracePolicyViews.test.mjs`: "the cost cap reads to the four places it is stored, like the spend beside it"; `traceResultsReportViews.test.mjs`: "a page past the last row says so rather than that nothing was graded, and leads back"; bundle rebuilt |
| `72ae1443` Cover policy permissions, tenant scope and the automatic job's error paths | Tests only: a denied policy change answers 403 and changes nothing, only the owner's evaluations and suites are offered, a result whose grading raised is handed to a grading job, and ineligible traces are skipped without pausing the policy | `trace_grading_trigger_test.rb`: "a result whose grading raised is handed to a grading job" and assertions added to "the job checks again"; `trace_evaluation_policies_api_test.rb`: assertions added to "an authorised operator enables, configures, pauses and disables"; `trace_evaluations_api_test.rb`: assertions added to "results are scoped through both the trace and the evaluation" |
| `a34deaaa` Re-check a policy's judge guards each time it grades | The judge terms enabling requires are checked again by the automatic job, which pauses a policy that no longer meets them with the reason; before each automatic judge call, a judge that could be asked but not on those terms pauses the policy before a call is counted or the host's quota is asked, and its result is given back pending (a judge that cannot be asked at all leaves the judge criteria `unscorable`, `judge_unavailable`, for the next automatic job to pause the policy) | `trace_grader_test.rb`: "a policy whose judge may no longer be asked is paused, and its result given back"; `trace_grading_trigger_test.rb`: "a judge criterion added after enabling pauses the policy until the judge's terms are met"; `trace_evaluations_api_test.rb`: "retry of an automatic result does not ask the judge on the host's credentials once the host withdraws them" |
| `20eace05` Read the last generation's answer and treat unreported tokens as missing | The last model call decides the answer, nested `llm` spans read as one call; token counts that are all zero read as missing; `tool_called` call bounds are whole numbers with `max_calls` not below `min_calls`, refused on save when new or changed and graded `invalid_config` otherwise | `trace_grading_inputs_test.rb`: "a later generation that failed or said nothing leaves no answer, whatever an earlier one said"; `trace_grader_test.rb`: "token_budget is not scored on the zero counts of spans whose usage was never reported"; `evaluation_trace_criteria_test.rb`: "a tool_called criterion's call bounds are whole numbers that leave room for a call count" |
| `b9458bb4` Keep a deferred or failed enqueue from reaching trace ingest | The trigger enqueues after the caller's outermost commit under its own rescue and stands down after a failed enqueue; a multi-tenant trace costs one lookup per tenant; a policy's judge caps follow its evaluation's criteria when they change | `trace_grading_trigger_test.rb`: "an enqueue the queue defers to the caller's commit cannot fail the caller"; "other tenants' policies cost a trace one lookup per tenant"; "a policy whose evaluation stops asking the judge stops counting the judge caps" |
| `6568dc57` Make repeat grade requests idempotent and name evaluations in the report | A repeat request enqueues a result again only when it is stalled, once however many callers ask, and not under a denied quota over MCP; listing and reporting read no statement per result and no scan of every trace; report entries carry `evaluation_name`; result and policy times are UTC | `trace_evaluations_api_test.rb`: "asking again while a grade waits for its job, or for its next try, enqueues nothing more"; `mcp_trace_evaluation_tools_test.rb`: "calling again enqueues a lost grade once it has stood idle a lease's length, but not while the quota is used up"; `trace_evaluation_report_test.rb`: "coverage, criteria and versions name their evaluation" |
| `13af3c56` Offer a trace to every tenant that holds it and read the last nested model request | On a multi-tenant install the policies of every tenant whose traces hold a stored trace are offered it, at one lookup per tenant; within one model call the request that started last decides the answer, and an earlier request that failed does not make the call failed; the sweep and a repeat request share one rule for a stalled result; a result's judge cost is stored at six decimal places | `trace_grading_trigger_test.rb`: "a trace that several tenants' traces hold is offered to each of their policies", "the sweep picks up the results a repeat request would enqueue again"; `trace_grading_inputs_test.rb`: "within one model call the request that started last decides"; `trace_grader_test.rb`: "a result's judge cost is stored at the column's six decimal places" |
| `c1333a09` Name the new pause and criterion reasons in the dashboard | The policy panel says what to fix before resuming for each reason a policy can be paused with, and reads "Resuming now would be refused" on a paused policy; `invalid_config` has its sentence in the trace panel and the report; criteria shown before the panel was reopened are kept while the grade is unchanged | `tracePolicyViews.test.mjs`: "a policy paused because its judge may no longer be asked says what to fix, and can be resumed once it is"; `traceEvaluationViews.test.mjs`: "a tool_called criterion whose call bounds cannot hold says why, before grading and in its result", "criteria asked for before the panel was reopened are shown, but never over a later grade" |
| `dfe07459` Bring the trace evaluation docs up to date | The evaluations, dashboard and CLI pages, the changelog, the initializer comments and these notes say what the commits after the first documentation changed | the documentation examples and install generator tests |
| `a91fbeca` Pause a zero-cap policy at once and read nested model calls in linear time | A judge call cap of 0 on a policy whose evaluation asks the judge is not treated as a cap reached, so the next trace the policy would grade pauses it (`judge_call_cap_zero`, or `judge_unavailable` when the judge cannot be asked at all), and a Retry of its results is refused (409) with `judge_call_cap_zero`; an enqueue the queue refuses without raising stands the trigger down like one that raises, and one a callback aborts skips only its job; a stalled result the queue refuses is not reported as enqueued; input tokens alone are no output token count; the model call of a trace is found with each span's parent looked up a bounded number of times | `trace_grading_budget_test.rb`: "a judge call cap of 0 on a policy that asks the judge is no cap reached"; `trace_grading_trigger_test.rb`: "a policy whose judge call cap is 0 is paused on the next trace once its evaluation asks the judge", "an enqueue the queue refuses without raising stands the trigger down too", "an enqueue a callback aborts is skipped without standing the trigger down", "a stalled result the queue refuses to take is not reported as enqueued"; `trace_evaluations_api_test.rb`: "retry of an automatic result whose policy's judge call cap is 0 says so"; `trace_grading_inputs_test.rb`: "input tokens counted beside a model call that reported no usage are no output token count", "reading the model call looks each span's parent up a bounded number of times, however deep the nesting" |
| `611ed345` Keep pause sentences true after a fix and order Evaluate answers as sent | Each pause sentence in the policy panel states the cause as it was when the policy paused and makes what to do conditional on it still holding; in the trace panel an Evaluate answered 200 (a result the trace already had) is stamped when sent, like a read, so it cannot put back a grade older than one a poll showed, while one answered 202 keeps the stamp of its answer | `tracePolicyViews.test.mjs`: "a pause sentence stays true once its cause is fixed without resuming"; `traceEvaluationViews.test.mjs`: "an Evaluate answered after a newer grade was read does not put the older grade back", "a result Evaluate creates stays when a list read before it existed answers later"; bundle rebuilt |
| (last) Bring the docs in line with the zero-cap pause and refused enqueues | The evaluations page, the changelog and these notes say what `a91fbeca` and `611ed345` changed | the documentation examples and install generator tests |

The dashboard panels were also checked by hand in a browser against the
dummy app in development mode, with synthetic `SupportAgent` traces:
grading a trace by hand with a rules evaluation, and with a judged
evaluation that has no provider key (the result is unscorable with the
judge's reason, and offers Retry); enabling a policy, refused without the
open-ingest acknowledgement and accepted with it; four traces posted to the
ingest endpoint, of which the three with status OK were graded
automatically and the errored one was left out of coverage; and the
report's sources, criteria, coverage, rows, drill-down and trace link.

## What each behaviour rests on

The commit is the one that added the test.

### Grading one trace by hand

| Behaviour | Commit | File | Test |
| --- | --- | --- | --- |
| A completed interaction can be opened for evaluation, on the Traces page and on the Interactions screen | `d08c6c0a` | `trace_evaluations_api_test.rb` | "a completed interaction can be opened for evaluation" |
| | `3473a607` | `traceEvaluationViews.test.mjs` | "the Evaluations control is on both screens and fetches nothing until opened"; "a generation row shows only its own trace" |
| Only compatible evaluations are offered; the others are listed with the reason | `6ad45c5f` | `trace_grading_compatibility_test.rb` | "a trace is offered its agent's evaluations, and told why the others cannot grade it" |
| | `d08c6c0a` | `trace_evaluations_api_test.rb` | "the compatible evaluations are offered and the others explained" |
| The captured inputs are listed with their states | `6ad45c5f` | `trace_grading_inputs_test.rb` | "what a capture-off trace still shows" |
| | `d08c6c0a` | `trace_evaluations_api_test.rb` | "the captured inputs are listed" |
| Exactly the selected evaluation grades exactly the selected trace, found by record id | `d08c6c0a` | `trace_evaluations_api_test.rb` | "exactly the selected evaluation grades exactly the selected trace"; "the trace is found by record id, never by prefix" |
| Grading runs neither the agent nor its tools | `f743dc63` | `trace_grader_test.rb` | "grading runs neither the agent nor its tools" |

### Results

| Behaviour | Commit | File | Test |
| --- | --- | --- | --- |
| A result links to its trace and names the evaluation version; results go with their trace and their evaluation | `8b7c46d8` | `trace_evaluation_models_test.rb` | "a result links to its trace and names the evaluation version"; "results go with their trace and their evaluation" |
| The version is a stable digest of the rubric, and a changed evaluation is not graded under the old one | `8b7c46d8` | `trace_evaluation_models_test.rb` | "the version is a stable digest of the rubric" |
| | `f743dc63` | `trace_grader_test.rb` | "a changed evaluation is not graded under the old version" |
| Each criterion type is decided from the stored trace, with the sampling runner's scores and tolerance | `f743dc63` | `trace_grader_test.rb` | "response_present is decided from the stored answer" and the tests after it for each type; "slope criteria pass inside the stated tolerance and say so"; "rule scores are the sampling runner's" |
| A trace points to all its results | `d08c6c0a` | `trace_evaluations_api_test.rb` | "a trace lists all its results and where else it was judged" |
| | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "a trace points to all its results" |
| Missing content is unscorable, not a fail | `f743dc63` | `trace_grader_test.rb` | "missing content is unscorable, not a fail" |
| Redacted values are not content, and redacted content is unscorable | `6ad45c5f` | `trace_grading_inputs_test.rb` | "redacted values are not content" |
| | `f743dc63` | `trace_grader_test.rb` | "redacted content is unscorable" |

### Policies

| Behaviour | Commit | File | Test |
| --- | --- | --- | --- |
| An authorised operator enables, configures, pauses and disables a policy, and enabling is refused for each stated reason | `0e36c34f` | `trace_evaluation_policies_api_test.rb` | "an authorised operator enables, configures, pauses and disables" and the thirteen tests after it, from "an archived evaluation cannot be enabled" to "a rules-only evaluation is enabled with no judge and only the open-ingest acknowledgement" |
| A policy belongs to one agent and project, and grades its own agent's traces only | `0e36c34f` | `trace_evaluation_policies_api_test.rb` | "a policy belongs to one agent and project" |
| | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "a policy grades its own agent's traces only" |
| A policy names its rubric, and so does each automatic result | `0e36c34f` | `trace_evaluation_policies_api_test.rb` | "a policy names its rubric, and an evaluation has one" |
| | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "the automatic result names its policy and rubric" |
| The sample is a stable fraction, applied when the trace is stored | `8b7c46d8` | `trace_evaluation_models_test.rb` | "the sample is a stable fraction" |
| | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "the sample is applied at the trigger" |
| The caps hold, an unpriced call closes a cost cap, a judge call is counted before it is made, and the period cannot be switched to dodge a cap | `f743dc63` | `trace_grading_budget_test.rb` | "the cap holds"; "an unpriced call closes a cost cap" |
| | `f743dc63` | `trace_grader_test.rb` | "the judge call is counted before it is made" |
| | `0e36c34f` | `trace_evaluation_policies_api_test.rb` | "the cap period cannot be changed to dodge the cap" |
| The budget holds inside a grading; pausing keeps the activation, disabling ends it, and resuming finishes what a pause gave back | `f743dc63` | `trace_grader_test.rb` | "the budget holds inside a grading" |
| | `0e36c34f` | `trace_evaluation_policies_api_test.rb` | "pausing keeps the activation, disabling ends it"; "resuming finishes the results a pause gave back, without asking the judge again" |
| Disabling and pausing stop new grading jobs | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "disabling and pausing stop new grading jobs" |

### Automatic grading

| Behaviour | Commit | File | Test |
| --- | --- | --- | --- |
| An eligible trace is graded in the background, an ineligible one is not enqueued, no policy costs one lookup, and ingest never fails | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "an eligible trace is graded in the background"; "ineligible traces are not enqueued"; "no policy costs one lookup"; "ingest never fails" |
| Duplicate deliveries give one result | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "duplicate deliveries give one result" |
| Leases, attempts and retries: a claim is waited for or reclaimed, the fourth claim closes the result, a job that raises gives it back, a retry asks again only where that can change the answer, and a result stops at twelve judge calls | `f743dc63` | `trace_grader_test.rb` | "a live lease is waited for, and an expired one reclaimed"; "the fourth claim closes the result"; "a job that raises gives the result back" |
| | `d08c6c0a` | `trace_evaluations_api_test.rb` | "retry asks the judge again only about the criterion it failed on"; "retry is refused where asking again cannot change the answer"; "a result stops at twelve judge calls however often it is retried" |
| The judge is not traced and is not asked without the opt-out; an incoming judge trace is not graded | `f743dc63` | `trace_grader_test.rb` | "the real judge class is not traced"; "no judge without the opt-out" |
| | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "an incoming judge trace is not graded"; "the job checks again" |
| A failed judge call is its own state | `f743dc63` | `trace_grader_test.rb` | "a failed judge call is its own state" |

### The report

| Behaviour | Commit | File | Test |
| --- | --- | --- | --- |
| Three sources, counted apart, each by outcome | `e3131c9c` | `trace_evaluation_report_test.rb` | "three sources, counted apart"; "pass, fail and unscorable are counted per source" |
| Coverage has a stated denominator | `e3131c9c` | `trace_evaluation_report_test.rb` | "coverage has a stated denominator" |
| The range is on the trace's arrival, and a bad range is refused | `e3131c9c` | `trace_evaluation_report_test.rb` | "the range is on the trace's arrival"; "a range that is missing, not two dates, reversed or too long is refused" |
| | `e3131c9c` | `trace_evaluations_api_test.rb` | "the report refuses a range it cannot read" |
| Criteria are broken down | `e3131c9c` | `trace_evaluation_report_test.rb` | "criteria are broken down" |
| Judge cost is recorded per call and summed, with unpriced calls counted | `f743dc63` | `trace_grader_test.rb` | "a judge call's cost is recorded, and an unpriced call is counted instead" |
| | `e3131c9c` | `trace_evaluation_report_test.rb` | "judge cost is summed" |
| Each row leads to its result and its trace, also a trace older than the Traces window | `e3131c9c` | `trace_evaluation_report_test.rb` | "each row leads to its result and trace" |
| | `3473a607` | `traceDeepLinkViews.test.mjs` | "a link to a trace outside the window opens it" (both themes) |
| | `16ccaa9c` | `traceResultsReportViews.test.mjs` | "a row opens its result and its trace" |
| A caller sees only its own rows | `d08c6c0a` | `trace_evaluations_api_test.rb` | "results are scoped through both the trace and the evaluation" |
| | `fc3e4bf7` | `trace_grading_trigger_test.rb` | "another tenant's trace is not graded" |
| | `e3131c9c` | `trace_evaluation_report_test.rb` | "the report shows only the caller's rows" |

### End to end

All in `trace_evaluation_acceptance_test.rb`, added in `e3131c9c`, with
traces posted to the ingest endpoints and the grades asked for over the API:

| Behaviour | Test |
| --- | --- |
| One trace graded with one evaluation, exactly | "one trace, one evaluation, exactly" |
| A trace posted twice, or its grading job delivered twice, gives one result and one judge call; an OpenTelemetry batch posted twice is not graded automatically and can be graded by hand once it settles | "duplicate delivery" |
| A trace recorded without its content is unscorable, not failed | "missing content" |
| Traces that arrive while a policy is paused are never graded; once resumed, new traces are | "paused policy" |
| A judge budget spent part-way through a period | "budget exhausted mid-run" |
| A judge's own trace is not graded | "incoming judge trace" |
| The reproduction in `issues.md`, for an observed agent and for an agent defined in the dashboard | "the reproduction, observed agent"; "the reproduction, class-level agent" |

Also pinned: the criterion type, the schema and the permission list
(`8b7c46d8`); an install that has not migrated keeps working
(`d08c6c0a`, `0e36c34f`, `fc3e4bf7`); the API-key surface (`8ba523c8`,
`ee0f03e8`); the policy and report screens (`16ccaa9c`).
