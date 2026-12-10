import assert from 'node:assert/strict';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import test, { after, before } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import {
  CAUSE_CODES,
  OUTCOME_LABELS,
  REASON_CODES,
  REFUSAL_CODES,
  STATE_LABELS,
  agentActionSuffix,
  answerSentence,
  causeSentence,
  criterionPreview,
  defaultRange,
  enableRefusal,
  fractionText,
  historyLine,
  inputLine,
  outcomeTone,
  percentText,
  plural,
  policyAnswerSentence,
  policyRefusalSentence,
  policyWarnings,
  rangeBeforeHistory,
  reasonSentence,
  refusalSentence,
  reportQuery,
  resetLine,
  resultAction,
  scoreText,
  shortVersion,
  tracePath,
  traceAnswers,
  utcMinute,
  withCriteria,
} from '../utils/traceEvaluations.mjs';

// The badge tones that exist, read from the shared primitives.
const bundlePath = fileURLToPath(new URL(`../node_modules/.cache/trace-evaluation-tones-${process.pid}.mjs`, import.meta.url));
let TONE;

before(async () => {
  const { outputFiles } = await build({
    stdin: { contents: "export { TONE } from './components/dashboard/primitives.jsx';", resolveDir: fileURLToPath(new URL('..', import.meta.url)), loader: 'jsx' },
    bundle: true, write: false, format: 'esm', platform: 'node', external: ['react'], logLevel: 'error',
  });
  mkdirSync(dirname(bundlePath), { recursive: true });
  writeFileSync(bundlePath, outputFiles[0].text);
  TONE = Object.keys((await import(pathToFileURL(bundlePath).href)).TONE);
});

after(() => rmSync(bundlePath, { force: true }));

// Every reason a criterion can be left unscored, by name.
const REASONS = [
  'content_not_captured', 'content_redacted', 'content_truncated', 'answer_empty', 'metric_missing',
  'judge_unavailable', 'budget_exhausted', 'policy_inactive', 'quota_denied', 'per_result_limit',
  'evaluation_changed', 'trace_unavailable', 'attempts_exhausted',
  'judge_call_failed', 'judge_response_unusable', 'invalid_config',
  'window_aggregate', 'unsupported_type',
];

// Every code a request can be refused with: compatibility, a trace that
// cannot be graded by hand, activation, retry, and the rest of the API.
const REFUSALS = [
  'evaluation_archived', 'scenario_suite', 'criteria_not_defined', 'no_single_trace_criteria', 'judge_agent', 'different_agent',
  'judge_trace', 'awaiting_input', 'still_arriving',
  'incompatible', 'agent_class_mismatch', 'judge_unavailable', 'judge_call_cap_zero', 'judge_on_host_credentials',
  'cost_cap_unpriced', 'acknowledgement_required', 'open_ingest_acknowledgement_required', 'inline_queue_adapter',
  'evaluation_changed', 'not_retryable', 'policy_not_active', 'budget_exhausted',
  'unavailable', 'invalid', 'invalid_transition', 'cap_period_in_use', 'invalid_range', 'forbidden',
];

test('each of the eighteen reasons has its own sentence, and an unknown one a generic sentence', () => {
  assert.equal(REASONS.length, 18);
  assert.deepEqual([...REASON_CODES].sort(), [...REASONS].sort());
  const generic = reasonSentence('no_such_reason');
  assert.ok(generic.length > 0);
  const sentences = REASONS.map((code) => reasonSentence(code));
  sentences.forEach((sentence, index) => {
    assert.ok(sentence.length > 0, REASONS[index]);
    assert.notEqual(sentence, generic, REASONS[index]);
  });
  assert.equal(new Set(sentences).size, 18, 'no two reasons read the same');
  assert.equal(reasonSentence('judge_unavailable'), 'no judge is configured');
  assert.equal(reasonSentence('content_not_captured'), 'the answer was not captured');
});

test('each cause of a missing answer has its words', () => {
  assert.deepEqual([...CAUSE_CODES].sort(), ['capture_off', 'generation_failed', 'not_stored_by_dashboard_runs']);
  assert.equal(causeSentence('capture_off'), 'not captured');
  assert.equal(causeSentence('not_stored_by_dashboard_runs'), 'not stored by dashboard runs');
  assert.equal(causeSentence('generation_failed'), 'the generation failed');
  assert.ok(causeSentence('something_else').length > 0);
});

