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
the 1,000 most recent failed traces in its window.

The same ranking is available outside the browser: `GET
<mount>/api/feedback/attention` (`minutes`, `agent_id`, `limit`) with the
dashboard session, the `traces_attention` MCP tool, and `activeagent traces
attention`.

Feedback currently attaches to ingested telemetry traces; a conversation that
has not produced an ingested trace cannot receive feedback through this endpoint.
