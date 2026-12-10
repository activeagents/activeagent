import assert from 'node:assert/strict';
import test, { before, after, afterEach, mock } from 'node:test';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

// The trace panel that grades one saved trace with an evaluation, mounted
// under TraceDetail (both screens) and on its own, against a stubbed fetch.

const output = fileURLToPath(new URL(`../node_modules/.cache/trace-evaluations-${process.pid}.mjs`, import.meta.url));
let view, window, container, root;
let calls = [];
let respond = () => ({ status: 200, body: {} });

const DIGEST = '9f2c1a7b3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8';
const EXTERNAL_ID = '5f0c2b7d9e8a4c1b5f0c2b7d9e8a4c1b';

const captureOffItems = () => [
  { key: 'answer', state: 'absent', cause: 'capture_off', chars: null },
  { key: 'prompt', state: 'absent', chars: null },
  { key: 'instructions', state: 'absent', chars: null },
  { key: 'tool_calls', state: 'present', count: 1, names: ['lookup_order'], errors: 0 },
  { key: 'tool_arguments', state: 'absent', count: 1, captured: 0 },
  { key: 'tool_results', state: 'absent', count: 1, captured: 0 },
  { key: 'duration', state: 'present', ms: 812.4 },
  { key: 'output_tokens', state: 'present', tokens: 96 },
];

const indexBody = (overrides = {}, traceId = 7) => ({
  available: true,
  trace: { id: traceId, trace_id: EXTERNAL_ID, agent_action: 'reply', completed: true, manual_refusal: null },
  inputs: { capture: 'off', dashboard_run: false, items: captureOffItems(), fingerprint: 'c1d0' },
  evaluations: [
    {
      id: 3, name: 'Reply quality', version: DIGEST,
      judge: { needed: true, ready: true, provider: 'anthropic', model: 'claude-haiku-4-5', credentials: 'owner', reason: null },
      judge_calls: 0,
      criteria: [
        { key: 'calls_lookup_order', type: 'tool_called', expected: 'scorable', reason: null },
        { key: 'correct', type: 'llm_judge', expected: 'unscorable', reason: 'content_not_captured' },
      ],
    },
    {
      id: 4, name: 'Reply tone', version: `a${DIGEST.slice(1)}`,
      judge: { needed: true, ready: false, provider: null, model: null, credentials: null, reason: 'No provider key' },
      judge_calls: 0,
      criteria: [{ key: 'polite', type: 'llm_judge', expected: 'unscorable', reason: 'judge_unavailable' }],
    },
  ],
  incompatible: [{ id: 5, name: 'Checkout suite', refusal: 'scenario_suite' }],
  results: [],
  related: { scenario_results: [], calibration_disagreements: [] },
  permissions: { evaluate_trace: true },
  ...overrides,
});

const criteriaRows = () => [
  { position: 0, key: 'calls_lookup_order', type: 'tool_called', state: 'passed', score: 1.0, reason: null,
    detail: 'lookup_order was called 1 time, with no errors.', evidence: { tool: 'lookup_order', calls: 1 } },
  { position: 1, key: 'correct', type: 'llm_judge', state: 'unscorable', score: null, reason: 'content_not_captured',
    detail: "The trace was recorded without the answer's text, so the judge was not asked.", evidence: null },
];

// A result as GET api/trace_evaluations/:id answers it.
const resultBody = (overrides = {}) => ({
  id: 41, source: 'manual', status: 'complete', outcome: 'unscorable', score: 1.0,
  evaluation: { id: 3, name: 'Reply quality', version: DIGEST, current: true },
  trace: { id: 7, trace_id: EXTERNAL_ID, agent_action: 'reply', received_at: '2026-12-03T10:14:07Z', changed: false },
  agent: { id: 7, name: 'SupportAgent.reply' }, agent_version: { id: 7, number: 1 },
  policy_id: null, policy_state: null, policy: null,
  judge: { provider: null, model: null, calls: 0, unpriced_calls: 0, input_tokens: 0, output_tokens: 0, cost_usd: null },
  criteria: criteriaRows(), inputs: { capture: 'off', items: captureOffItems() },
  requested_by_id: 1, attempts: 1, retryable: false,
  created_at: '2026-12-03T10:14:09Z', completed_at: '2026-12-03T10:14:09Z',
  ...overrides,
});

// A result as the trace's index lists it: no criteria and no inputs.
const summary = (overrides = {}) => {
  const { criteria, inputs, ...rest } = resultBody(overrides);
  return rest;
};

// A result no job has claimed yet, as the 202 to Evaluate or Retry answers
// it: nothing read, nothing decided, and retryable, because no lease holds it.
const PENDING = { status: 'pending', outcome: null, score: null, attempts: 0, retryable: true, completed_at: null };
const pendingResult = (overrides = {}) => resultBody({ ...PENDING, criteria: [], inputs: null, ...overrides });
const pendingSummary = (overrides = {}) => summary({ ...PENDING, ...overrides });