test('every refusal code has its own sentence', () => {
  assert.deepEqual([...REFUSAL_CODES].sort(), [...new Set(REFUSALS)].sort());
  const generic = refusalSentence('no_such_code');
  for (const code of REFUSALS) {
    const sentence = refusalSentence(code);
    assert.ok(sentence.length > 0, code);
    assert.notEqual(sentence, generic, code);
  }
});

test('a refused write reads as its plan limit, its permission or its code', () => {
  assert.match(answerSentence(402, { error: 'Plan limit reached', message: 'Upgrade to grade traces' }), /Upgrade to grade traces/);
  assert.match(answerSentence(402, { error: 'Plan limit reached' }), /Plan limit reached/);
  assert.match(answerSentence(403, { code: 'forbidden', permission: 'evaluate_trace' }), /permission to grade traces/);
  assert.equal(answerSentence(422, { error: 'x', code: 'scenario_suite' }), refusalSentence('scenario_suite'));
  assert.equal(answerSentence(409, { error: 'x', code: 'not_retryable' }), refusalSentence('not_retryable'));
  assert.equal(answerSentence(400, { error: 'evaluation_id is required' }), 'evaluation_id is required');
});

test('the five outcomes take five distinct existing badge tones', () => {
  const outcomes = ['passed', 'failed', 'unscorable', 'error', 'pending'];
  const tones = outcomes.map(outcomeTone);
  assert.equal(new Set(tones).size, 5);
  for (const tone of tones) assert.ok(TONE.includes(tone), tone);
  assert.equal(outcomeTone('passed'), 'success');
  assert.equal(outcomeTone('failed'), 'error');
  assert.deepEqual(Object.keys(OUTCOME_LABELS).sort(), [...outcomes].sort());
  assert.deepEqual(Object.keys(STATE_LABELS).sort(), ['failed', 'judge_error', 'not_applicable', 'passed', 'unscorable']);
});

test('what was captured reads in words', () => {
  assert.equal(inputLine({ key: 'answer', state: 'absent', cause: 'capture_off', chars: null }), 'Answer: not captured');
  assert.equal(inputLine({ key: 'answer', state: 'absent', cause: 'not_stored_by_dashboard_runs', chars: null }), 'Answer: not stored by dashboard runs');
  assert.equal(inputLine({ key: 'answer', state: 'absent', cause: 'generation_failed', chars: null }), 'Answer: the generation failed');
  // A marked truncation knows the full length; an unmarked one does not.
  assert.equal(inputLine({ key: 'answer', state: 'truncated', chars: 9120 }), 'Answer: first 4,000 of 9,120 characters');
  assert.equal(inputLine({ key: 'answer', state: 'truncated', chars: null }), 'Answer: first 4,000 characters');
  assert.equal(inputLine({ key: 'answer', state: 'present', chars: 311 }), 'Answer: captured (311 characters)');
  assert.equal(inputLine({ key: 'answer', state: 'redacted', chars: null }), 'Answer: redacted');
  assert.equal(inputLine({ key: 'answer', state: 'empty', chars: null }), 'Answer: empty');
  assert.equal(inputLine({ key: 'prompt', state: 'present', chars: 22, preview: true }), 'Prompt: a preview was captured');
  assert.equal(inputLine({ key: 'prompt', state: 'present', chars: 22 }), 'Prompt: captured (22 characters)');
  assert.equal(inputLine({ key: 'tool_calls', state: 'present', count: 1, names: ['lookup_order'], errors: 0 }), 'Tool calls: 1 (lookup_order)');
  assert.equal(inputLine({ key: 'tool_calls', state: 'present', count: 3, names: ['lookup_order', 'refund'], errors: 1 }), 'Tool calls: 3 (lookup_order, refund), 1 errored');
  assert.equal(inputLine({ key: 'tool_calls', state: 'present', count: 0, names: [], errors: 0 }), 'Tool calls: none');
  assert.equal(inputLine({ key: 'tool_arguments', state: 'absent', count: 1, captured: 0 }), 'Tool arguments: not captured');
  assert.equal(inputLine({ key: 'tool_results', state: 'truncated', count: 2, captured: 2 }), 'Tool results: 2 of 2 captured, some cut short');
  assert.equal(inputLine({ key: 'duration', state: 'present', ms: 812.4 }), 'Duration: 812 ms');
  assert.equal(inputLine({ key: 'output_tokens', state: 'present', tokens: 96 }), 'Output tokens: 96');
  assert.equal(inputLine({ key: 'output_tokens', state: 'absent' }), 'Output tokens: not recorded');
});

