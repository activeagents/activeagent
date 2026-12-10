// Words, tones and paths for grading one saved trace with an evaluation.
//
// Kept apart from the components (no React) so every sentence the panels
// print, and every code the API can answer with, is testable directly.

const count = (value) => Number(value || 0).toLocaleString('en-US');
const plural = (value, one, many = `${one}s`) => `${count(value)} ${Number(value) === 1 ? one : many}`;

// A result's outcome, as its badge reads.
export const OUTCOME_LABELS = {
  passed: 'Passed',
  failed: 'Failed',
  unscorable: 'Unscorable',
  error: 'Error',
  pending: 'Pending',
};

// Badge tones (primitives.jsx TONE): a judge error is a fault of the grading,
// not of the answer, so it gets its own tone apart from a failure.
const OUTCOME_TONES = {
  passed: 'success',
  failed: 'error',
  unscorable: 'warning',
  error: 'system',
  pending: 'info',
};

export const outcomeTone = (outcome) => OUTCOME_TONES[outcome] || 'muted';

// One criterion's state, as the result table reads.
export const STATE_LABELS = {
  passed: 'passed',
  failed: 'failed',
  unscorable: 'cannot be scored',
  judge_error: 'judge error',
  not_applicable: 'does not apply',
};

// Why a criterion was not scored. Each completes "cannot be scored: …"
// (or names the judge's failure, or why the criterion does not apply).
const REASONS = {
  content_not_captured: 'the answer was not captured',
  content_redacted: 'the answer was redacted',
  content_truncated: 'the answer was cut short before the part this criterion needs',
  answer_empty: 'the answer is empty',
  metric_missing: 'the trace does not record the measurement this criterion needs',
  judge_unavailable: 'no judge is configured',
  budget_exhausted: "the policy's judge budget for this period was spent",
  policy_inactive: 'the policy was disabled before the judge was asked',
  quota_denied: "the plan's quota for trace evaluation was used up",
  per_result_limit: 'this result reached its limit of judge calls',
  evaluation_changed: 'the evaluation changed before this trace was graded',
  trace_unavailable: 'the trace was deleted before it was graded',
  attempts_exhausted: 'grading was attempted too many times',
  judge_call_failed: 'the judge call failed',
  judge_response_unusable: "the judge's reply had no usable score",
  window_aggregate: 'it measures many traces together, not one',
  unsupported_type: 'this kind of criterion cannot grade a saved trace',
};

export const REASON_CODES = Object.keys(REASONS);

export const reasonSentence = (code) => REASONS[code] || 'the trace could not be graded on this criterion';

// Why the answer is missing from a trace, as "Answer: …" reads.
const CAUSES = {
  capture_off: 'not captured',
  not_stored_by_dashboard_runs: 'not stored by dashboard runs',
  generation_failed: 'the generation failed',
};

export const CAUSE_CODES = Object.keys(CAUSES);

export const causeSentence = (cause) => CAUSES[cause] || 'not recorded';

// Every code a grading request, a retry, a policy change or the report can be
// refused with, in words an operator can act on.
const REFUSALS = {
  // An evaluation that cannot grade this trace.
  evaluation_archived: 'The evaluation is archived.',
  scenario_suite: 'A scenario suite replays prompts; it does not grade a saved trace.',
  criteria_not_defined: 'The evaluation has no criteria yet: its judge writes them on its first run.',
  no_single_trace_criteria: 'None of its criteria can be scored on one trace.',
  judge_agent: "It evaluates the judge's own agent.",
  different_agent: 'This trace belongs to another agent.',
  // A trace that cannot be graded by hand.
  judge_trace: "This is a judge's trace; judge traces are not graded.",
  awaiting_input: 'This trace is waiting for input; grade it once its run finishes.',
  still_arriving: 'This trace is still arriving; try again in a few minutes.',
  // A policy that cannot be enabled.
  incompatible: 'The evaluation cannot grade traces.',
  agent_class_mismatch: "The agent's class name does not end in \"Agent\", so its traces cannot be matched.",
  judge_unavailable: 'No judge is configured for this evaluation.',
  judge_call_cap_zero: 'The judge call cap is 0; allow at least one call per period.',
  judge_on_host_credentials: "The judge would run on the host's credentials, which this dashboard does not allow.",
  cost_cap_unpriced: "A cost cap needs a priced judge model, and this judge's model has no known price.",
  acknowledgement_required: "Confirm that sampled answers are sent to the judge's provider.",
  open_ingest_acknowledgement_required: 'Confirm that anyone who can reach the ingest endpoint can add traces.',
  inline_queue_adapter: 'Jobs run inline here, so grading would run inside trace ingest. Use a background queue.',
  // A retry that was refused.
  evaluation_changed: 'The evaluation changed since this result; grade the trace again for the new version.',
  not_retryable: 'Nothing in this result can be graded again right now.',
  policy_not_active: 'The policy that made this result is not active.',
  budget_exhausted: "The policy's judge budget for this period is spent.",
  // Anything else the API answers with.
  unavailable: 'Trace evaluation is not set up on this dashboard yet.',
  invalid: 'Some values are not valid.',
  invalid_transition: 'The policy cannot move to that state from its current one.',
  cap_period_in_use: 'The period cannot change while this one has usage; wait for it to end.',
  invalid_range: 'Choose a range of at most 92 days, with the start before the end.',
  forbidden: 'You do not have permission to do this.',
};