before(async () => {
  ({ window } = new JSDOM('<!doctype html><body><div id="root"></div></body>', { url: 'http://localhost/dashboard' }));
  for (const key of ['window', 'document', 'navigator', 'localStorage', 'Event']) Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true });
  window.matchMedia = () => ({ matches: false, addEventListener() {}, removeEventListener() {} });
  globalThis.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
  window.ACTIVE_AGENT_DASHBOARD = { mountPath: '/dashboard' };
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url: String(url), method: init.method || 'GET', body: init.body });
    const answer = await respond(String(url), init);
    if (answer instanceof Error) throw answer;
    return { ok: answer.status >= 200 && answer.status < 300, status: answer.status, json: async () => answer.body };
  };
  const result = await build({ stdin: { contents: `
    import React, { act } from 'react';
    import { createRoot } from 'react-dom/client';
    import TraceDetail from './components/dashboard/TraceDetail.jsx';
    import TraceEvaluations from './components/dashboard/TraceEvaluations.jsx';
    import { GenerationRow } from './components/dashboard/InteractionsView.jsx';
    export { act };
    const KINDS = { detail: TraceDetail, panel: TraceEvaluations, generation: GenerationRow };
    export function createRootFor(node) { return createRoot(node); }
    export function render(root, kind, props) { root.render(React.createElement(KINDS[kind], props)); }
  `, resolveDir: fileURLToPath(new URL('..', import.meta.url)), loader: 'jsx' }, bundle: true, write: false, platform: 'node', format: 'esm', external: ['react', 'react-dom/client', 'recharts'], logLevel: 'error' });
  mkdirSync(dirname(output), { recursive: true }); writeFileSync(output, result.outputFiles[0].text);
  view = await import(pathToFileURL(output).href);
  container = window.document.getElementById('root');
});

after(async () => { rmSync(output, { force: true }); window.close(); });

afterEach(async () => {
  if (root) await view.act(async () => root.unmount());
  root = null;
  mock.timers.reset();
  calls = [];
  respond = () => ({ status: 200, body: {} });
});

const trace = (id = 7, extra = {}) => ({ id, trace_id: id === 7 ? EXTERNAL_ID : `trace-${id}-external`, spans: [], tokens: {}, duration_ms: 812, ...extra });
const mount = async (kind, props) => {
  await view.act(async () => {
    if (!root) root = view.createRootFor(container);
    view.render(root, kind, props);
  });
};
const button = (label) => [...container.querySelectorAll('button')].find((node) => node.textContent.trim() === label);
const settle = () => view.act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
const open = async () => { await view.act(async () => button('Evaluations').click()); await settle(); };
const requests = (fragment, method = 'GET') => calls.filter((call) => call.url.includes(fragment) && call.method === method);
const tick = async (ms) => { await view.act(async () => { mock.timers.tick(ms); }); await settle(); };
const indexFor = (body) => (url, init) => (url.endsWith('/evaluations') && (init.method || 'GET') === 'GET' ? { status: 200, body } : { status: 200, body: {} });

test('the Evaluations control is on both screens and fetches nothing until opened', async () => {
  respond = indexFor(indexBody());
  for (const compact of [false, true]) {
    await mount('detail', { trace: trace(7), darkMode: false, compact });
    await settle();
    assert.ok(button('Evaluations'), `compact ${compact}`);
    assert.equal(button('Evaluations').getAttribute('aria-expanded'), 'false');
    assert.equal(requests('/evaluations').length, 0, 'nothing is fetched before the panel opens');
    await open();
    assert.deepEqual(requests('/evaluations').map((call) => call.url), ['/api/traces/7/evaluations']);
    assert.equal(button('Evaluations').getAttribute('aria-expanded'), 'true');
    await view.act(async () => root.unmount());
    root = null;
    calls = [];
  }
});

test('a generation row shows only its own trace', async () => {
  const wanted = '12ab34cd56ef7890abcdef0123456789';
  const generation = { trace_id: wanted, tokens: { input: 10, output: 5 }, model: 'claude-haiku-4-5', duration_seconds: 0.8 };
  // The lookup read the id's leading digits as record 12: another trace.
  respond = (url) => (url === `/api/traces/${wanted}`
    ? { status: 200, body: { trace: { id: 12, trace_id: 'ffff0000aaaa1111ffff0000aaaa1111', spans: [], tokens: {} } } }
    : { status: 200, body: {} });
  await mount('generation', { generation, darkMode: false, maxMs: 1000, expanded: true, onToggle() {} });
  await settle();
  assert.equal(requests(`/api/traces/${wanted}`).length, 1);
  assert.equal(Boolean(button('Evaluations')), false);
  assert.doesNotMatch(container.textContent, /Conversation/, 'no trace detail');
  assert.match(container.textContent, /trace unavailable/);
  await view.act(async () => root.unmount());
  root = null;

  respond = (url) => (url === `/api/traces/${wanted}`
    ? { status: 200, body: { trace: { id: 31, trace_id: wanted, spans: [], tokens: {} } } }
    : { status: 200, body: {} });
  await mount('generation', { generation, darkMode: false, maxMs: 1000, expanded: true, onToggle() {} });
  await settle();
  assert.ok(button('Evaluations'));
  assert.match(container.textContent, /Conversation/, 'the trace detail renders');
  assert.doesNotMatch(container.textContent, /trace unavailable/);
});