test('what grading would do with each criterion reads in words', () => {
  assert.equal(criterionPreview({ expected: 'scorable', reason: null }), 'will be scored');
  assert.equal(criterionPreview({ expected: 'unscorable', reason: 'content_not_captured' }), 'cannot be scored: the answer was not captured');
  assert.equal(criterionPreview({ expected: 'unscorable', reason: 'judge_unavailable' }), 'cannot be scored: no judge is configured');
  assert.equal(criterionPreview({ expected: 'not_applicable', reason: 'window_aggregate' }), 'does not apply to one trace');
  // A tool_called criterion whose call bounds are not whole numbers, or whose max is below its min.
  assert.equal(criterionPreview({ expected: 'unscorable', reason: 'invalid_config' }),
    'cannot be scored: its min_calls or max_calls is not a whole number of 0 or more, or max_calls is below min_calls');
  assert.doesNotMatch(reasonSentence('invalid_config'), /:/);
});

test('a fetched trace answers a target only when it is that trace', () => {
  const trace = { id: 12, trace_id: '5f0c2b7d9e8a4c1b' };
  assert.equal(traceAnswers('5f0c2b7d9e8a4c1b', trace), true, 'the whole external id');
  assert.equal(traceAnswers('5f0c2b7d', trace), true, 'a prefix of the external id');
  assert.equal(traceAnswers('12', trace), true, 'the record id as a string');
  assert.equal(traceAnswers(12, trace), true, 'the record id as a number');
  // The lookup reads "12ab34…" as record 12: that trace is not the one asked for.
  assert.equal(traceAnswers('12ab34cd56ef7890', trace), false);
  assert.equal(traceAnswers('12ab34cd56ef7890', { id: 12, trace_id: 'ffff0000aaaa1111' }), false);
  assert.equal(traceAnswers('5f0c', null), false);
  assert.equal(traceAnswers('', trace), false);
  assert.equal(traceAnswers(null, trace), false);
});

test('versions, ranges, report queries and trace links', () => {
  const digest = '9f2c1a7b3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8';
  assert.equal(shortVersion(digest), '9f2c1a7b3d4e');
  assert.equal(shortVersion(digest).length, 12);
  assert.equal(shortVersion(null), '');

  assert.deepEqual(defaultRange(new Date('2026-12-09T10:00:00Z')), { from: '2026-12-03', to: '2026-12-09' });
  assert.deepEqual(defaultRange(new Date('2026-03-02T23:59:00Z')), { from: '2026-02-24', to: '2026-03-02' });

  assert.equal(reportQuery({ from: '2026-12-03', to: '2026-12-09', agentId: '', source: null, outcome: undefined, page: 2 }),
    '/api/trace_evaluations?from=2026-12-03&to=2026-12-09&page=2');
  assert.equal(reportQuery({ from: '2026-12-03', to: '2026-12-09', agentId: 7, evaluationId: 3, projectId: 1, source: 'auto', outcome: 'failed' }),
    '/api/trace_evaluations?from=2026-12-03&to=2026-12-09&agent_id=7&evaluation_id=3&project_id=1&source=auto&outcome=failed');
  assert.equal(reportQuery({}), '/api/trace_evaluations');

  assert.equal(tracePath('5f0c2b7d9e8a4c1b'), '/traces?trace=5f0c2b7d9e8a4c1b');
});

test('scores read to three places, so a failed 0.699 never reads as the 0.70 pass mark', () => {
  assert.equal(scoreText(0.699), '0.699');
  assert.equal(scoreText(1.0), '1.000');
  assert.equal(scoreText(0.7), '0.700');
  assert.equal(scoreText('0.25'), '0.250');
  assert.equal(scoreText(null), '—');
  assert.equal(scoreText(undefined), '—');
  assert.equal(scoreText('not a number'), '—');
});

