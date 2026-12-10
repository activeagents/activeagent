// Words, tones and paths for grading one saved trace with an evaluation.
//
// Kept apart from the components (no React) so every sentence the panels
// print, and every code the API can answer with, is testable directly.

const count = (value) => Number(value || 0).toLocaleString('en-US');
// "1 result", "198 results".
export const plural = (value, one, many = `${one}s`) => `${count(value)} ${Number(value) === 1 ? one : many}`;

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
  invalid_config: 'its min_calls or max_calls is not a whole number of 0 or more, or max_calls is below min_calls',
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
  judge_unavailable: 'The evaluation asks the judge, and the judge cannot be asked.',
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
  invalid_range: 'Choose a start on or before the end, at most 92 days apart.',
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

// A score as stored: three places. Fewer would round a failed criterion's
// 0.699 up to the 0.70 pass mark.
export const scoreText = (score) => {
  if (score == null || score === '') return '—';
  const value = Number(score);
  return Number.isFinite(value) ? value.toFixed(3) : '—';
};

// The button a result card offers, if any: 'grade_again' for a manual result
// whose trace changed, 'retry' for a result the API calls retryable. Only a
// finished result offers one. A result still pending is already queued, and
// for a manual one a job that never ran is picked up by pressing Evaluate
// again. Nothing is offered where the API would refuse every press: without
// the permission to grade, on a result of an older version of its evaluation
// (Evaluate grades the current one), or on an automatic result whose policy
// is not active.
export const resultAction = (result, { canEvaluate = true } = {}) => {
  if (!result || !canEvaluate) return null;
  if (result.status !== 'complete') return null;
  if (result.evaluation?.current === false) return null;
  if (result.source === 'manual' && result.trace?.changed) return 'grade_again';
  if (result.source === 'auto' && result.policy_state !== 'active') return null;
  return result.retryable ? 'retry' : null;
};

// The instant a timestamp names, or null: one written in UTC and one with
// an offset compare equal.
const instant = (value) => {
  if (value == null || value === '') return null;
  const time = Date.parse(value);
  return Number.isNaN(time) ? null : time;
};

// Whether two answers about one complete result describe the same grade.
// A retry or a regrade starts over and completes again, so a later grade
// differs in its completion time, attempts, outcome, score or judge calls.
const sameGrade = (a, b) => (
  a.status === 'complete' && b.status === 'complete'
  && ['outcome', 'score', 'attempts'].every((field) => (a[field] ?? null) === (b[field] ?? null))
  && instant(a.completed_at) != null && instant(a.completed_at) === instant(b.completed_at)
  && (a.evaluation?.version ?? null) === (b.evaluation?.version ?? null)
  && (a.judge?.calls ?? null) === (b.judge?.calls ?? null)
);

// +result+ with the criteria and inputs of +other+, an answer about the same
// result, when +result+ is a summary without them and both describe the same
// grade. Otherwise +result+ as it is, so criteria of one grade are never
// shown under another.
export const withCriteria = (result, other) => {
  if (!result || Array.isArray(result.criteria) || !Array.isArray(other?.criteria)) return result;
  return sameGrade(result, other) ? { ...result, criteria: other.criteria, inputs: other.inputs } : result;
};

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

// --- the trace grading policy of one evaluation ------------------------------

export const POLICY_STATE_LABELS = { disabled: 'Disabled', active: 'Active', paused: 'Paused' };

// The moves each state allows, as the buttons that make them. A policy that
// was never saved is disabled.
const POLICY_MOVES = {
  disabled: [{ label: 'Enable', state: 'active' }],
  active: [{ label: 'Pause', state: 'paused' }, { label: 'Disable', state: 'disabled' }],
  paused: [{ label: 'Resume', state: 'active' }, { label: 'Disable', state: 'disabled' }],
};

export const policyMoves = (state) => POLICY_MOVES[state] || POLICY_MOVES.disabled;

export const POLICY_PERMISSION_SENTENCE = 'You do not have permission to change trace grading policies.';