export const REFUSAL_CODES = Object.keys(REFUSALS);

export const refusalSentence = (code) => REFUSALS[code] || 'The request was refused.';

export const PERMISSION_SENTENCE = 'You do not have permission to grade traces.';

// The sentence for a refused write, from its status and JSON body: a plan
// limit (the host's quota checker may add its own message), a denied
// permission, or a refusal code.
export const answerSentence = (status, body = {}) => {
  if (status === 402) return body?.message ? `Plan limit reached: ${body.message}` : 'Plan limit reached for trace evaluation.';
  if (status === 403) return PERMISSION_SENTENCE;
  if (body?.code && REFUSALS[body.code]) return REFUSALS[body.code];
  return body?.error || 'The request failed.';
};

const INPUT_LABELS = {
  answer: 'Answer',
  prompt: 'Prompt',
  instructions: 'Instructions',
  tool_calls: 'Tool calls',
  tool_arguments: 'Tool arguments',
  tool_results: 'Tool results',
  duration: 'Duration',
  output_tokens: 'Output tokens',
};

const ADAPTER_CONTENT_LIMIT = 4000;

const textState = (item) => {
  switch (item.state) {
    case 'present':
      if (item.preview) return 'a preview was captured';
      return item.chars != null ? `captured (${plural(item.chars, 'character')})` : 'captured';
    case 'truncated':
      // A known full length comes from the instrumentation's own marker.
      return item.chars != null
        ? `first ${count(ADAPTER_CONTENT_LIMIT)} of ${plural(item.chars, 'character')}`
        : `first ${count(ADAPTER_CONTENT_LIMIT)} characters`;
    case 'redacted': return 'redacted';
    case 'empty': return 'empty';
    default: return item.cause ? causeSentence(item.cause) : 'not captured';
  }
};

const bodiesState = (item) => {
  if (item.state === 'absent') return item.count ? 'not captured' : 'none';
  const captured = `${count(item.captured)} of ${count(item.count)} captured`;
  if (item.state === 'redacted') return `${captured}, some redacted`;
  if (item.state === 'truncated') return `${captured}, some cut short`;
  return item.preview ? `${captured} as a preview` : captured;
};

// One line per captured input: what the trace holds for it, in words.
export const inputLine = (item) => {
  const label = INPUT_LABELS[item?.key] || String(item?.key || 'Input');
  switch (item?.key) {
    case 'tool_calls': {
      if (!item.count) return `${label}: none`;
      const names = (item.names || []).length ? ` (${item.names.join(', ')})` : '';
      const errors = item.errors ? `, ${count(item.errors)} errored` : '';
      return `${label}: ${count(item.count)}${names}${errors}`;
    }
    case 'tool_arguments':
    case 'tool_results':
      return `${label}: ${bodiesState(item)}`;
    case 'duration':
      return item.state === 'present' && item.ms != null ? `${label}: ${count(Math.round(item.ms))} ms` : `${label}: not recorded`;
    case 'output_tokens':
      return item.state === 'present' && item.tokens != null ? `${label}: ${count(item.tokens)}` : `${label}: not recorded`;
    default:
      return `${label}: ${textState(item)}`;
  }
};

// What grading would do with one criterion, before any judge call.
export const criterionPreview = (criterion) => {
  if (criterion?.expected === 'scorable') return 'will be scored';
  if (criterion?.expected === 'not_applicable') return 'does not apply to one trace';
  return `cannot be scored: ${reasonSentence(criterion?.reason)}`;
};

// The first 12 characters of an evaluation version's digest.
export const shortVersion = (digest) => String(digest || '').slice(0, 12);

const utcDay = (date) => date.toISOString().slice(0, 10);

// The report's default range: the seven UTC days ending today, inclusive.
export const defaultRange = (now = new Date()) => {
  const from = new Date(now.getTime());
  from.setUTCDate(from.getUTCDate() - 6);
  return { from: utcDay(from), to: utcDay(now) };
};

const REPORT_PARAMS = { agentId: 'agent_id', evaluationId: 'evaluation_id', projectId: 'project_id' };

// The report's request path. Params left empty are not sent.
export const reportQuery = (params = {}) => {
  const query = new URLSearchParams();
  Object.entries(params).forEach(([key, value]) => {
    if (value == null || value === '') return;
    query.set(REPORT_PARAMS[key] || key, String(value));
  });
  const text = query.toString();
  return text ? `/api/trace_evaluations?${text}` : '/api/trace_evaluations';
};

// The Traces view's link to one trace, mount-relative. Always the whole
// external id, which the server matches exactly.
export const tracePath = (externalId) => `/traces?trace=${encodeURIComponent(String(externalId ?? ''))}`;

// Whether a trace fetched for +target+ is the one asked for. The trace lookup
// also reads a target's leading digits as a record id ("12ab…" finds record
// 12), so a deleted trace can be answered with an unrelated one. A target
// answers to the whole external id, to a prefix of it (the short ids links
// carry), or to the record id itself.
export const traceAnswers = (target, trace) => {
  if (!trace || target == null) return false;
  const wanted = String(target);
  if (wanted === '') return false;
  const externalId = trace.trace_id == null ? '' : String(trace.trace_id);
  if (externalId !== '' && externalId.startsWith(wanted)) return true;
  return trace.id != null && String(trace.id) === wanted;
};
