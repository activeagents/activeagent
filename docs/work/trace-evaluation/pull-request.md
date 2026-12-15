# Draft pull request: grade saved traces with an evaluation

Opened as a draft: https://github.com/activeagents/activeagent/pull/787. This is its description.

## What it adds

A dashboard evaluation can now grade a trace an application already
reported, without running the agent again.

- **By hand.** A trace's **Evaluations** panel, on the Traces page and under
  a generation on the Interactions screen, shows what the trace captured,
  the evaluations that can grade it with what each criterion will do, and
  the trace's results. **Evaluate** grades it in the background. Every
  criterion ends `passed`, `failed`, `unscorable`, `judge_error` or
  `not_applicable`, with a reason and a sentence: an answer that was never
  captured, was redacted or was cut short is `unscorable`, never a fail.
  The answer graded is the last model call's, and output tokens a provider
  never reported read as missing, not as zero.
  Results name the evaluation version that graded them and the spans they
  read, and offer Retry (or Grade again, after the trace changed) where that
  can change the answer.
- **Automatically.** One policy per generation-sampling evaluation grades a
  deterministic fraction of its agent's eligible incoming traces, optionally
  of one action, bounded per UTC day or month by a judge-call cap, a result
  cap and an optional cost cap. A policy can be paused (its queued backlog is
  dropped) or disabled. Enabling asks for an acknowledgement that sampled
  answers go to the judge's provider, and another while the ingest endpoint
  takes traces without a key. The judge's terms for enabling (a judge that
  can be asked, a judge call cap above 0, no host key unless the host
  allows it, a priced model under a cost cap, the provider
  acknowledgement) are checked again by every automatic job, and a policy
  that no longer meets them pauses itself with the reason (a judge call cap
  of 0 is not treated as a cap reached: the next trace the policy would
  grade pauses it, and a Retry of its results is refused with
  `judge_call_cap_zero`); before every automatic judge call, a judge that
  could be asked but not on those terms pauses the policy and gives the
  result back pending. Grading jobs are enqueued after the caller's
  transaction commits, so a failing queue cannot fail trace ingest; after
  a queue raises or refuses a job, no trace is offered for grading for 30
  seconds.
- **A report.** Grades by source (by hand, by a policy, by scenario suite
  replays), outcome and criterion, the judge's calls and cost, each policy's
  coverage with its stated denominator and excluded counts, the versions
  graded, and the results, each opening its criteria and its trace.
- **A `tool_called` criterion**, scored from tool spans, which are recorded
  whether or not message content is captured. Its `min_calls` and
  `max_calls` are whole numbers, with `max_calls` not below `min_calls`.
  The new evaluation form offers it as **Must call tool**.
- **The same over the API key surface**: MCP tools `traces_evaluate` and
  `trace_evaluations_report`, and CLI commands `activeagent traces evaluate`
  (exit 4 when a completed grade is failed, unscorable or error) and
  `activeagent traces evaluations`.
- Permissions `:evaluate_trace` and `:manage_evaluation_policies`; the usage
  and quota kind `:trace_evaluation`; and
  `ActionAgent.trace_grading_on_host_credentials` for multi-tenant hosts.

The grader is a subclass of the sampling runner, so a trace and a sampled
generation are scored by the same formulas and asked about with the same
judge prompt. Its judge runs untraced, without retries and with a timeout.
The sampling runner, the judge calibration, the scenario runner, the trace
reports controller, the core judge and the telemetry modules are not
changed.

## How to try it

1. `bin/rails generate action_agent:install --skip`, `bin/rails db:migrate`,
   then restart the web and job processes (migration 040 adds three tables).
2. Report a few traces of an agent, for example a `SupportAgent` whose
   `reply` action calls `lookup_order`.
3. Create an evaluation of that agent with **Must call tool** set to
   `lookup_order`, open one of its traces and choose **Evaluations**, then
   **Evaluate**.
4. Open the evaluation, expand **Grade incoming traces**, enable it, and
   report more traces. With a background queue adapter they are graded as
   they arrive.
5. Read **Saved traces graded** above the evaluation list, or run
   `activeagent traces evaluations --from <day> --to <day>`.

## What does not change for installs that do not use it

