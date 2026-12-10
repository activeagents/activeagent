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
  answerSentence,
  causeSentence,
  criterionPreview,
  defaultRange,
  inputLine,
  outcomeTone,
  reasonSentence,
  refusalSentence,
  reportQuery,
  shortVersion,
  tracePath,
  traceAnswers,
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
  'judge_call_failed', 'judge_response_unusable',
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

test('each of the seventeen reasons has its own sentence, and an unknown one a generic sentence', () => {
  assert.equal(REASONS.length, 17);
  assert.deepEqual([...REASON_CODES].sort(), [...REASONS].sort());
  const generic = reasonSentence('no_such_reason');
  assert.ok(generic.length > 0);
  const sentences = REASONS.map((code) => reasonSentence(code));
  sentences.forEach((sentence, index) => {
    assert.ok(sentence.length > 0, REASONS[index]);
    assert.notEqual(sentence, generic, REASONS[index]);
  });
  assert.equal(new Set(sentences).size, 17, 'no two reasons read the same');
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