// Why the dashboard paused a policy on its own, and what to fix before
// resuming it.
// Each sentence describes the cause as it was when the policy was paused, and
// what to do only if it still holds: a save keeps the reason until the next
// move, so the cause may already be fixed. Whatever still stops a resume is
// named on its own line (or asked for by the acknowledgement box).
const PAUSE_REASONS = {
  judge_unavailable: 'Paused by the dashboard: no judge was available for this evaluation. If there still is none, add a provider key or pin a judge model the dashboard can run, then resume.',
  evaluation_incompatible: 'Paused by the dashboard: the evaluation could no longer grade traces (it was archived, became a scenario suite, or lost its single-trace criteria). If it still cannot, fix the evaluation, then resume.',
  // The judge rules enabling checks, met again when a sampled trace was
  // about to be sent to the judge.
  judge_call_cap_zero: 'Paused by the dashboard: the judge call cap was 0, so the judge could not be asked. If it still is, raise it above 0 and save, then resume.',
  judge_on_host_credentials: "Paused by the dashboard: the judge would have run on the host's provider credentials, which this dashboard does not allow. If it still would, add a provider API key for the judge's provider or ask the host to allow it, then resume.",
  cost_cap_unpriced: "Paused by the dashboard: a cost cap was set and the judge's model had no known price, so the cap could not hold. If that is still so, pin a priced judge model or remove the cost cap, then resume.",
  acknowledgement_required: "Paused by the dashboard: the evaluation asked the judge, and nobody had confirmed that sampled answers are sent to the judge's provider. If a box below asks to send captured answers to the judge's provider, tick it, then resume.",
};

export const PAUSE_REASON_CODES = Object.keys(PAUSE_REASONS);

export const pauseReasonSentence = (code) => PAUSE_REASONS[code] || 'Paused by the dashboard. Check the evaluation and its judge, then resume.';

// The cap a policy reached in its current period, as the policy reports it.
const EXHAUSTED = {
  judge_calls: 'The judge call cap for this period was reached: later traces are not graded until it resets.',
  results: 'The results cap for this period was reached: later traces are not graded until it resets.',
  cost: 'The cost cap for this period was reached: later traces are not graded until it resets.',
  cost_unknown: 'Cost unknown: a judge call could not be priced, so the cost cap stops grading until the period resets.',
};

export const EXHAUSTED_CODES = Object.keys(EXHAUSTED);

export const exhaustedSentence = (code) => EXHAUSTED[code] || 'A cap for this period was reached.';

// The sentence for a refusal to enable a policy, with the detail the API
// sends beside some codes: the evaluation's own refusal for incompatible, and
// why the judge cannot be asked for judge_unavailable.
export const policyRefusalSentence = (code, detail) => {
  if (code === 'incompatible' && detail && REFUSALS[detail]) return `${REFUSALS.incompatible} ${REFUSALS[detail]}`;
  if (code === 'judge_unavailable' && typeof detail === 'string' && detail.trim()) {
    return `${REFUSALS.judge_unavailable.replace(/\.$/, '')}: ${detail.trim().replace(/\.$/, '')}.`;
  }
  return refusalSentence(code);
};

// The sentence for a refused policy change: a denied permission, a refusal
// that carries its detail, values out of range with the server's list, or
// any other code.
export const policyAnswerSentence = (status, body = {}) => {
  if (status === 403) return POLICY_PERMISSION_SENTENCE;
  if (body?.code === 'incompatible' && body.detail && REFUSALS[body.detail]) return policyRefusalSentence(body.code, body.detail);
  if (body?.code === 'judge_unavailable' && typeof body.detail === 'string' && body.detail.trim()) {
    return policyRefusalSentence(body.code, body.detail);
  }
  if (body?.code === 'invalid' && Array.isArray(body.errors) && body.errors.length) {
    return `${REFUSALS.invalid.replace(/\.$/, '')}: ${body.errors.join('; ')}.`;
  }
  return answerSentence(status, body);
};

// Refusals the acknowledgement boxes already explain.
const ACKNOWLEDGED_BY_BOXES = ['acknowledgement_required', 'open_ingest_acknowledgement_required'];

// The refusal the panel names before the operator presses Enable, or null.
// None while the policy is active, and none the acknowledgement boxes
// already explain. Before the first save the API decides readiness.refusal
// for a policy with the columns' defaults, whose judge call cap is 0; the
// first Enable sends the form's cap instead, so judge_call_cap_zero applies
// only while the form's cap is 0 too.
export const enableRefusal = (readiness = {}, { state = 'disabled', policy = null, judgeCallCap } = {}) => {
  const code = readiness?.refusal;
  if (!code || state === 'active' || ACKNOWLEDGED_BY_BOXES.includes(code)) return null;
  if (!policy && code === 'judge_call_cap_zero' && Number(judgeCallCap) > 0) return null;
  return code;
};

// What the form shows before a policy is first saved.
export const POLICY_DEFAULTS = { percent: '10', judgeCallCap: '100', capPeriod: 'day', costCap: '', resultCap: '1000', agentAction: '' };

const fractionPercent = (fraction) => {
  const value = Number(fraction);
  return Number.isFinite(value) ? String(Number((value * 100).toFixed(3))) : POLICY_DEFAULTS.percent;
};