test('the panel belongs to one trace', async () => {
  mock.timers.enable({ apis: ['setInterval'] });
  respond = (url) => {
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [pendingSummary()] }) };
    if (url === '/api/traces/9/evaluations') return { status: 200, body: indexBody({}, 9) };
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: pendingResult() } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.textContent, /Grading…/);
  await tick(3000);
  assert.equal(requests('/api/trace_evaluations/41').length, 1, 'the pending result is polled');

  await mount('panel', { trace: trace(9), darkMode: false });
  assert.equal(button('Evaluations').getAttribute('aria-expanded'), 'false', 'the panel closed');
  assert.doesNotMatch(container.textContent, /Grading…|Captured/, 'what was loaded is gone');
  calls = [];
  await tick(10000);
  assert.equal(requests('/api/trace_evaluations/41').length, 0, "no poll for trace 7's result");
  await open();
  assert.deepEqual(requests('/evaluations').map((call) => call.url), ['/api/traces/9/evaluations']);
  await tick(10000);
  assert.equal(requests('/api/trace_evaluations/41').length, 0);

  // Unmounting while a result is pending stops the polling too.
  await view.act(async () => root.unmount());
  root = null;
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.textContent, /Grading…/);
  await view.act(async () => root.unmount());
  root = null;
  calls = [];
  await tick(10000);
  assert.equal(calls.length, 0, 'no request after unmount');
});

test('loading, a failed load with Try again, and an install without the tables', async () => {
  let release;
  respond = () => new Promise((resolve) => { release = () => resolve({ status: 200, body: indexBody() }); });
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.textContent, /Loading evaluations…/);
  assert.equal(container.querySelector('[role="status"]').textContent, 'Loading evaluations…', 'the wait is announced');
  await view.act(async () => release());
  await settle();
  assert.doesNotMatch(container.textContent, /Loading evaluations…/);
  assert.match(container.textContent, /Captured/);
  await view.act(async () => root.unmount());
  root = null;
  calls = [];

  respond = () => new Error('network down');
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.querySelector('[role="alert"]').textContent, /Could not load this trace's evaluations\./);
  respond = indexFor(indexBody());
  await view.act(async () => button('Try again').click());
  await settle();
  assert.equal(requests('/api/traces/7/evaluations').length, 2, 'Try again fetches again');
  assert.match(container.textContent, /Captured/);
  await view.act(async () => root.unmount());
  root = null;

  respond = () => ({ status: 200, body: { available: false } });
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.textContent, /Trace evaluation is not set up on this dashboard yet\./);
});

test('what was captured is shown in words', async () => {
  respond = indexFor(indexBody());
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  const inputs = container.querySelector('[data-testid="trace-evaluation-inputs"]').textContent;
  assert.match(inputs, /Answer: not captured/);
  assert.match(inputs, /Tool calls: 1 \(lookup_order\)/);
  await view.act(async () => root.unmount());
  root = null;

  const dashboardItems = [
    { key: 'answer', state: 'absent', cause: 'not_stored_by_dashboard_runs', chars: null },
    { key: 'prompt', state: 'present', chars: 18, preview: true },
    { key: 'tool_calls', state: 'present', count: 0, names: [], errors: 0 },
  ];
  respond = indexFor(indexBody({ inputs: { capture: 'on', dashboard_run: true, items: dashboardItems } }));
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  const dashboard = container.querySelector('[data-testid="trace-evaluation-inputs"]').textContent;
  assert.match(dashboard, /Answer: not stored by dashboard runs/);
  assert.match(dashboard, /Dashboard runs store a preview of these/);
});

test('compatible evaluations are offered, the rest explained', async () => {
  const body = indexBody();
  body.evaluations[0].judge_calls = 1;
  respond = indexFor(body);
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  const options = [...container.querySelectorAll('select option')].map((node) => node.textContent);
  assert.deepEqual(options, ['Reply quality', 'Reply tone']);
  const criteria = container.querySelector('[data-testid="trace-evaluation-criteria"]').textContent;
  assert.match(criteria, /calls_lookup_order · will be scored/);
  assert.match(criteria, /correct · cannot be scored: the answer was not captured/);
  assert.match(criteria, /Asks anthropic claude-haiku-4-5 1 time/);
  const notOffered = container.querySelector('[data-testid="trace-evaluation-incompatible"]').textContent;
  assert.match(notOffered, /Not offered/);
  assert.match(notOffered, /Checkout suite: A scenario suite replays prompts; it does not grade a saved trace\./);

  await view.act(async () => {
    const select = container.querySelector('select');
    select.value = '4';
    select.dispatchEvent(new window.Event('change', { bubbles: true }));
  });
  assert.match(container.querySelector('[data-testid="trace-evaluation-criteria"]').textContent, /polite · cannot be scored: no judge is configured/);
  await view.act(async () => root.unmount());
  root = null;

  respond = indexFor(indexBody({ evaluations: [] }));
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.textContent, /No evaluation of this agent can grade one trace\./);
  assert.equal(container.querySelector('a').getAttribute('href'), '/dashboard/evaluations');
  assert.equal(Boolean(button('Evaluate')), false);
});

