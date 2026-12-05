import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import {
  answerStats, averageAnswerCost, findings, overviewHeadline, overviewLede, passNeedsText, verdictPill,
} from '../utils/runOverview.mjs';

// The words of a scenario run's Overview: the headline, the paragraph under
// it, what a pass needs, each verdict and its reason, and the findings.

const complete = { status: 'complete' };
const bar = (short, passed, total = 8) => ({ label: short, short, passed, total });

test('the headline names the result in one sentence', () => {
  assert.equal(overviewHeadline({}), 'No runs yet');
  assert.equal(overviewHeadline({ run: complete, bars: [bar('a', 6)] }), '6 of 8 replays passed (75%)');
  assert.equal(overviewHeadline({ run: complete, bars: [bar('a', 8)] }), '8 of 8 replays passed (100%)');
  assert.equal(overviewHeadline({ run: complete, bars: [bar('a', 5), bar('b', 6)] }), '11 of 16 replays passed (69%)');
  assert.equal(overviewHeadline({ run: complete, bars: [bar('a', 6), bar('b', 6)] }), '12 of 16 replays passed (75%)');
  assert.equal(overviewHeadline({ run: complete, bars: [bar('a', 6), bar('b', 6), bar('c', 2)] }), '14 of 24 replays passed (58%)');
  assert.equal(overviewHeadline({ run: complete, bars: [bar('a', 1, 1), bar('b', 1, 1), bar('c', 1, 1)] }), '3 of 3 replays passed (100%)');
  assert.equal(overviewHeadline({ run: complete, bars: [bar('a', 2, 3), bar('b', 1, 1)] }), '3 of 4 replays passed (75%)');
  assert.equal(overviewHeadline({ run: complete, bars: [], totals: { passed: 0, total: 0 } }), 'Nothing was scored');
  assert.equal(overviewHeadline({ run: { status: 'running' }, settled: 3, expected: 16 }), 'Running — 3 of 16 replays in');
  assert.equal(overviewHeadline({ run: { status: 'failed' } }), 'This run stopped before it finished');
});