test('a result card offers Retry or Grade again only where the API would take it', () => {
  const done = (overrides = {}) => ({
    source: 'manual', status: 'complete', retryable: true, policy_state: null,
    evaluation: { current: true }, trace: { changed: false }, ...overrides,
  });
  assert.equal(resultAction(done()), 'retry');
  assert.equal(resultAction(done({ retryable: false })), null);
  assert.equal(resultAction(done({ retryable: false, trace: { changed: true } })), 'grade_again');
  // A result no job holds yet is retryable to the API, but it is queued.
  assert.equal(resultAction(done({ status: 'pending' })), null);
  assert.equal(resultAction(done({ status: 'running', trace: { changed: true } })), null);
  // Refused every time: an older version, no permission, a policy not active.
  assert.equal(resultAction(done({ evaluation: { current: false } })), null);
  assert.equal(resultAction(done({ evaluation: { current: false }, trace: { changed: true } })), null);
  assert.equal(resultAction(done(), { canEvaluate: false }), null);
  assert.equal(resultAction(done({ trace: { changed: true } }), { canEvaluate: false }), null);
  assert.equal(resultAction(done({ source: 'auto', policy_state: 'active' })), 'retry');
  for (const state of ['paused', 'disabled', null]) assert.equal(resultAction(done({ source: 'auto', policy_state: state })), null, String(state));
  // An automatic result is never graded again for a changed trace.
  assert.equal(resultAction(done({ source: 'auto', policy_state: 'active', retryable: false, trace: { changed: true } })), null);
  assert.equal(resultAction(null), null);
});

test('a judge that cannot be asked is refused with the reason the API gives', () => {
  const reason = 'The installed activeagent cannot run the judge untraced; upgrade it to grade traces with a judge';
  const expected = `The evaluation asks the judge, and the judge cannot be asked: ${reason}.`;
  assert.equal(policyRefusalSentence('judge_unavailable', reason), expected);
  assert.equal(policyAnswerSentence(422, { error: 'x', code: 'judge_unavailable', detail: reason }), expected);
  assert.equal(policyAnswerSentence(422, { error: 'x', code: 'judge_unavailable', detail: null }), refusalSentence('judge_unavailable'));
  assert.doesNotMatch(refusalSentence('judge_unavailable'), /configured/);
  assert.equal(policyRefusalSentence('incompatible', 'scenario_suite'), `${refusalSentence('incompatible')} ${refusalSentence('scenario_suite')}`);
  assert.equal(policyRefusalSentence('inline_queue_adapter', null), refusalSentence('inline_queue_adapter'));
});

test('the refusal named before Enable is one the first Enable would meet', () => {
  const ready = (refusal) => ({ refusal });
  assert.equal(enableRefusal(ready('inline_queue_adapter')), 'inline_queue_adapter');
  assert.equal(enableRefusal(ready('inline_queue_adapter'), { state: 'active' }), null);
  assert.equal(enableRefusal(ready('acknowledgement_required')), null);
  assert.equal(enableRefusal(ready('open_ingest_acknowledgement_required')), null);
  // Never saved: the API judged a cap of 0, the form sends its own.
  assert.equal(enableRefusal(ready('judge_call_cap_zero'), { policy: null, judgeCallCap: '100' }), null);
  assert.equal(enableRefusal(ready('judge_call_cap_zero'), { policy: null, judgeCallCap: '0' }), 'judge_call_cap_zero');
  assert.equal(enableRefusal(ready('judge_call_cap_zero'), { policy: { judge_call_cap: 0 }, judgeCallCap: '100' }), 'judge_call_cap_zero');
  assert.equal(enableRefusal(ready(null)), null);
  assert.equal(enableRefusal(undefined), null);
});