// The form's values for a saved policy, or the defaults when there is none.
// Every value is the text its input holds.
export const policyForm = (policy) => {
  if (!policy) return { ...POLICY_DEFAULTS };
  return {
    percent: fractionPercent(policy.grade_fraction),
    judgeCallCap: policy.judge_call_cap == null ? '' : String(policy.judge_call_cap),
    capPeriod: policy.cap_period || 'day',
    costCap: policy.cost_cap_usd == null ? '' : String(Number(policy.cost_cap_usd)),
    resultCap: policy.result_cap == null ? '' : String(policy.result_cap),
    agentAction: policy.agent_action || '',
  };
};

const toNumber = (text) => (String(text).trim() === '' ? null : Number(text));

// Each form field and the policy param it is sent as.
const POLICY_PARAMS = {
  percent: ['grade_fraction', (text) => {
    const value = toNumber(text);
    return value == null || Number.isNaN(value) ? value : Number((value / 100).toFixed(5));
  }],
  judgeCallCap: ['judge_call_cap', toNumber],
  capPeriod: ['cap_period', (text) => text],
  costCap: ['cost_cap_usd', toNumber],
  resultCap: ['result_cap', toNumber],
  agentAction: ['agent_action', (text) => (text === '' ? null : text)],
};

// The params a save sends: only the fields whose value differs from the
// saved one, so a change made elsewhere to another field is not overwritten.
// With no saved policy every field is sent, so the policy created is the one
// the form shows (a cost cap left blank is left out).
export const policyChanges = (form, saved) => {
  const params = {};
  Object.entries(POLICY_PARAMS).forEach(([field, [param, cast]]) => {
    const value = cast(form[field] ?? '');
    if (saved) {
      if (value !== cast(saved[field] ?? '')) params[param] = value;
    } else if (value !== null) {
      params[param] = value;
    }
  });
  return params;
};

const PERIOD_WORDS = { day: 'today', month: 'this month' };

// "37 of 200 judge calls used today".
export const judgeCallsLine = (policy) => {
  const used = policy?.period?.judge_calls ?? 0;
  return `${count(used)} of ${count(policy?.judge_call_cap)} judge calls used ${PERIOD_WORDS[policy?.cap_period] || 'this period'}`;
};

// When the period's counters return to zero, in UTC: the time alone for a
// daily period, the date and time for a monthly one.
export const resetLine = (policy) => {
  const ends = policy?.period?.ends_at;
  if (!ends) return null;
  const date = new Date(ends);
  if (Number.isNaN(date.getTime())) return null;
  const time = date.toISOString().slice(11, 16);
  return policy.cap_period === 'month' ? `resets ${date.toISOString().slice(0, 10)} ${time} UTC` : `resets ${time} UTC`;
};

// One line per readiness problem an operator should know about before
// enabling, or while the policy runs. +multiTenant+ says whether the
// dashboard serves many accounts (the page's meta.multiTenant): there a judge
// on the host's credentials runs on a key that is not the account's own;
// on a single-tenant install it is simply the key in the configuration.
export const policyWarnings = (readiness = {}, { multiTenant = false } = {}) => {
  const lines = [];
  const judge = readiness.judge || {};
  const judgeName = [judge.provider, judge.model].filter(Boolean).join(' ') || 'the judge';
  if (readiness.evaluation_archived) lines.push({ key: 'evaluation_archived', text: 'This evaluation is archived. Unarchive it before enabling trace grading.' });
  if (readiness.open_ingest) {
    lines.push({ key: 'open_ingest', text: "This dashboard's ingest endpoint takes traces without a key: anyone who can reach it can add traces. Set an ingest API key to close it." });
  }
  if (readiness.inline_queue) {
    lines.push({ key: 'inline_queue', text: 'Jobs run inline on this dashboard, so grading would run inside trace ingest. Configure a background queue adapter before enabling.' });
  }
  if (judge.needed && judge.ready === false) {
    lines.push({ key: 'judge_not_ready', text: `The judge is not ready${judge.reason ? `: ${judge.reason}` : ''}. Add a provider key or pin a judge model.` });
  }
  if (judge.needed && judge.credentials === 'host') {
    lines.push({
      key: 'judge_on_host_credentials',
      text: multiTenant
        ? `The judge (${judgeName}) runs on the host's provider credentials, not this account's.`
        : `The judge (${judgeName}) runs on the provider key in this dashboard's configuration.`,
    });
  }
  // A judge that is not ready has no model to price: the line above says so.
  if (judge.needed && judge.ready !== false && judge.priced === false) {
    lines.push({ key: 'judge_unpriced', text: `The judge's model (${judgeName}) has no known price: its calls are counted but their cost is not, and a cost cap cannot be set.` });
  }
  if (readiness.recent_reported === 0) {
    lines.push({ key: 'recent_reported', text: "None of this agent's last 500 traces was reported by an application. Dashboard runs are not graded automatically." });
  }
  if (readiness.trigger_installed === false) {
    lines.push({ key: 'trigger_installed', text: "The host's trace model does not inherit from ActionAgent::TelemetryTrace, so new traces never reach automatic grading." });
  }
  if (readiness.match_stale) lines.push({ key: 'match_stale', text: "The agent's class name changed. Save the policy to follow it." });
  return lines;
};