test('a tool_called criterion whose call bounds cannot hold says why, before grading and in its result', async () => {
  const body = indexBody({ results: [summary()] });
  body.evaluations[0].criteria[0] = { key: 'calls_lookup_order', type: 'tool_called', expected: 'unscorable', reason: 'invalid_config' };
  const detail = "The criterion's max_calls (0) is less than its min_calls (1), so no number of calls to lookup_order could pass it.";
  const rows = criteriaRows();
  rows[0] = { ...rows[0], state: 'unscorable', score: null, reason: 'invalid_config', detail };
  respond = (url) => {
    if (url === '/api/traces/7/evaluations') return { status: 200, body };
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: resultBody({ criteria: rows }) } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  const preview = container.querySelector('[data-testid="trace-evaluation-criteria"] li').textContent;
  assert.equal(preview, 'calls_lookup_order · cannot be scored: '
    + 'its min_calls or max_calls is not a whole number of 0 or more, or max_calls is below min_calls');

  await view.act(async () => button('Show criteria').click());
  await settle();
  const row = container.querySelector('[data-testid="trace-evaluation-criterion"][data-state="unscorable"]');
  assert.deepEqual([...row.querySelectorAll('td')].map((cell) => cell.textContent), ['calls_lookup_order', 'cannot be scored', '—', detail]);
  assert.doesNotMatch(container.textContent, /invalid_config/);
});

test('Evaluate grades exactly the chosen evaluation, and the result is polled until complete', async () => {
  mock.timers.enable({ apis: ['setInterval'] });
  let detail = pendingResult({ evaluation: { id: 4, name: 'Reply tone', version: DIGEST, current: true } });
  respond = (url, init) => {
    if (url === '/api/traces/7/evaluations' && init.method === 'POST') return { status: 202, body: { result: pendingResult({ evaluation: detail.evaluation }) } };
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody() };
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: detail } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => {
    const select = container.querySelector('select');
    select.value = '4';
    select.dispatchEvent(new window.Event('change', { bubbles: true }));
  });
  await view.act(async () => button('Evaluate').click());
  await settle();
  const posts = requests('/api/traces/7/evaluations', 'POST');
  assert.equal(posts.length, 1);
  assert.deepEqual(JSON.parse(posts[0].body), { evaluation_id: 4 });
  assert.match(container.textContent, /Grading…/);
  assert.equal(Boolean(button('Retry')), false, 'a result just queued offers no Retry, though no job holds it yet');

  detail = resultBody({
    evaluation: { id: 4, name: 'Reply tone', version: DIGEST, current: true },
    criteria: [...criteriaRows(), { position: 2, key: 'polite', type: 'llm_judge', state: 'judge_error', score: null, reason: 'judge_call_failed', detail: 'The judge call failed (Timeout).', evidence: { error_class: 'Timeout' } }],
    outcome: 'error',
  });
  await tick(3000);
  assert.doesNotMatch(container.textContent, /Grading…/);
  assert.equal(container.querySelector('[data-testid="trace-evaluation-outcome"]').textContent, 'Error');
  const card = container.querySelector('[data-testid="trace-evaluation-result"]').textContent;
  assert.match(card, new RegExp(`version ${DIGEST.slice(0, 12)}(?!${DIGEST[12]})`));
  const rows = [...container.querySelectorAll('[data-testid="trace-evaluation-criterion"]')];
  assert.equal(rows.length, 3);
  assert.match(rows[0].textContent, /calls_lookup_order.*passed.*1\.000.*lookup_order was called 1 time, with no errors\./);
  assert.match(rows[1].textContent, /correct.*cannot be scored.*—.*without the answer's text/);
  assert.match(rows[2].textContent, /\[!\] judge error/, 'a judge error is marked');
  calls = [];
  await tick(10000);
  assert.equal(requests('/api/trace_evaluations/41').length, 0, 'a complete result is not polled');
});

test('a grade that arrives later is announced where the card said it was being graded', async () => {
  mock.timers.enable({ apis: ['setInterval'] });
  let detail = pendingResult();
  respond = (url) => {
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [pendingSummary()] }) };
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: detail } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  const live = container.querySelector('[data-testid="trace-evaluation-result"] [aria-live="polite"]');
  assert.ok(live, 'the card has a live region');
  assert.equal(live.getAttribute('aria-atomic'), 'true');
  assert.equal(live.textContent, 'Grading…');

  detail = resultBody({ outcome: 'failed', score: 0.2 });
  await tick(3000);
  assert.equal(container.querySelector('[data-testid="trace-evaluation-result"] [aria-live="polite"]'), live, 'the region stays in place, so the change is announced');
  assert.equal(live.textContent, 'Failed');
});

const autoPolicy = { grade_fraction: '0.1', judge_call_cap: 100, cost_cap_usd: null, result_cap: 1000, cap_period: 'day', agent_action: null };

test('a result waiting on a paused policy says so, and offers no Retry', async () => {
  respond = indexFor(indexBody({ results: [pendingSummary({ source: 'auto', policy_id: 2, policy_state: 'paused', policy: autoPolicy })] }));
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.textContent, /Waiting: the policy is paused/);
  assert.doesNotMatch(container.textContent, /Grading…/);
  assert.equal(Boolean(button('Retry')), false, 'resuming the policy grades it; a retry would be refused');
});