test('readiness warnings say what is true of the judge', () => {
  const keys = (readiness, options) => policyWarnings(readiness, options).map((line) => line.key);
  const noProvider = { needed: true, ready: false, provider: null, model: null, model_source: null, priced: false, credentials: null, reason: 'No provider has credentials for the judge' };
  assert.deepEqual(keys({ judge: noProvider }), ['judge_not_ready'], 'no model, so no price to miss');
  const unpriced = { needed: true, ready: true, provider: 'anthropic', model: null, model_source: 'provider_default', priced: false, credentials: null, reason: null };
  assert.deepEqual(keys({ judge: unpriced }), ['judge_unpriced']);
  const host = { ...unpriced, model: 'claude-haiku-4-5', priced: true, credentials: 'host' };
  const [single] = policyWarnings({ judge: host });
  assert.doesNotMatch(single.text, /account/);
  assert.match(single.text, /provider key in this dashboard's configuration/);
  const [multi] = policyWarnings({ judge: host }, { multiTenant: true });
  assert.match(multi.text, /host's provider credentials, not this account's/);
});

test('the report reads a grade fraction as the policy form takes it, and a ratio never as 0% or 100% unless it is', () => {
  assert.equal(fractionText('0.004'), '0.4%');
  assert.equal(fractionText('0.125'), '12.5%');
  assert.equal(fractionText('0.00001'), '0.001%');
  assert.equal(fractionText('1.0'), '100%');
  assert.equal(fractionText(null), '—');
  assert.equal(percentText(0.241), '24%');
  assert.equal(percentText(0.004), '0.4%');
  assert.equal(percentText(0.0004), '<0.1%');
  assert.equal(percentText(0), '0%');
  assert.equal(percentText(0.999), '99.9%');
  assert.equal(percentText(0.9999), '99.9%');
  assert.equal(percentText(1.0), '100%');
  assert.equal(percentText(null), '—');
  assert.equal(plural(1, 'result'), '1 result');
  assert.equal(plural(198, 'result'), '198 results');
});

test('a received time reads as its UTC minute, whatever offset the API wrote it with', () => {
  assert.equal(utcMinute('2026-12-03T10:14:07Z'), '2026-12-03 10:14');
  assert.equal(utcMinute('2026-12-02T21:00:00-06:00'), '2026-12-03 03:00');
  assert.equal(utcMinute(null), '—');
  assert.equal(utcMinute('not a time'), '—');
});

test('every time read from the API gives the same words whether written in UTC or with an offset', () => {
  const utc = '2026-12-10T08:15:00Z';
  const offset = '2026-12-10T02:15:00-06:00';
  assert.equal(utcMinute(utc), '2026-12-10 08:15');
  assert.equal(utcMinute(offset), utcMinute(utc));

  for (const cap_period of ['day', 'month']) {
    const at = (ends_at) => resetLine({ cap_period, period: { ends_at } });
    assert.equal(at(offset), at(utc), cap_period);
  }
  assert.equal(resetLine({ cap_period: 'day', period: { ends_at: utc } }), 'resets 08:15 UTC');
  assert.equal(resetLine({ cap_period: 'month', period: { ends_at: utc } }), 'resets 2026-12-10 08:15 UTC');

  // An offset that moves the instant to the next UTC day.
  const late = '2026-12-09T23:30:00-06:00';
  assert.equal(rangeBeforeHistory('2026-12-09', late), rangeBeforeHistory('2026-12-09', '2026-12-10T05:30:00Z'));
  assert.equal(historyLine(late), historyLine('2026-12-10T05:30:00Z'));

  // A result's criteria fill in its summary when both are of one grade,
  // however its completion time was written.
  const grade = { id: 41, status: 'complete', outcome: 'passed', score: 1, attempts: 1, evaluation: { version: 'v1' }, judge: { calls: 1 } };
  const criteria = [{ position: 0, key: 'correct', state: 'passed' }];
  const filled = withCriteria({ ...grade, completed_at: utc }, { ...grade, completed_at: offset, criteria, inputs: null });
  assert.deepEqual(filled.criteria, criteria);
});

test('the history notice shows only for a range that starts on a day before the oldest trace, and claims no deletion', () => {
  assert.equal(rangeBeforeHistory('2026-12-02', '2026-12-02T08:01:00Z'), false, "the range's own first day is not before");
  assert.equal(rangeBeforeHistory('2026-12-01', '2026-12-02T08:01:00Z'), true);
  assert.equal(rangeBeforeHistory('2026-12-03', '2026-12-02T08:01:00Z'), false);
  assert.equal(rangeBeforeHistory('2026-12-02', '2026-12-02T21:00:00-06:00'), true, 'compared by UTC day');
  assert.equal(rangeBeforeHistory('2026-12-01', null), false);
  assert.equal(rangeBeforeHistory('', '2026-12-02T08:01:00Z'), false);
  assert.equal(historyLine('2026-11-20T08:02:11Z'), 'The oldest trace kept is from 2026-11-20; results for any traces before then are not counted.');
  assert.doesNotMatch(historyLine('2026-11-20T08:02:11Z'), /deleted/);
});

test("an agent's action follows its name unless the name already ends in it", () => {
  assert.equal(agentActionSuffix('SupportAgent.reply', 'reply'), null);
  assert.equal(agentActionSuffix('Support', 'reply'), 'reply');
  assert.equal(agentActionSuffix('SupportAgent.title', 'reply'), 'reply');
  assert.equal(agentActionSuffix(null, 'reply'), 'reply');
  assert.equal(agentActionSuffix('SupportAgent.reply', null), null);
});