Nothing in the dashboard refers to the new tables until they exist, and an
install that has not migrated answers the new reads with
`{ "available": false }` and the new writes with 503. Storing a trace with
no active policy costs one indexed lookup more (none for a trace without an
agent class), never raises into ingest, writes nothing and calls no
provider. Run headlines, scorecards, archive state and the existing trace
and evaluation endpoints answer as before. An evaluation made only of
`tool_called` criteria records a failed sampling run that says where it is
scored, instead of an empty one.

## Two fixes every install gets

- A dashboard link to a trace older than the Traces page's window (such as
  the report's trace links) now opens that trace instead of an empty page.
- `GET /api/traces/:id` can answer an id such as `12ab…` with record 12. The
  Interactions screen and a trace link now check that the trace they got is
  the one they asked for, so they no longer show a different trace when the
  one asked for is gone. The endpoint itself is unchanged.

## Limits

- The report is only as trustworthy as the ingest endpoint: with no ingest
  key, anyone who can reach the mount can post traces shaped to pass or
  fail and spend each period's budget. Enabling a policy there needs an
  acknowledgement, and the caps bound each period.
- OpenTelemetry-protocol traces, runs resumed after a pause for input,
  dashboard runs and backdated traces are not graded automatically; they
  can be graded by hand. Nothing is graded later for traces that arrived
  while a policy was paused, after a cap was reached, or in the 30 seconds
  after the queue raised or refused a job.
- Automatic grading does not run when the host's jobs run inline.
- A multi-tenant host must opt in before automatic grading runs judges on
  its own provider key. A manual grade, like an evaluation run, uses the
  host's key when the tenant has none, bounded by the host's quota checker.
- A repeat grade request enqueues a result again only once it has stood
  unchanged for five minutes, so `traces evaluate --wait` (about two
  minutes) does not revive a grade whose job was lost; asking again later
  does.
- A judge call still out when its period ends is recorded on the period
  the policy's counters hold when it settles: the new period once they
  have rolled over (an unpriced one then closes that period's cost cap),
  otherwise the period it was reserved in.
- Deleting a trace or an evaluation deletes its results.
- An unscorable result still carries a score: the mean of the criteria that
  were scored.
- Nothing refuses scenarios being added later to an evaluation that already
  holds a `tool_called` criterion; it then reads as a scenario suite and is
  not offered for trace grading.
- The judge sees the answer only and returns a number, as in sampling runs.
  `min_length`, `max_latency_ms` and `token_budget` pass inside the same
  tolerance sampling runs use; the evidence says whether the bar itself was
  met.
- Manual grading has no period cap; it is bounded by permission, the host's
  quota checker, one result per trace and version, and 12 judge calls per
  result.

The limits an operator meets are in `docs/framework/evaluations.md` under
"Limits and risks"; the full list, with the risks still open on this
branch, is in `docs/work/trace-evaluation/issues.md`.

## Test evidence

- Whole suite (framework and engine): 5,107 runs, 28,237 assertions, no
  failures or errors, 31 skips. One sandbox test that this change does
  not touch (`LocalSandboxBackendTest`, a boot step read before it is
  recorded) fails now and then under load; it failed in one earlier run
  of each suite here and passes alone.
- Engine suite: 2,416 runs, 18,867 assertions, no failures or errors, 7 skips.
- Frontend: 912 tests pass, and a fresh build reproduces the committed
  bundle.
- RuboCop: 1,033 files, no offenses.
- No test calls a provider over the network and no cassette was added. The
  judge in the tests is a fake that counts its calls, except one test that
  runs the real judge class on the framework's mock provider to show it is
  not traced.
- The acceptance tests post traces to the ingest endpoints and drive the
  grades over the API, for an agent observed from telemetry and for one
  defined in the dashboard.
- The panels were also checked by hand in a browser against the dummy app
  with synthetic `SupportAgent` traces: grading by hand with a rules
  evaluation and with a judged evaluation that has no provider key (an
  unscorable result with the judge's reason, offering Retry); a policy
  refused without the open-ingest acknowledgement and enabled with it; four
  traces posted to the ingest endpoint, of which the three with status OK
  were graded automatically and the errored one was left out of coverage;
  and the report's sources, criteria, coverage, rows, drill-down and trace
  link.