test('an automatic result offers Retry only while its policy is active', async () => {
  for (const [policyState, offered] of [['active', true], ['paused', false], ['disabled', false], [null, false]]) {
    const result = summary({ source: 'auto', outcome: 'error', retryable: true, policy_id: policyState ? 2 : null, policy_state: policyState, policy: autoPolicy });
    respond = indexFor(indexBody({ results: [result] }));
    await mount('panel', { trace: trace(7), darkMode: false });
    await open();
    assert.equal(Boolean(button('Retry')), offered, `policy ${policyState}`);
    await view.act(async () => root.unmount());
    root = null;
  }
});

test('without the permission to grade, no result offers Retry or Grade again', async () => {
  respond = (url) => {
    if (url === '/api/traces/7/evaluations') {
      return { status: 200, body: indexBody({ permissions: { evaluate_trace: false }, results: [summary({ outcome: 'error', retryable: true })] }) };
    }
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: resultBody({ outcome: 'error', retryable: true, trace: { ...resultBody().trace, changed: true } }) } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.equal(Boolean(button('Retry')), false);
  assert.match(button('Evaluate').parentElement.textContent, /You do not have permission to grade traces\./);
  // Its detail knows the trace changed; Grade again is still not offered.
  await view.act(async () => button('Show criteria').click());
  await settle();
  assert.match(container.textContent, /The trace changed after this result/);
  assert.equal(Boolean(button('Grade again')), false);
  assert.equal(Boolean(button('Retry')), false);
});

test('scores read to the three places the API stores', async () => {
  const rows = [
    { position: 0, key: 'calls_lookup_order', type: 'tool_called', state: 'failed', score: 0.699, reason: null,
      detail: 'lookup_order was called 0 times.', evidence: { tool: 'lookup_order', calls: 0 } },
    { position: 1, key: 'correct', type: 'llm_judge', state: 'unscorable', score: null, reason: 'content_not_captured',
      detail: "The trace was recorded without the answer's text, so the judge was not asked.", evidence: null },
  ];
  respond = (url) => {
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [summary({ outcome: 'failed', score: 0.699 })] }) };
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: resultBody({ outcome: 'failed', score: 0.699, criteria: rows }) } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  const card = () => container.querySelector('[data-testid="trace-evaluation-result"]').textContent;
  assert.match(card(), /score 0\.699/);
  assert.doesNotMatch(card(), /0\.70(?!\d)/, 'a failed result never reads as the 0.70 pass mark');
  await view.act(async () => button('Show criteria').click());
  await settle();
  const failed = container.querySelector('[data-testid="trace-evaluation-criterion"][data-state="failed"]');
  assert.equal(failed.querySelectorAll('td')[2].textContent, '0.699');
});

test('a refused grade shows its sentence beside the button', async () => {
  let answer = { status: 402, body: { error: 'Plan limit reached', upgrade_required: true, message: 'Trace evaluation is not part of this plan.' } };
  respond = (url, init) => (init.method === 'POST' ? answer : { status: 200, body: indexBody() });
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => button('Evaluate').click());
  await settle();
  assert.match(button('Evaluate').parentElement.textContent, /Trace evaluation is not part of this plan\./);

  answer = { status: 422, body: { error: 'Trace still arriving', code: 'still_arriving' } };
  await view.act(async () => button('Evaluate').click());
  await settle();
  assert.match(button('Evaluate').parentElement.textContent, /This trace is still arriving; try again in a few minutes\./);
  await view.act(async () => root.unmount());
  root = null;

  respond = indexFor(indexBody({ permissions: { evaluate_trace: false } }));
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.equal(button('Evaluate').disabled, true);
  assert.match(button('Evaluate').parentElement.textContent, /You do not have permission to grade traces\./);
  await view.act(async () => root.unmount());
  root = null;

  const body = indexBody();
  body.trace.manual_refusal = 'awaiting_input';
  respond = indexFor(body);
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.equal(button('Evaluate').disabled, true);
  assert.match(button('Evaluate').parentElement.textContent, /This trace is waiting for input; grade it once its run finishes\./);
});

test('Retry asks again, a refused retry says why, and a changed trace can be graded again', async () => {
  let retryAnswer = { status: 409, body: { error: 'Not retryable', code: 'not_retryable' } };
  respond = (url, init) => {
    if (url === '/api/trace_evaluations/41/retry') return retryAnswer;
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [summary({ outcome: 'error', retryable: true })] }) };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => button('Retry').click());
  await settle();
  assert.equal(requests('/api/trace_evaluations/41/retry', 'POST').length, 1);
  assert.match(container.querySelector('[data-testid="trace-evaluation-result"]').textContent, /Nothing in this result can be graded again right now\./);
  await view.act(async () => root.unmount());
  root = null;
  calls = [];

  // The summary does not know whether the trace changed; its detail does.
  retryAnswer = { status: 202, body: { result: pendingResult() } };
  respond = (url, init) => {
    if (url === '/api/trace_evaluations/41/retry') return retryAnswer;
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: resultBody({ retryable: true, trace: { ...resultBody().trace, changed: true } }) } };
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [summary()] }) };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.equal(Boolean(button('Retry')), false);
  await view.act(async () => button('Show criteria').click());
  await settle();
  assert.match(container.textContent, /The trace changed after this result/);
  assert.equal(Boolean(button('Retry')), false);
  await view.act(async () => button('Grade again').click());
  await settle();
  assert.equal(requests('/api/trace_evaluations/41/retry', 'POST').length, 1);
  assert.match(container.textContent, /Grading…/);
});

