# User feedback

The Action Agent dashboard can collect thumbs up/down feedback about a recorded
agent interaction, with an optional comment. Open an agent and choose **Feedback**
to review ratings, comments, submission times, end-user references and trace links.
An optional span ID identifies the particular response within the trace.

This feature is available in `actionagent` **1.9.1 and later**.
When upgrading an existing installation, run:

```sh
bin/rails generate action_agent:install
bin/rails db:migrate
```

The generator adds the interaction feedback migration and skips migrations that
are already present. Deploy the migration before the updated dashboard.

## Submit feedback from your application

Handle the thumbs buttons in your application, authenticate the end user there,
and submit feedback **from your server**. Keep the telemetry key in a server-side
secret; never embed it in browser JavaScript. Verify that the signed-in user can
access the interaction before forwarding the request.

POST to `<mount>/api/feedback`, where `<mount>` is `/activeagents` by default or
`/dashboard` on the hosted platform. Use the same Bearer key as trace ingestion:

```sh
curl "$DASHBOARD_URL/api/feedback" \
  -H "Authorization: Bearer $TELEMETRY_API_KEY" \
  -H 'Content-Type: application/json' \
  --data '{"feedback":{"trace_id":"trace-example","feedback_id":"vote-example","rating":"positive","comment":"Clear and useful.","span_id":"response-example","user_reference":"user-example"}}'
```

`DASHBOARD_URL` includes the engine mount. Values in this example are synthetic;
use the trace ID and span ID recorded by your application's telemetry.

| Field | Meaning |
| --- | --- |
| `trace_id` | Required external telemetry trace ID, already ingested. |
| `feedback_id` | Required stable ID for this vote, at most 128 characters. |
| `rating` | Required `positive` (thumbs up) or `negative` (thumbs down). |
| `comment` | Optional text, at most 5,000 characters. |
| `span_id` | Optional recorded span ID within this trace, at most 128 characters. |
| `user_reference` | Optional opaque end-user identifier, at most 255 characters. Avoid email addresses and unnecessary personal data. |
| `source` | Optional `end_user` (the default) or `implicit`. `reviewer` is reserved for marks made in the dashboard. |
| `signal` | Optional name for an implicit signal, such as `regenerated` or `abandoned`: lowercase letters, digits, `_`, `.` and `-`, at most 64 characters. Only with `source: "implicit"`. |

Use one stable `feedback_id` per end user and target response/interaction. Retries
with the same trace and feedback ID update that vote rather than adding another.
Reusing it lets a user change their rating or comment. Send `comment: null` to
clear a comment and `span_id: null` to change a response vote into a trace vote.
A new ID records a separate vote. The application owns this identity policy;
the dashboard's ingest key authenticates the workspace, not the end user.

Successful submissions return HTTP 200 with a `feedback` object. Missing or
incorrect credentials return 401 when authentication is configured. Unknown
traces, including traces outside the key's workspace, return 404. Because trace
ingestion can run asynchronously, retry 404 after ingestion completes with bounded
backoff. Invalid ratings, oversized fields or an unrelated span return 422.
Missing feedback envelopes return 400.

Single-user installations follow trace-ingest authentication: configure
`ActionAgent.ingest_api_key` whenever the mount is reachable beyond your machine.
Multi-tenant installations always require the account's telemetry key.

## Review feedback

Open **Agents → your agent → Feedback**. Filter by rating and submission date,
refresh after a new submission, and use **Open interaction trace** to inspect
the prompt and response. Response-specific votes also show their span ID.
Dates use the server's configured time zone; the end date includes that day.
Lists show 50 entries per page, newest first.

The summary reports positive and negative counts and the positive percentage
for all ratings matching the current filters, across all pages. For example,
3 positive and 1 negative produces 75% positive from 4 ratings. No ratings shows
an empty state rather than a zero satisfaction score. These are user votes,
separate from automated evaluations.

