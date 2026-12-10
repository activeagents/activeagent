# Trace evaluation issues

## The feature this answers

The dashboard's evaluations score an agent in two ways: a scenario suite
replays prompts against the agent, and a generation-sampling evaluation
scores a sample of recorded generations as a run. Neither can answer a
narrower question an operator often has: did this one interaction, which an
application already reported as a trace, meet the evaluation's criteria?
Answering it today means running the agent again, which costs a generation,
may call tools with side effects, and can answer differently.

Three things were asked for:

- **Grade a saved trace by hand.** Pick a trace, pick an evaluation, and get
  a grade read from what the trace stored, without running the agent or its
  tools. Where the trace does not hold what a criterion needs (message
  capture was off, the value was redacted or cut short), say so instead of
  scoring it as a fail.
- **Grade incoming traces under a policy.** Per evaluation, grade a fraction
  of the agent's incoming traces in the background, bounded by caps on judge
  calls, results and cost for each day or month, so a busy agent cannot run
  up an unbounded judge bill.
- **Report by source.** Show the grades by where they came from (by hand,
  by a policy, by a scenario suite's replays), by outcome and by criterion,
  with the judge's cost and how much of the agent's traffic a policy
  actually graded.

## Reproduction

A synthetic `SupportAgent` has a `reply` action that calls a `lookup_order`
tool, and a `title` action that names the conversation. Its application
reports traces to the dashboard, some with message capture on and some with
it off.

1. An evaluation of `SupportAgent` has a `tool_called` criterion for
   `lookup_order` and an `llm_judge` criterion on the answer.
2. A `reply` trace recorded with capture off still has its `lookup_order`
   tool span. Grading it calls the tool criterion passed and the judge
   criterion unscorable (`content_not_captured`), so the outcome is
   `unscorable`, not `failed`, and the judge is not asked.
3. The same trace recorded with capture on is graded on both criteria.
4. A `title` trace is not graded under that evaluation's policy. For an
   agent observed from telemetry, the `title` action is another agent
   record; for an agent defined in the dashboard, a policy limited to
   `reply` skips it, and one that grades every action takes it.
5. With two judge criteria and a judge-call cap of 3 per day, the first
   trace uses two calls and the second one. The second trace's other judge
   criterion is `unscorable` (`budget_exhausted`) while its tool criterion
   is still scored, and traces stored after that are not graded until the
   next UTC day.

The acceptance tests run this reproduction for an agent observed from
telemetry and for an agent defined in the dashboard, with traces posted to
the ingest endpoints and a fake judge that counts its calls; no provider is
called over the network.

## Open risks

These are carried as limits, stated in the documentation, rather than
closed by this change.

- **Open ingest.** On a single-tenant install with no ingest key, anyone who
  can reach the mount can post traces shaped to pass or fail, spend each
  period's budget, and choose the text sent to the judge. Enabling a policy
  there needs an explicit acknowledgement and the caps bound each period,
  but a forged trace cannot be told from a real one without an
  authenticated ingest endpoint.
- **Sender-controlled exclusions.** A reporter decides its traces' status,
  service name, timestamp, `eval.` attributes and class name. Status and the
  dashboard's service name show in the report's excluded counts; the others
  show only as lower coverage, or move the trace to another agent.
- **Thin judge evidence.** The judge sees the answer only and returns a
  number, as in sampling runs. Showing it the question and the tool calls,
  or asking for a reason, needs a prompt change for sampling runs, judge
  checks and trace grading together.
- **Slope criteria pass inside a tolerance.** `min_length`,
  `max_latency_ms` and `token_budget` pass at a score of 0.7, as in sampling
  runs, so a reply at 812 ms against a 600 ms budget passes. The evidence
  says whether the bar itself was met.
- **Content cut without a marker.** The adapter attribute family cuts at
  4,000 characters and leaves no marker. A value of exactly that length is
  read as truncated, which is wrong for an answer exactly that long or an
  adapter with another limit.
- **Judge timeouts on other providers.** The 60-second timeout and the
  no-retry setting apply on OpenAI, Anthropic, OpenRouter and Ollama. A
  judge pinned to another provider can outlive its claim and be asked once
  more; the grade stays correct and both calls are counted.
- **No period cap on manual grading.** It is bounded by permission, the
  host's quota checker, one result per trace and evaluation version, and 12
  judge calls per result.
- **A lost grading job waits five minutes.** A repeat request enqueues a
  result again only once it has stood unchanged for the lease's length, so
  `activeagent traces evaluate --wait`, which asks for about two minutes,
  does not revive a grade whose job was lost; asking again after five
  minutes does. Over MCP, under a denied quota, the result is returned but
  not enqueued again until the quota frees.
- **A policy pauses when its judge's terms change.** The judge's terms for
  enabling (a judge that can be asked, a judge call cap above 0, no host
  key on a multi-tenant install unless the host allows it, a priced model
  under a cost cap, the provider acknowledgement) are checked by every
  automatic job, so a judge criterion added later, a judge call cap set
  to 0, a provider key removed so that the judge has no credentials left
  (or only the host's) or a withdrawn host setting pauses an active policy
  with the reason. The other terms of enabling, such as the open-ingest
  acknowledgement, are not checked again. Before every
  automatic judge call, a judge that could be asked but not on those terms
  pauses the policy and gives the result back pending; a judge that cannot
  be asked at all (`judge_unavailable`) leaves that result's judge
  criteria `unscorable`, and the policy pauses at its next automatic job.
  Traces that arrive until it is resumed are not graded.
- **A queue outage leaves traces ungraded.** After a queue raises or
  refuses a grading job, no trace is offered for grading for 30 seconds;
  the trace whose enqueue failed and those stored meanwhile, like those
  stored after a cap was reached, are not graded later.
- **Permissions are open by default.** With no permission checker every
  authenticated user may grade traces and manage policies, as with the
  dashboard's other actions.
- **Report queries at volume.** Coverage counts an agent's traces over up to
  92 days with the traces table's existing indexes, for at most 20 policies
  a request. No index is added to the traces table; which one is right
  should be measured on a large table first.
- **The trace endpoint reads a prefix.** `GET /api/traces/:id` can still
  answer `12ab…` with record 12. The two screens that open the trace panel
  now check the answer; the endpoint itself is unchanged.
- **Budget starvation.** A burst of traffic can spend a period's calls and
  leave later traces ungraded; coverage and `budget_exhausted` counts show
  it.
- **Deleting is forgetting.** Results go with their trace and with their
  evaluation. The report says where trace history starts, and the policy's
  counters, not the results, hold the period's spend.
- **Traces change after grading.** A resumed run or a late OpenTelemetry
  batch can change a graded trace. The result keeps the fingerprint of what
  it graded and says when the trace changed; report rows do not check it.
- **`tool_called` on an evaluation that gains scenarios later.** Nothing
  refuses scenarios being added to an evaluation that already holds a
  `tool_called` criterion; it then reads as a scenario suite and is not
  offered for trace grading.
- **`max_calls` on a resumed run.** A tool call that paused for input counts
  as a call; if the resumed segment records it again, `max_calls`
  over-counts.
- **Call bounds stored past validation.** Saving refuses a new or changed
  `tool_called` criterion whose bounds are not whole numbers or leave no
  call count that could pass, but a criterion already stored as it stands
  is not checked again; grading leaves it `unscorable` (`invalid_config`).
- **Tool spans on older cores.** Whether activeagent 1.4 to 1.9 write a
  native tool call's span twice was not checked; if one does, `tool_called`
  counts the call twice.
- **Host trace models.** Automatic grading starts from
  `TelemetryTrace.create_from_payload`. A model that does not inherit it is
  shown in the policy's readiness; one that overrides it without `super` is
  not detected.
- **Stale match.** After an agent's class name changes, a policy matches the
  old class until it is saved or one of its jobs runs; readiness shows it.
- **Clock.** Period boundaries follow the application server's UTC clock.
  A judge call still out when its period ends is recorded on the period
  the policy's counters hold when it settles. Once they have rolled over
  (a call or result was reserved in the new period, perhaps by a server
  whose clock is ahead) that is the new period, and an unpriced call
  closes its cost cap (`cost_unknown`); otherwise it is the period the
  call was reserved in. Spend may be counted late, never lost.
- **Inline jobs.** Automatic grading does not run when the host's jobs run
  inline, since it would run inside trace ingest; a policy cannot be
  enabled then.
- **Multi-tenant host keys.** A multi-tenant host must opt in
  (`ActionAgent.trace_grading_on_host_credentials`) before a tenant's
  automatic grading may run its judge on the host's own provider key. The
  setting does not cover manual grading: a manual grade whose tenant has no
  key for the judge's provider runs on the host's key, as evaluation runs
  do, bounded by the host's quota checker and reported through its usage
  recorder.
- **An unscorable result still carries a score**: the mean of the criteria
  that were scored.
- **Database coverage.** The suite runs on SQLite. The migration, the
  savepoints used inside a caller's transaction and the rounded cost update
  were written for PostgreSQL and MySQL from their documented behaviour,
  not run against them.