test('a reopened panel grades the evaluation it shows when the earlier choice is no longer offered', async () => {
  let body = indexBody();
  respond = (url, init) => {
    if (url === '/api/traces/7/evaluations' && init.method === 'POST') return { status: 202, body: { result: pendingResult() } };
    if (url === '/api/traces/7/evaluations') return { status: 200, body };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => {
    const select = container.querySelector('select');
    select.value = '4';
    select.dispatchEvent(new window.Event('change', { bubbles: true }));
  });
  // Reply tone is archived; closing and reopening loads the list again.
  body = indexBody({ evaluations: [indexBody().evaluations[0]] });
  await view.act(async () => button('Evaluations').click());
  await open();
  assert.equal(requests('/api/traces/7/evaluations').length, 2);
  assert.equal(container.querySelector('select').value, '3');
  await view.act(async () => button('Evaluate').click());
  await settle();
  const posts = requests('/api/traces/7/evaluations', 'POST');
  assert.equal(posts.length, 1);
  assert.deepEqual(JSON.parse(posts[0].body), { evaluation_id: 3 });
});

test('a retry in flight sends one request however often Retry is pressed', async () => {
  let release;
  respond = (url) => {
    if (url === '/api/trace_evaluations/41/retry') return new Promise((resolve) => { release = () => resolve({ status: 202, body: { result: pendingResult() } }); });
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [summary({ outcome: 'error', retryable: true })] }) };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => button('Retry').click());
  assert.equal(button('Retry').disabled, true, 'the button waits for the answer');
  await view.act(async () => button('Retry').click());
  assert.equal(requests('/api/trace_evaluations/41/retry', 'POST').length, 1);
  await view.act(async () => release());
  await settle();
  assert.match(container.textContent, /Grading…/);
  assert.equal(container.querySelectorAll('[role="alert"]').length, 0, 'no refusal beside a result being graded');
});

test('a read sent before a Retry was answered does not put the old result back', async () => {
  mock.timers.enable({ apis: ['setInterval'] });
  let releaseDetail;
  let detailReads = 0;
  let graded = false;
  respond = (url, init) => {
    if (url === '/api/trace_evaluations/41/retry') return { status: 202, body: { result: pendingResult() } };
    if (url === '/api/trace_evaluations/41') {
      detailReads += 1;
      // Show criteria was pressed before Retry, and its answer is slow: it
      // carries the result as it was before the retry.
      if (detailReads === 1) {
        return new Promise((resolve) => { releaseDetail = () => resolve({ status: 200, body: { result: resultBody({ outcome: 'error', retryable: true }) } }); });
      }
      return { status: 200, body: { result: graded ? resultBody({ outcome: 'passed', score: 1.0 }) : pendingResult() } };
    }
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [summary({ outcome: 'error', retryable: true })] }) };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => button('Show criteria').click());
  await view.act(async () => button('Retry').click());
  await settle();
  assert.match(container.textContent, /Grading…/);

  await view.act(async () => releaseDetail());
  await settle();
  assert.match(container.textContent, /Grading…/, 'the late answer is older than the retry');
  assert.equal(Boolean(button('Retry')), false);

  graded = true;
  await tick(3000);
  assert.equal(detailReads, 2, 'the pending result is still polled');
  assert.equal(container.querySelector('[data-testid="trace-evaluation-outcome"]').textContent, 'Passed');
  await view.act(async () => root.unmount());
  root = null;
  mock.timers.reset();

  // The same holds for the list a reopened panel asks for while a retry is
  // in flight.
  let releaseRetry;
  let releaseList;
  let lists = 0;
  respond = (url) => {
    if (url === '/api/trace_evaluations/41/retry') return new Promise((resolve) => { releaseRetry = () => resolve({ status: 202, body: { result: pendingResult() } }); });
    if (url === '/api/traces/7/evaluations') {
      lists += 1;
      const body = indexBody({ results: [summary({ outcome: 'error', retryable: true })] });
      if (lists === 1) return { status: 200, body };
      return new Promise((resolve) => { releaseList = () => resolve({ status: 200, body }); });
    }
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => button('Retry').click());
  await view.act(async () => button('Evaluations').click());
  await view.act(async () => button('Evaluations').click());
  await view.act(async () => releaseRetry());
  await view.act(async () => releaseList());
  await settle();
  assert.equal(lists, 2);
  assert.match(container.textContent, /Grading…/, 'the list was asked for before the retry was answered');
});