The dashboard reads `GET <mount>/api/feedback` using the dashboard session.
Optional query parameters are `agent_id`, `rating`, `source`, `trace` (a
trace's record id or trace ID), `from`, `to` and `page`.
Dates use `YYYY-MM-DD`. Response fields include `feedback`, `total`, `positive`,
`negative`, `positive_percentage` and `page`. Reads and submissions both scope
feedback through the associated workspace's traces.

## Implicit signals

Not every unhappy user presses thumbs down. When your application sees a user
regenerate an answer, abandon a reply or rephrase the same question, report it
as implicit feedback on the trace:

```sh
curl "$DASHBOARD_URL/api/feedback" \
  -H "Authorization: Bearer $TELEMETRY_API_KEY" \
  -H 'Content-Type: application/json' \
  --data '{"feedback":{"trace_id":"trace-example","feedback_id":"regenerated-example","rating":"negative","source":"implicit","signal":"regenerated","user_reference":"user-example"}}'
```

The signal names are yours to choose. The dashboard shows them and counts
them; it does not interpret them.

## Review a trace in the dashboard

Open a trace on the **Traces** page. Under its spans, **Your review** marks the
trace good or bad with an optional note. Each dashboard user holds one review
per trace: marking again replaces it and **Clear** removes it. The same panel
lists every piece of feedback the trace holds, with its source.

The dashboard writes reviews with `PUT <mount>/api/traces/:id/review`
(`rating`, optional `comment`) and `DELETE <mount>/api/traces/:id/review`,
using the dashboard session. The ingest key cannot create or overwrite a
review.

## Needs attention

The **Needs attention** panel at the top of the Traces page ranks the traces
most worth a person's time, over the last 24 hours, 7 days or 30 days. On an
agent's own Traces tab it covers that agent only.

A trace scores:

| Observation | Points |
| --- | --- |
| Each end-user thumbs down | 3 |
| A reviewer's bad mark | 3 |
| Each negative implicit signal | 2 |
| The trace failed | 2 |

A trace a reviewer marked good leaves the list, whatever else it holds: someone
has looked at it and judged it fine.

The panel also groups the listed traces by end user and by session. To make
that possible, set two attributes on the trace's root span, using the
OpenTelemetry names:

| Attribute | Meaning |
| --- | --- |
| `user.id` | An opaque identifier for the end user. Avoid email addresses. |
| `session.id` | The conversation or session the interaction belongs to. |

Feedback's own `user_reference` names the user when the trace does not carry
`user.id`. Each report reads the 1,000 most recent negative feedback rows and
the 1,000 most recent failed traces in its window. User and session totals
include all qualifying candidates, even when the displayed list is shorter.

The same ranking is available outside the browser: `GET
<mount>/api/feedback/attention` (`minutes`, `agent_id`, `limit`) with the
dashboard session, the `traces_attention` MCP tool, and `activeagent traces
attention`.

## Check the judge against people

An evaluation's judge is only useful while it scores answers the way the
people reading them would. Once traces carry human ratings, the dashboard can
measure that. Open an evaluation, expand **Judge vs. people** and choose
**Check the judge**. Dashboard calibration requires activeagent 1.10.0 or
later. For a suite evaluated by a host adapter, [run calibration in the host
application](#in-your-own-application) with its own judge. If a pending or
running check reaches 30 minutes, choose **Restart check** to replace it.

The check reads the agent's traces from the last 30 days that hold a human
label and a captured prompt and answer, up to 20 of them: half from the newest
rated bad and half from the newest rated good, then the newest of whichever
remain. It asks the evaluation's judge to score each against the evaluation's
`llm_judge` criteria, and compares the judge's verdict with the person's.

The judge is asked the way the evaluation's own runs ask it:

| The evaluation | The judge reads | An answer passes when |
| --- | --- | --- |
| A scenario suite | The user's message and the answer | Its mean criterion score reaches the suite's threshold (0.7 unless its catalog set declares one) |
| Sampled generations | The answer alone | Every `llm_judge` criterion scores 0.7 or more |

A sample run also fails a generation on its rule criteria. Those are not part
of the check, since a rule has no wording to revise.

| A trace's label | Comes from |
| --- | --- |
| The reviewers' majority | Any dashboard user's review of the trace |
| The end users' majority | End-user votes, when no reviewer marked the trace |
| None | A tie, or only implicit signals |

Implicit signals are not labels. They say something went wrong in the
interaction, not that the answer was bad.

The result shows:

- **Agreement**: the share of judged traces where the judge passed what the
  person rated good, or failed what the person rated bad, under the pass
  rule above.
- **Lenient** and **strict** disagreements: the judge passed an answer a
  person rated bad, or failed one a person rated good. Each links to its
  trace, with the person's comment.
- **Each criterion's own agreement**, which shows the criterion that is out
  of step when the others are not.
- **A suggested rewording** for each criterion that sided with the judge in
  a disagreement, written by the judge from those traces and the people's
  comments. When the people relied on something the judge is never shown,
  the suggestion says what. The judge reads only the user's message and the
  agent's answer.

**Use this wording** writes a suggestion into the evaluation's criteria. The
criterion keeps what it replaced under `revised`, and runs from then on are
judged by the new wording, so compare runs across the change with that in
mind. An evaluation with no `llm_judge` criterion is checked on whether the
task was done, and its suggestion is a criterion to add.

A check spends the evaluation owner's provider credits: one judge call per
trace and criterion, and one per suggestion. It needs content capture, since
a trace reported without its prompt and answer gives the judge nothing to
score; the result says how many rated traces were left out for that.

A check sends each rated answer, and for a suggestion the people's comments,
to the judge's provider. It records the judge's calls in telemetry without
their message bodies, so the rated content is not copied into new traces. If
the judge's provider fails on any scoring call the check fails with the
provider's error instead of reporting agreement over the answers it reached.
A failed rewording only leaves that suggestion out.

The same check is `GET` and `POST <mount>/api/evaluations/:id/calibration`
(`limit`, at most 50, and `days`, at most 90), `POST
<mount>/api/evaluations/:id/calibration/apply` (`key`), the
`evaluations_calibration` and `evaluations_calibrate` MCP tools, and
`activeagent evals calibration`.

### In your own application

An application that judges its own evaluation runs, or that keeps prompts and
answers out of its telemetry, can run the same check where the content lives.
`ActiveAgent::Evals::Calibration` takes the rated answers and the judge:

```ruby
examples = rated_messages.map do |message|
  { id: message.id, prompt: message.question, answer: message.answer,
    rating: message.rating, comment: message.comment }
end

report = ActiveAgent::Evals::Calibration.new(judge: judge, criteria: suite.criteria, examples: examples).call

report["agreement"]      # => 0.8
report["disagreements"]  # => [{ "id" => "42", "kind" => "lenient", "score" => 0.9, ... }]
report["suggestions"]    # => [{ "key" => "resolves_request", "prompt" => "...", "rationale" => "..." }]
```

`rating` is `"positive"` or `"negative"`. Pass `call(suggest: false)` to
measure agreement without asking the judge for rewordings. The judge's block
is told a rewording request is `kind: :revise`.

Give the check the pass rule your runs use, or it describes a judge they
never apply: `pass_threshold:` (0.7 by default) and `pass_rule:`, `:mean`
(the default) when an answer passes on its mean criterion score or `:every`
when each criterion must pass. An answer with a criterion the judge could not
score counts under `"unscored"`, not in the agreement. Build the judge with
`strict: true` to have a provider error raise instead.

To keep the rated content out of the traces the judge's own calls record,
wrap the check in `ActiveAgent::Telemetry.without_bodies { ... }`.

Feedback currently attaches to ingested telemetry traces; a conversation that
has not produced an ingested trace cannot receive feedback through this endpoint.