test('the paragraph says what ran, how long it took, what it cost and how it moved', () => {
  assert.equal(
    overviewLede({
      run: complete, runNumber: 2, agentName: 'Support', scenarioCount: 8, modelCount: 2, judgedBy: 'rules',
      duration: '3m 10s', cost: '~$0.02', delta: { text: '+2 passed vs #1' },
    }),
    "Run #2 replayed 8 scenarios through @Support against 2 models, scored by each scenario's own rules. It took 3m 10s and cost ~$0.02. +2 passed vs #1.",
  );
  assert.equal(
    overviewLede({ run: complete, agentName: 'Support', scenarioCount: 1, modelCount: 1, judgedBy: 'gpt-5-mini', delta: { text: 'first run' } }),
    'This run replayed 1 scenario through @Support, judged by gpt-5-mini.',
  );
  assert.match(overviewLede({ run: { status: 'running' }, runNumber: 3, scenarioCount: 2 }), /^Run #3 is replaying 2 scenarios/);
});

test('what a pass needs reads as a sentence', () => {
  assert.equal(passNeedsText({ expectations: { tools: ['lookup_order'] } }), 'A call to lookup_order');
  assert.equal(passNeedsText({ expectations: { tools: ['a', 'b', 'c'] } }), 'A call to a, b or c');
  assert.equal(passNeedsText({ expectations: { tools: ['a'], contains: ['5521'] } }), 'A call to a and a reply that mentions 5521');
  assert.equal(
    passNeedsText({ expectations: { tools: ['a'], contains: ['x', 'y'], not_contains: ['z'] } }),
    'A call to a, a reply that mentions x and y, and no mention of z',
  );
  assert.equal(passNeedsText({ expectations: { not_contains: 'sunny' } }), 'No mention of sunny');
  assert.equal(passNeedsText({}), 'A reply that scores 70% or more');
});

test('a verdict is a pass with its score, or the fault in two or three words', () => {
  assert.deepEqual(verdictPill({ status: 'passed', score: 0.97 }), { tone: 'success', text: 'pass 97%', title: 'Passed' });
  assert.equal(verdictPill({ status: 'failed', fault: 'low_quality', score: 0.55 }).text, 'low quality 55%');
  assert.equal(verdictPill({ status: 'failed', fault: 'expected_tool_not_called', score: 0.4 }).text, 'skipped a tool');
  assert.equal(verdictPill({ status: 'failed', fault: 'something_new' }).text, 'something new');
  assert.equal(verdictPill({ status: 'failed', score: 0.2 }).text, 'failed 20%');
  assert.deepEqual([verdictPill({ status: 'errored' }).text, verdictPill({ status: 'errored' }).tone], ['error', 'warning']);
  assert.equal(verdictPill(null).text, '—');
  assert.equal(verdictPill({ status: 'pending' }, { running: true }).text, 'waiting');
});

test('findings put the most frequent fault first, with what happened, the fix and where', () => {
  const results = [
    { scenario_key: 's1', model: 'a', fault: 'tool_error', diagnosis: { summary: 'Tool x failed.' } },
    { scenario_key: 's2', model: 'a', fault: 'missing_capability', diagnosis: { summary: 'Declined.' } },
    { scenario_key: 's2', model: 'b', fault: 'missing_capability', diagnosis: { summary: 'Declined.' } },
  ];
  const found = findings([
    { kind: 'fault', fault: 'tool_error', count: 1, scenario_keys: ['s1'], models: ['a'], recommendation: 'Fix x.' },
    { kind: 'fault', fault: 'missing_capability', count: 2, scenario_keys: ['s2'], models: [], recommendation: 'Add a tool.' },
    { kind: 'instruction', fault: 'instruction change', count: 1, scenario_keys: ['s1'], models: ['a'], recommendation: 'Clarify.', quote: 'Ask first.' },
  ], results, ['a', 'b']);

  assert.deepEqual(found.map((f) => f.title), [
    'The agent has no way to do what was asked', 'A tool returned an error', 'The judge suggests changing the instructions',
  ]);
  assert.equal(found[0].item.fault, 'missing_capability');
  const { item, ...display } = found[0];
  assert.deepEqual(display, {
    id: 'missing_capability-1', tone: 'error', title: 'The agent has no way to do what was asked', happened: 'Declined.', fix: 'Add a tool.',
    count: 2, scope: '1 scenario · both models', scenarioKeys: ['s2'],
  });
  assert.equal(found[1].scope, '1 scenario · a');
  assert.equal(found[2].happened, '“Ask first.”');
  assert.deepEqual(findings(null), []);
});

// The same cases hold lib/active_agent/evals/overview.rb, the copy the HTML
// and Markdown reports are written from (test/evals/overview_test.rb).
const words = JSON.parse(readFileSync(new URL('./fixtures/run-overview-words.json', import.meta.url), 'utf8'));

test('the shared fixture: headlines', () => {
  words.headlines.forEach(({ text, status, ...rest }) => assert.equal(overviewHeadline({ run: { status }, ...rest }), text));
});

test('the shared fixture: paragraphs', () => {
  words.ledes.forEach(({ text, status, delta, ...rest }) => (
    assert.equal(overviewLede({ run: { status }, delta: delta ? { text: delta } : null, ...rest }), text)
  ));
});

test('the shared fixture: what a pass needs', () => {
  words.needs.forEach(({ text, expectations, threshold }) => (
    assert.equal(passNeedsText({ expectations }, threshold == null ? undefined : { threshold }), text)
  ));
});

test('the shared fixture: verdicts', () => {
  words.pills.forEach(({ result, running = false, ...pill }) => assert.deepEqual(verdictPill(result, { running }), pill));
});

test('the shared fixture: findings', () => {
  const { columns, results, fix_items: fixItems, expected } = words.findings;
  const found = findings(fixItems, results.map(({ summary, ...result }) => ({ ...result, diagnosis: { summary } })), columns);
  assert.deepEqual(found.map(({ title, happened, fix, scope, tone }) => ({ title, happened, fix, scope, tone })), expected);
});

test('per-answer quality and cost include settled trials, distinguish free and unpriced, and exclude judge overhead', () => {
  const results = [
    { status: 'passed', cost: '0.03', cost_source: 'estimated', judge_usage: { cost: 2 } },
    { status: 'errored', cost: 0, cost_source: 'no_usage' },
    { status: 'failed', cost: null },
    { status: 'pending', cost: 100 },
  ];
  const stats = answerStats(results);
  assert.deepEqual(stats, { total: 3, passed: 1, priced: 2, average: 0.015, estimated: true });
  assert.equal(averageAnswerCost(stats), '~$0.0150 (2/3 priced)');
  assert.equal(averageAnswerCost(answerStats([results[1]])), '$0.00');
  assert.equal(averageAnswerCost(answerStats([results[2]])), 'Price unavailable');
  assert.equal(averageAnswerCost(answerStats([results[3]])), '—');
});