test('an Evaluate answered after a newer grade was read does not put the older grade back', async () => {
  mock.timers.enable({ apis: ['setInterval'] });
  // Evaluate on an evaluation the trace already has a result for writes
  // nothing: it answers with the result as the server read it. That answer
  // is slow here, and arrives after a Retry was graded and polled.
  let releaseEvaluate;
  let graded = false;
  respond = (url, init = {}) => {
    const method = init.method || 'GET';
    if (url === '/api/traces/7/evaluations' && method === 'POST') {
      return new Promise((resolve) => { releaseEvaluate = () => resolve({ status: 200, body: { result: resultBody({ outcome: 'error', retryable: true }) } }); });
    }
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [summary({ outcome: 'error', retryable: true })] }) };
    if (url === '/api/trace_evaluations/41/retry') return { status: 202, body: { result: pendingResult() } };
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: graded ? resultBody({ outcome: 'passed', score: 1.0 }) : pendingResult() } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => button('Evaluate').click());
  await view.act(async () => button('Retry').click());
  await settle();
  graded = true;
  await tick(3000);
  assert.equal(container.querySelector('[data-testid="trace-evaluation-outcome"]').textContent, 'Passed');

  await view.act(async () => releaseEvaluate());
  await settle();
  assert.equal(container.querySelector('[data-testid="trace-evaluation-outcome"]').textContent, 'Passed', 'the Evaluate answer was read before the retry was graded');
  assert.equal(Boolean(button('Retry')), false);
});

test('a result Evaluate creates stays when a list read before it existed answers later', async () => {
  mock.timers.enable({ apis: ['setInterval'] });
  let releaseEvaluate;
  let releaseList;
  let lists = 0;
  let reads = 0;
  respond = (url, init = {}) => {
    const method = init.method || 'GET';
    if (url === '/api/traces/7/evaluations' && method === 'POST') {
      return new Promise((resolve) => { releaseEvaluate = () => resolve({ status: 202, body: { result: pendingResult({ id: 44 }) } }); });
    }
    if (url === '/api/traces/7/evaluations') {
      lists += 1;
      // The list was read before Evaluate saved its result.
      if (lists === 1) return { status: 200, body: indexBody() };
      return new Promise((resolve) => { releaseList = () => resolve({ status: 200, body: indexBody() }); });
    }
    if (url === '/api/trace_evaluations/44') { reads += 1; return { status: 200, body: { result: pendingResult({ id: 44 }) } }; }
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  await view.act(async () => button('Evaluate').click());
  await view.act(async () => button('Evaluations').click());
  await view.act(async () => button('Evaluations').click());
  await view.act(async () => releaseEvaluate());
  await view.act(async () => releaseList());
  await settle();
  assert.equal(lists, 2);
  assert.equal(container.querySelectorAll('[data-testid="trace-evaluation-result"]').length, 1, 'the created result is kept');
  assert.match(container.textContent, /Grading…/);
  await tick(3000);
  assert.equal(reads, 1, 'the created result is polled');
});

test('a result answered after the list was asked for keeps its place in the list', async () => {
  let releaseRetry;
  let releaseList;
  let lists = 0;
  const errored = (id, name) => summary({ id, outcome: 'error', retryable: true, evaluation: { id, name, version: DIGEST, current: true } });
  respond = (url) => {
    if (url === '/api/trace_evaluations/41/retry') {
      return new Promise((resolve) => { releaseRetry = () => resolve({ status: 202, body: { result: pendingResult({ evaluation: { id: 41, name: 'Reply quality', version: DIGEST, current: true } }) } }); });
    }
    if (url === '/api/traces/7/evaluations') {
      lists += 1;
      // Newest first, as the server lists them.
      const body = indexBody({ results: [errored(43, 'Title length'), errored(42, 'Reply tone'), errored(41, 'Reply quality')] });
      if (lists === 1) return { status: 200, body };
      return new Promise((resolve) => { releaseList = () => resolve({ status: 200, body }); });
    }
    return { status: 200, body: {} };
  };
  const names = () => [...container.querySelectorAll('[data-testid="trace-evaluation-result"]')].map((card) => card.querySelector('span').textContent);
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.deepEqual(names(), ['Title length', 'Reply tone', 'Reply quality']);
  const third = container.querySelectorAll('[data-testid="trace-evaluation-result"]')[2];
  await view.act(async () => [...third.querySelectorAll('button')].find((node) => node.textContent.trim() === 'Retry').click());
  await view.act(async () => button('Evaluations').click());
  await view.act(async () => button('Evaluations').click());
  await view.act(async () => releaseRetry());
  await view.act(async () => releaseList());
  await settle();
  assert.equal(lists, 2);
  assert.deepEqual(names(), ['Title length', 'Reply tone', 'Reply quality'], 'the retried result is not moved to the top');
  assert.match(container.querySelectorAll('[data-testid="trace-evaluation-result"]')[2].textContent, /Grading…/);
});

test('criteria asked for before the panel was reopened are shown, but never over a later grade', async () => {
  const shownRows = () => container.querySelectorAll('[data-testid="trace-evaluation-criterion"]').length;
  // Show criteria is pressed, the panel is closed and reopened, and the
  // criteria and the reopened panel's list answer in either order.
  const reopen = async ({ listed, detailFirst }) => {
    let releaseDetail;
    let releaseList;
    let lists = 0;
    respond = (url) => {
      if (url === '/api/trace_evaluations/41') {
        return new Promise((resolve) => { releaseDetail = () => resolve({ status: 200, body: { result: resultBody() } }); });
      }
      if (url === '/api/traces/7/evaluations') {
        lists += 1;
        if (lists === 1) return { status: 200, body: indexBody({ results: [summary()] }) };
        return new Promise((resolve) => { releaseList = () => resolve({ status: 200, body: indexBody({ results: [listed] }) }); });
      }
      return { status: 200, body: {} };
    };
    await mount('panel', { trace: trace(7), darkMode: false });
    await open();
    await view.act(async () => button('Show criteria').click());
    await view.act(async () => button('Evaluations').click());
    await view.act(async () => button('Evaluations').click());
    if (detailFirst) {
      await view.act(async () => releaseDetail());
      await settle();
      await view.act(async () => releaseList());
    } else {
      await view.act(async () => releaseList());
      await settle();
      await view.act(async () => releaseDetail());
    }
    await settle();
    assert.equal(lists, 2);
  };

  for (const detailFirst of [false, true]) {
    await reopen({ listed: summary(), detailFirst });
    assert.equal(shownRows(), 2, `the criteria are shown (${detailFirst ? 'criteria' : 'list'} answered first)`);
    assert.equal(Boolean(button('Show criteria')), false);
    await view.act(async () => root.unmount());
    root = null;
  }

  // The result was graded again meanwhile: the list holds the later grade,
  // and the earlier grade's criteria are not shown under it.
  const later = summary({ outcome: 'passed', completed_at: '2026-12-03T10:20:31Z', judge: { ...resultBody().judge, calls: 1 } });
  for (const detailFirst of [false, true]) {
    await reopen({ listed: later, detailFirst });
    assert.equal(container.querySelector('[data-testid="trace-evaluation-outcome"]').textContent, 'Passed');
    assert.equal(shownRows(), 0, `no criteria of the earlier grade (${detailFirst ? 'criteria' : 'list'} answered first)`);
    assert.ok(button('Show criteria'));
    await view.act(async () => root.unmount());
    root = null;
  }
});

test('a pending result that has gone away leaves the panel and is not polled again', async () => {
  mock.timers.enable({ apis: ['setInterval'] });
  respond = (url) => {
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [pendingSummary()] }) };
    if (url === '/api/trace_evaluations/41') return { status: 404, body: { error: 'Not found' } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.textContent, /Grading…/);
  await tick(3000);
  assert.equal(requests('/api/trace_evaluations/41').length, 1);
  assert.equal(container.querySelectorAll('[data-testid="trace-evaluation-result"]').length, 0);
  assert.doesNotMatch(container.textContent, /Grading…/);
  calls = [];
  await tick(10000);
  assert.equal(requests('/api/trace_evaluations/41').length, 0, 'the poll stopped');
});