// --- the report ----------------------------------------------------------------

export const SOURCE_LABELS = { manual: 'Manual', auto: 'Automatic', scenario_replay: 'Scenario replay' };

// A ratio from 0 to 1 as a whole percent, or a dash when unknown. A ratio
// that is neither none nor all never rounds to 0% or 100%: it keeps one
// decimal there ("0.4%", "99.9%"), or reads "<0.1%" below that.
export const percentText = (ratio) => {
  if (ratio == null || ratio === '') return '—';
  const value = Number(ratio);
  if (!Number.isFinite(value)) return '—';
  const percent = value * 100;
  const whole = Math.round(percent);
  if ((whole === 0 && percent > 0) || (whole === 100 && percent < 100)) {
    const tenths = Number(percent.toFixed(1));
    if (tenths === 0) return '<0.1%';
    return `${tenths === 100 ? 99.9 : tenths}%`;
  }
  return `${whole}%`;
};

// A policy's grade fraction as a percent, as precise as the policy form
// takes it ("0.4%", "12.5%"), or a dash when unknown.
export const fractionText = (fraction) => {
  if (fraction == null || fraction === '') return '—';
  const value = Number(fraction);
  return Number.isFinite(value) ? `${Number((value * 100).toFixed(3))}%` : '—';
};

// A timestamp as its UTC day and minute, "2026-12-03 03:00", whatever
// offset it was written with, or a dash when missing or unreadable.
export const utcMinute = (value) => {
  if (value == null || value === '') return '—';
  const time = new Date(value);
  return Number.isNaN(time.getTime()) ? '—' : time.toISOString().slice(0, 16).replace('T', ' ');
};

// The UTC day of a timestamp, "2026-12-03", or null when unreadable.
const timestampDay = (value) => {
  if (value == null || value === '') return null;
  const time = new Date(value);
  return Number.isNaN(time.getTime()) ? null : time.toISOString().slice(0, 10);
};

// An agent's name with its action after it, unless the name already ends
// in that action (an observed agent is named "Class.action").
export const agentActionSuffix = (agentName, action) => {
  if (!action) return null;
  return agentName && String(agentName).endsWith(`.${action}`) ? null : action;
};

const usd = (value) => `$${Number(value).toFixed(4)}`;

// "Judge: 159 calls, $0.0712 (0 unpriced)".
export const judgeLine = (judge = {}) => {
  const cost = judge.cost_usd == null ? 'cost unknown' : usd(judge.cost_usd);
  return `Judge: ${plural(judge.calls, 'call')}, ${cost} (${count(judge.unpriced_calls)} unpriced)`;
};

// What the three sources leave out of the report.
export const notIncludedLine = (notIncluded = {}) => (
  `Not included: ${plural(notIncluded.generation_sampling_runs, 'run')} of sampling evaluations and ${plural(notIncluded.imported_runs, 'imported run')}.`
);

// The traces a policy left out of its coverage, as they read beside it.
export const excludedLine = (excluded = {}) => (
  `${count(excluded.not_ok)} not OK, ${plural(excluded.dashboard_service, 'dashboard run')}`
);

// "193 of 800 (24%)", or a dash when coverage cannot be computed.
export const coverageText = (coverage = {}) => {
  if (coverage.ratio == null || coverage.candidates == null) return `${count(coverage.graded)} graded, coverage —`;
  return `${count(coverage.graded)} of ${count(coverage.candidates)} (${percentText(coverage.ratio)})`;
};

// Whether the range starts on a UTC day before that of the oldest trace
// the caller can see. The oldest trace kept may be the first ever received
// or the oldest left by retention: the report cannot tell which, so this
// says only that nothing before it is counted. The range's own first day
// never counts as before.
export const rangeBeforeHistory = (from, historyStartsAt) => {
  if (!from || !/^\d{4}-\d{2}-\d{2}$/.test(String(from))) return false;
  const historyDay = timestampDay(historyStartsAt);
  return historyDay != null && String(from) < historyDay;
};

// The notice for a range that starts before the oldest trace kept.
export const historyLine = (historyStartsAt) => (
  `The oldest trace kept is from ${timestampDay(historyStartsAt)}; results for any traces before then are not counted.`
);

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