test('a result graded against an older version of its evaluation says so', async () => {
  respond = indexFor(indexBody({ results: [summary({ evaluation: { id: 3, name: 'Reply quality', version: DIGEST, current: false } })] }));
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.querySelector('[data-testid="trace-evaluation-result"]').textContent, /older version/);
  assert.equal(Boolean(container.querySelector('[data-testid="trace-evaluation-older-version-help"]')), false, 'nothing to grade again');
  await view.act(async () => root.unmount());
  root = null;

  // A retry of an older version is always refused: Evaluate grades the
  // current version instead.
  const older = { evaluation: { id: 3, name: 'Reply quality', version: DIGEST, current: false }, outcome: 'error', retryable: true };
  respond = (url) => {
    if (url === '/api/traces/7/evaluations') return { status: 200, body: indexBody({ results: [summary(older)] }) };
    if (url === '/api/trace_evaluations/41') return { status: 200, body: { result: resultBody({ ...older, trace: { ...resultBody().trace, changed: true } }) } };
    return { status: 200, body: {} };
  };
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.equal(Boolean(button('Retry')), false);
  assert.match(container.querySelector('[data-testid="trace-evaluation-older-version-help"]').textContent, /press Evaluate: it grades the current version/);
  await view.act(async () => button('Show criteria').click());
  await settle();
  assert.equal(Boolean(button('Grade again')), false);
  assert.equal(Boolean(button('Retry')), false);
  await view.act(async () => root.unmount());
  root = null;

  respond = indexFor(indexBody({ results: [summary()] }));
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.doesNotMatch(container.querySelector('[data-testid="trace-evaluation-result"]').textContent, /older version/);
});

test('the other places a trace was judged are linked', async () => {
  respond = indexFor(indexBody({ related: {
    scenario_results: [{ id: 88, evaluation_id: 5, evaluation_name: 'Checkout suite', run_id: 14, scenario_key: 'refund_1', status: 'passed' }],
    calibration_disagreements: [{ evaluation_id: 3, evaluation_name: 'Reply quality' }],
  } }));
  await mount('panel', { trace: trace(7), darkMode: false });
  await open();
  assert.match(container.textContent, /Also evaluated by/);
  const links = [...container.querySelectorAll('a')].map((node) => node.getAttribute('href'));
  assert.deepEqual(links, ['/dashboard/evaluations/5/runs/14/results/88', '/dashboard/evaluations/3']);
});

for (const darkMode of [false, true]) {
  test(`renders in ${darkMode ? 'dark' : 'light'} mode`, async () => {
    respond = indexFor(indexBody({ results: [summary()] }));
    await mount('panel', { trace: trace(7), darkMode });
    await open();
    assert.match(container.textContent, /Captured/);
    assert.match(container.textContent, /Unscorable/);
  });
}
