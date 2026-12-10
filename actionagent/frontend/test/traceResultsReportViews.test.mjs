import assert from 'node:assert/strict';
import test, { before, after, afterEach } from 'node:test';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { defaultRange, reasonSentence, refusalSentence } from '../utils/traceEvaluations.mjs';

// The report of graded saved traces, on its own and where the evaluations
// page mounts it, against a stubbed fetch.

const output = fileURLToPath(new URL(`../node_modules/.cache/trace-results-report-${process.pid}.mjs`, import.meta.url));
let view, window, container, root;
let calls = [];
let respond = () => ({ status: 200, body: {} });

const DIGEST = '9f2c1a7b3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8';
const EXTERNAL_ID = '5f0c2b7d9e8a4c1b5f0c2b7d9e8a4c1b';

// A result as the report's rows list it: no criteria and no inputs.
const row = (overrides = {}) => ({
  id: 41, source: 'auto', status: 'complete', outcome: 'unscorable', score: 1.0,
  evaluation: { id: 3, name: 'Reply quality', version: DIGEST, current: true },
  trace: { id: 12, trace_id: EXTERNAL_ID, agent_action: 'reply', received_at: '2026-12-03T10:14:07Z', changed: null },
  agent: { id: 7, name: 'SupportAgent.reply' }, agent_version: { id: 9, number: 4 },
  policy_id: 2, policy_state: 'active', policy: null,
  judge: { provider: null, model: null, calls: 0, unpriced_calls: 0, input_tokens: 0, output_tokens: 0, cost_usd: null },
  requested_by_id: null, attempts: 1, retryable: false,
  created_at: '2026-12-03T10:14:09Z', completed_at: '2026-12-03T10:14:09Z',
  ...overrides,
});

const reportBody = (overrides = {}) => ({
  available: true, from: '2026-12-01', to: '2026-12-07', open_ingest: false,
  history_starts_at: '2000-01-01T00:00:00Z',
  sources: {
    manual: { total: 4, passed: 2, failed: 1, unscorable: 1, error: 0, pending: 0 },
    auto: { total: 194, passed: 150, failed: 20, unscorable: 22, error: 1, pending: 1 },
    scenario_replay: { total: 30, passed: 25, failed: 4, unscorable: 0, error: 1, pending: 0 },
  },
  not_included: { generation_sampling_runs: 2, imported_runs: 1 },
  criteria: [
    { evaluation_id: 3, key: 'correct', type: 'llm_judge', source: 'auto',
      passed: 140, failed: 18, unscorable: 34, judge_error: 1, not_applicable: 0,
      reasons: { content_not_captured: 30, budget_exhausted: 4, judge_call_failed: 1 } },
    { evaluation_id: 3, key: 'calls_lookup_order', type: 'tool_called', source: 'manual',
      passed: 3, failed: 1, unscorable: 0, judge_error: 0, not_applicable: 0, reasons: {} },
  ],
  judge: { calls: 159, unpriced_calls: 0, input_tokens: 81400, output_tokens: 1430, cost_usd: '0.0712' },
  coverage: [
    { policy_id: 2, evaluation_id: 3, state: 'active', grade_fraction: '0.25', skipped: false,
      candidates: 800, graded: 193, pending: 1, ratio: 0.241,
      excluded: { not_ok: 41, dashboard_service: 6 },
      window: { from: '2026-12-02T09:14:00Z', to: '2026-12-07T23:59:59Z' },
      denominator: 'Traces of SupportAgent.reply received since this policy was last enabled, with status OK, not run by the dashboard.' },
    // Never enabled: nothing is counted.
    { policy_id: 4, evaluation_id: 6, state: 'disabled', grade_fraction: '0.5', skipped: false,
      candidates: null, graded: null, pending: null, ratio: null, excluded: null,
      window: null, denominator: "This policy has never been enabled, so none of its agent's traces are counted." },
    // Past the policies whose coverage is computed.
    { policy_id: 8, evaluation_id: 9, state: 'active', grade_fraction: '1.0', skipped: true,
      candidates: null, graded: null, pending: null, ratio: null, excluded: null, window: null,
      denominator: "Not computed: coverage is computed for 20 policies at a time. Narrow the report to this policy's evaluation to see it." },
  ],
  versions: [{ evaluation_id: 3, version: DIGEST, results: 198, current: true, judge_models: ['claude-haiku-4-5'] }],
  rows: [
    row(),
    row({ id: 42, source: 'manual', outcome: 'passed', trace: { ...row().trace, id: 13, trace_id: 'aa11bb22cc33dd44aa11bb22cc33dd44' } }),
  ],
  page: 1, per_page: 50, total_rows: 2,
  ...overrides,
});

const emptyBody = () => reportBody({
  sources: {
    manual: { total: 0, passed: 0, failed: 0, unscorable: 0, error: 0, pending: 0 },
    auto: { total: 0, passed: 0, failed: 0, unscorable: 0, error: 0, pending: 0 },
    scenario_replay: { total: 0, passed: 0, failed: 0, unscorable: 0, error: 0, pending: 0 },
  },
  not_included: { generation_sampling_runs: 0, imported_runs: 0 },
  criteria: [], coverage: [], versions: [], rows: [], total_rows: 0,
  judge: { calls: 0, unpriced_calls: 0, input_tokens: 0, output_tokens: 0, cost_usd: null },
});

const detailBody = () => ({ result: { ...row(), criteria: [
  { position: 0, key: 'calls_lookup_order', type: 'tool_called', state: 'passed', score: 1.0, reason: null,
    detail: 'lookup_order was called 1 time, with no errors.', evidence: { tool: 'lookup_order', calls: 1 } },
  { position: 1, key: 'correct', type: 'llm_judge', state: 'unscorable', score: null, reason: 'content_not_captured',
    detail: "The trace was recorded without the answer's text, so the judge was not asked.", evidence: null },
] } });

before(async () => {
  ({ window } = new JSDOM('<!doctype html><body><div id="root"></div></body>', { url: 'http://localhost/dashboard/evaluations' }));
  for (const key of ['window', 'document', 'navigator', 'localStorage', 'Event', 'CustomEvent', 'CSS']) {
    if (window[key] !== undefined || key === 'window') Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true });
  }
  window.matchMedia = () => ({ matches: false, addEventListener() {}, removeEventListener() {} });
  window.HTMLElement.prototype.scrollIntoView = () => {};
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
    import TraceResultsReport from './components/dashboard/evaluations/TraceResultsReport.jsx';
    import EvaluationsView from './components/dashboard/EvaluationsView.jsx';
    import { ThemeProvider } from './contexts/ThemeContext.jsx';
    export { act };
    export function createRootFor(node) { return createRoot(node); }
    export function render(root, kind, props) {
      if (kind === 'page') root.render(React.createElement(ThemeProvider, null, React.createElement(EvaluationsView, props)));
      else root.render(React.createElement(TraceResultsReport, props));
    }
  `, resolveDir: fileURLToPath(new URL('..', import.meta.url)), loader: 'jsx' }, bundle: true, write: false, platform: 'node', format: 'esm', external: ['react', 'react-dom/client', 'recharts'], logLevel: 'error' });
  mkdirSync(dirname(output), { recursive: true }); writeFileSync(output, result.outputFiles[0].text);
  view = await import(pathToFileURL(output).href);
  container = window.document.getElementById('root');
});

after(async () => { rmSync(output, { force: true }); window.close(); });

afterEach(async () => {
  if (root) await view.act(async () => root.unmount());
  root = null;
  calls = [];
  respond = () => ({ status: 200, body: {} });
});

const mount = async (kind, props = {}) => {
  await view.act(async () => {
    if (!root) root = view.createRootFor(container);
    view.render(root, kind, props);
  });
};
const unmount = async () => { await view.act(async () => root.unmount()); root = null; calls = []; };
const settle = () => view.act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
const toggleButton = () => container.querySelector('[data-testid="trace-results-report"] > button');
const button = (label, scope = container) => [...scope.querySelectorAll('button')].find((node) => node.textContent.trim() === label);
const openReport = async (props = {}) => {
  await mount('report', props);
  await view.act(async () => toggleButton().click());
  await settle();
};
const reports = () => calls.filter((call) => call.url.startsWith('/api/trace_evaluations?') || call.url === '/api/trace_evaluations');
const params = (call) => Object.fromEntries(new URL(call.url, 'http://localhost').searchParams);
const field = (name) => container.querySelector(`[aria-label="${name}"]`);
const change = async (node, value) => {
  await view.act(async () => {
    if (node.tagName === 'INPUT') {
      Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set.call(node, value);
      node.dispatchEvent(new window.Event('input', { bubbles: true }));
    } else {
      node.value = value;
      node.dispatchEvent(new window.Event('change', { bubbles: true }));
    }
  });
  await settle();
};
// The report answers for the range it was asked for.
const reportFor = (body) => (url) => {
  if (!url.startsWith('/api/trace_evaluations?')) return { status: 200, body: {} };
  const { from, to } = Object.fromEntries(new URL(url, 'http://localhost').searchParams);
  return { status: 200, body: body.available === false ? body : { ...body, from, to } };
};

test('closed it fetches nothing; opened it asks for the last seven days, for the agent when one is given', async () => {
  respond = reportFor(reportBody());
  await mount('report', {});
  await settle();
  assert.equal(calls.length, 0, 'nothing is fetched before the report opens');
  assert.equal(toggleButton().getAttribute('aria-expanded'), 'false');
  await view.act(async () => toggleButton().click());
  await settle();
  assert.equal(reports().length, 1);
  const { from, to } = defaultRange();
  assert.deepEqual(params(reports()[0]), { from, to });
  await unmount();

  await openReport({ agentId: 7 });
  assert.equal(reports().length, 1);
  assert.deepEqual(params(reports()[0]), { from, to, agent_id: '7' });
});

test('loading, a failed load with Try again, an empty range and an install without the tables', async () => {
  let release;
  respond = () => new Promise((resolve) => { release = () => resolve({ status: 200, body: reportBody() }); });
  await openReport();
  assert.match(container.textContent, /Loading the trace grading report…/);
  await view.act(async () => release());
  await settle();
  assert.doesNotMatch(container.textContent, /Loading the trace grading report…/);
  assert.ok(container.querySelector('[data-testid="trace-report-sources"]'));
  await unmount();

  respond = () => new Error('network down');
  await openReport();
  assert.match(container.querySelector('[role="alert"]').textContent, /Could not load the trace grading report\./);
  respond = reportFor(reportBody());
  await view.act(async () => button('Try again').click());
  await settle();
  assert.equal(reports().length, 2, 'Try again fetches again');
  assert.ok(container.querySelector('[data-testid="trace-report-sources"]'));
  await unmount();

  respond = reportFor(emptyBody());
  await openReport();
  assert.equal(container.querySelector('[data-testid="trace-report-empty"]').textContent, 'No trace was graded in this range.');
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-sources"]')), false);
  assert.ok(field('From'), 'the range can still be changed');
  await unmount();

  respond = () => ({ status: 200, body: { available: false } });
  await openReport();
  assert.match(container.textContent, /Trace evaluation is not set up on this dashboard yet\./);
});

test('three sources with their counts', async () => {
  respond = reportFor(reportBody());
  await openReport();
  const table = container.querySelector('[data-testid="trace-report-sources"]');
  const cells = (source) => [...table.querySelector(`[data-source="${source}"]`).querySelectorAll('td')].map((node) => node.textContent);
  assert.deepEqual([...table.querySelectorAll('tbody tr')].map((node) => node.querySelector('td').textContent), ['Manual', 'Automatic', 'Scenario replay']);
  assert.deepEqual([...table.querySelectorAll('thead th')].map((node) => node.textContent), ['Source', 'Total', 'Passed', 'Failed', 'Unscorable', 'Error', 'Pending']);
  assert.deepEqual(cells('manual'), ['Manual', '4', '2', '1', '1', '0', '0']);
  assert.deepEqual(cells('auto'), ['Automatic', '194', '150', '20', '22', '1', '1']);
  assert.deepEqual(cells('scenario_replay'), ['Scenario replay', '30', '25', '4', '0', '1', '0']);
  assert.equal(container.querySelector('[data-testid="trace-report-not-included"]').textContent,
    'Not included: 2 runs of sampling evaluations and 1 imported run.');
});

test('coverage with its denominator', async () => {
  respond = reportFor(reportBody());
  await openReport();
  const [first, second, third] = [...container.querySelectorAll('[data-testid="trace-report-coverage"]')].map((node) => node.textContent);
  assert.match(first, /Reply quality/, 'named by the evaluation its rows carry');
  assert.match(first, /193 of 800 \(24%\)/);
  assert.match(first, /grading 25%/);
  assert.match(first, /Traces of SupportAgent\.reply received since this policy was last enabled, with status OK, not run by the dashboard\./);
  assert.match(first, /41 not OK, 6 dashboard runs/);
  assert.match(second, /coverage —/, 'a null ratio shows a dash');
  assert.doesNotMatch(second, /\(\d+%\)/);
  assert.match(second, /This policy has never been enabled/);
  assert.match(third, /not computed/);
  assert.match(third, /Narrow the report to this policy's evaluation to see it\./, 'the way to see it shows');
  assert.doesNotMatch(third, /graded|not OK/);
});

test('a grade fraction reads as precisely as the policy form takes it, and a small ratio never as 0%', async () => {
  const [first] = reportBody().coverage;
  respond = reportFor(reportBody({ coverage: [
    { ...first, grade_fraction: '0.004', candidates: 1000, graded: 4, ratio: 0.004 },
    { ...first, policy_id: 5, grade_fraction: '0.125' },
  ] }));
  await openReport();
  const [small, eighth] = [...container.querySelectorAll('[data-testid="trace-report-coverage"]')].map((node) => node.textContent);
  assert.match(small, /grading 0\.4%/);
  assert.match(small, /4 of 1,000 \(0\.4%\)/);
  assert.match(eighth, /grading 12\.5%/);
});

test('coverage, criteria and versions are named from the evaluations the page holds, whatever rows the page shows', async () => {
  const names = { 3: 'Reply quality', 6: 'Title length', 9: 'Shipping mentions' };
  respond = reportFor(reportBody({ rows: [], total_rows: 0 }));
  await openReport({ evaluationNames: names });
  const lines = [...container.querySelectorAll('[data-testid="trace-report-coverage"]')].map((node) => node.textContent);
  assert.match(lines[0], /^Reply quality/);
  assert.match(lines[1], /^Title length/, 'a policy never enabled, with no row');
  assert.match(lines[2], /^Shipping mentions/);
  const criterion = container.querySelector('[data-testid="trace-report-criterion"] td');
  assert.equal(criterion.textContent, 'Reply quality');
  assert.doesNotMatch(container.textContent, /Evaluation \d/);
  await unmount();

  // The empty range shows coverage with no rows at all.
  respond = reportFor({ ...emptyBody(), coverage: reportBody().coverage });
  await openReport({ evaluationNames: names });
  assert.match(container.querySelector('[data-testid="trace-report-coverage"]').textContent, /^Reply quality/);
  await unmount();

  // Without the page's list, a name comes from the rows, then the id.
  respond = reportFor(reportBody());
  await openReport();
  const fallback = [...container.querySelectorAll('[data-testid="trace-report-coverage"]')].map((node) => node.textContent);
  assert.match(fallback[0], /^Reply quality/);
  assert.match(fallback[1], /^Evaluation 6/);
});

test('a name the report sends with an entry is read before any other', async () => {
  const body = reportBody();
  const named = (entry) => ({ ...entry, evaluation_name: { 3: 'Reply accuracy', 6: 'Title length', 9: 'Shipping mentions' }[entry.evaluation_id] });
  respond = reportFor({ ...body, coverage: body.coverage.map(named), criteria: body.criteria.map(named), versions: body.versions.map(named) });
  // The page's list was read before evaluation 3 was renamed, and holds no other.
  await openReport({ evaluationNames: { 3: 'Reply quality' } });
  const lines = [...container.querySelectorAll('[data-testid="trace-report-coverage"]')].map((node) => node.textContent);
  assert.match(lines[0], /^Reply accuracy/);
  assert.match(lines[1], /^Title length/);
  assert.match(lines[2], /^Shipping mentions/);
  assert.equal(container.querySelector('[data-testid="trace-report-criterion"] td').textContent, 'Reply accuracy');
  assert.match(container.textContent, /Reply accuracy · version 9f2c1a7b3d4e \(current\)/);
  assert.doesNotMatch(container.textContent, /Evaluation \d/);
});

test('an entry whose evaluation is gone sends no name, and is named from the other sources', async () => {
  const body = reportBody();
  const unnamed = (entry) => ({ ...entry, evaluation_name: null });
  respond = reportFor({ ...body, coverage: body.coverage.map(unnamed), criteria: body.criteria.map(unnamed), versions: body.versions.map(unnamed) });
  await openReport({ evaluationNames: { 6: 'Title length' } });
  const lines = [...container.querySelectorAll('[data-testid="trace-report-coverage"]')].map((node) => node.textContent);
  assert.match(lines[0], /^Reply quality/, "named by the report's own rows");
  assert.match(lines[1], /^Title length/, "named by the page's list");
  assert.match(lines[2], /^Evaluation 9/, 'named by its id when nothing else names it');
  assert.equal(container.querySelector('[data-testid="trace-report-criterion"] td').textContent, 'Reply quality');
  assert.match(container.textContent, /Reply quality · version 9f2c1a7b3d4e \(current\)/);
  assert.doesNotMatch(container.textContent, /null/);
});

test('the range can be changed', async () => {
  respond = reportFor(reportBody());
  await openReport();
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-history"]')), false);
  const { to } = defaultRange();

  respond = reportFor(reportBody({ history_starts_at: '2026-11-20T08:02:11Z' }));
  await change(field('From'), '2026-11-19');
  assert.equal(reports().length, 2, 'one request for the change');
  assert.deepEqual(params(reports().at(-1)), { from: '2026-11-19', to });
  assert.equal(container.querySelector('[data-testid="trace-report-history"]').textContent,
    'The oldest trace kept is from 2026-11-20; results for any traces before then are not counted.');

  // A range that starts on the oldest trace's own day has nothing before it.
  await change(field('From'), '2026-11-20');
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-history"]')), false);

  // The API's own sentence says what is wrong with the range.
  respond = (url) => (url.startsWith('/api/trace_evaluations?')
    ? { status: 400, body: { error: 'The range is longer than 92 days.', code: 'invalid_range' } }
    : { status: 200, body: {} });
  await change(field('From'), '2025-01-01');
  assert.equal(reports().length, 4);
  assert.equal(container.querySelector('[role="alert"]').textContent, 'The range is longer than 92 days.');
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-sources"]')), false);

  // A cleared date sends no from; the API asks for one.
  respond = (url) => (url.startsWith('/api/trace_evaluations?')
    ? { status: 400, body: { error: 'Give from as a date, YYYY-MM-DD.', code: 'invalid_range' } }
    : { status: 200, body: {} });
  await change(field('From'), '');
  assert.equal(params(reports().at(-1)).from, undefined);
  assert.equal(container.querySelector('[role="alert"]').textContent, 'Give from as a date, YYYY-MM-DD.');

  // A 400 without a sentence falls back to the code's.
  respond = (url) => (url.startsWith('/api/trace_evaluations?')
    ? { status: 400, body: { code: 'invalid_range' } }
    : { status: 200, body: {} });
  await change(field('From'), '2025-01-01');
  assert.equal(container.querySelector('[role="alert"]').textContent, refusalSentence('invalid_range'));

  respond = reportFor(reportBody());
  await change(field('To'), '2025-01-31');
  assert.deepEqual(params(reports().at(-1)), { from: '2025-01-01', to: '2025-01-31' });
  assert.ok(container.querySelector('[data-testid="trace-report-sources"]'));
});

test('criteria and judge cost', async () => {
  respond = reportFor(reportBody());
  await openReport();
  const rows = [...container.querySelectorAll('[data-testid="trace-report-criterion"]')].map((node) => [...node.querySelectorAll('td')].map((cell) => cell.textContent));
  assert.equal(rows.length, 2, 'a row per criterion and source');
  assert.deepEqual(rows[0].slice(0, 8), ['Reply quality', 'correct · llm_judge', 'Automatic', '140', '18', '34', '1', '0']);
  assert.equal(rows[0][8], [
    `${reasonSentence('content_not_captured')}: 30`, `${reasonSentence('budget_exhausted')}: 4`, `${reasonSentence('judge_call_failed')}: 1`,
  ].join('; '));
  assert.deepEqual(rows[1].slice(0, 4), ['Reply quality', 'calls_lookup_order · tool_called', 'Manual', '3']);
  assert.equal(rows[1][8], '—');
  assert.equal(container.querySelector('[data-testid="trace-report-judge"]').textContent, 'Judge: 159 calls, $0.0712 (0 unpriced)');
});

test('a tool_called criterion whose call bounds cannot hold reads why it was not scored', async () => {
  const body = reportBody();
  body.criteria[1] = { ...body.criteria[1], passed: 0, failed: 0, unscorable: 4, reasons: { invalid_config: 4 } };
  respond = reportFor(body);
  await openReport();
  const cells = [...container.querySelectorAll('[data-testid="trace-report-criterion"]')[1].querySelectorAll('td')].map((cell) => cell.textContent);
  assert.equal(cells[8], `${reasonSentence('invalid_config')}: 4`);
  assert.notEqual(reasonSentence('invalid_config'), reasonSentence('no_such_reason'));
  assert.doesNotMatch(container.textContent, /invalid_config/);
});

test('a row opens its result and its trace', async () => {
  respond = (url) => {
    if (url.startsWith('/api/trace_evaluations?')) return { status: 200, body: reportBody() };
    if (url === '/api/trace_evaluations/41') return { status: 200, body: detailBody() };
    return { status: 404, body: {} };
  };
  await openReport();
  const resultRow = container.querySelector('[data-testid="trace-report-row"][data-result-id="41"]');
  const link = [...resultRow.querySelectorAll('a')].find((node) => node.textContent.includes('Open trace'));
  assert.equal(link.getAttribute('href'), `/dashboard/traces?trace=${EXTERNAL_ID}`);
  const otherRow = container.querySelector('[data-testid="trace-report-row"][data-result-id="42"]');
  assert.ok(otherRow.querySelector('a').getAttribute('href').endsWith('/traces?trace=aa11bb22cc33dd44aa11bb22cc33dd44'));
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-detail"]')), false);

  await view.act(async () => button('Details', resultRow).click());
  await settle();
  assert.deepEqual(calls.filter((call) => call.url === '/api/trace_evaluations/41').length, 1);
  const detail = container.querySelector('[data-testid="trace-report-detail"]');
  assert.equal(resultRow.nextElementSibling, detail, 'the criteria are under their row');
  assert.match(detail.textContent, /calls_lookup_order/);
  assert.match(detail.textContent, /lookup_order was called 1 time, with no errors\./);
  assert.match(detail.textContent, /cannot be scored/);

  // Pressed again it hides, and shows again without a second request.
  await view.act(async () => button('Details', resultRow).click());
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-detail"]')), false);
  await view.act(async () => button('Details', resultRow).click());
  await settle();
  assert.ok(container.querySelector('[data-testid="trace-report-detail"]'));
  assert.equal(calls.filter((call) => call.url === '/api/trace_evaluations/41').length, 1);

  // A result that cannot be read says so under its own row.
  await view.act(async () => button('Details', otherRow).click());
  await settle();
  assert.equal(otherRow.nextElementSibling.querySelector('[role="alert"]').textContent, 'Could not load this result.');
});

test('an empty range still shows the coverage and the runs left out', async () => {
  const coverage = [{ ...reportBody().coverage[0], graded: 0, pending: 0, ratio: 0 }];
  respond = reportFor({ ...emptyBody(), coverage, not_included: { generation_sampling_runs: 3, imported_runs: 0 } });
  await openReport();
  assert.equal(container.querySelector('[data-testid="trace-report-empty"]').textContent, 'No trace was graded in this range.');
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-sources"]')), false);
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-rows"]')), false);
  const line = container.querySelector('[data-testid="trace-report-coverage"]');
  assert.match(line.textContent, /0 of 800 \(0%\)/);
  assert.match(line.textContent, /Traces of SupportAgent\.reply received since this policy was last enabled/);
  assert.match(line.textContent, /41 not OK, 6 dashboard runs/);
  assert.equal(container.querySelector('[data-testid="trace-report-not-included"]').textContent,
    'Not included: 3 runs of sampling evaluations and 0 imported runs.');
  await unmount();

  // With nothing left out, the line stays away.
  respond = reportFor({ ...emptyBody(), coverage });
  await openReport();
  assert.ok(container.querySelector('[data-testid="trace-report-coverage"]'));
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-not-included"]')), false);
});

test('details fetched before the report reloads are fetched again', async () => {
  let status = 'pending';
  respond = (url) => {
    if (url.startsWith('/api/trace_evaluations?')) {
      return { status: 200, body: reportBody({ rows: [row(status === 'pending' ? { status: 'pending', outcome: null, score: null } : {})] }) };
    }
    if (url === '/api/trace_evaluations/41') {
      return { status: 200, body: status === 'pending' ? { result: { ...row({ status: 'pending', outcome: null, score: null }), criteria: [] } } : detailBody() };
    }
    return { status: 404, body: {} };
  };
  await openReport();
  const resultRow = () => container.querySelector('[data-testid="trace-report-row"][data-result-id="41"]');
  await view.act(async () => button('Details', resultRow()).click());
  await settle();
  assert.match(container.querySelector('[data-testid="trace-report-detail"]').textContent, /No criterion was graded yet\./);

  // Grading finishes; a filter change reloads the report.
  status = 'complete';
  await change(field('Outcome'), 'unscorable');
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-detail"]')), false, 'the old details are not kept open');
  await view.act(async () => button('Details', resultRow()).click());
  await settle();
  assert.equal(calls.filter((call) => call.url === '/api/trace_evaluations/41').length, 2, 'the next press fetches again');
  assert.match(container.querySelector('[data-testid="trace-report-detail"]').textContent, /lookup_order was called 1 time, with no errors\./);
});

test('details that answer after the report reloaded are dropped', async () => {
  let release;
  respond = (url) => {
    if (url.startsWith('/api/trace_evaluations?')) return { status: 200, body: reportBody() };
    if (url === '/api/trace_evaluations/41') return new Promise((resolve) => { release = () => resolve({ status: 200, body: detailBody() }); });
    return { status: 404, body: {} };
  };
  await openReport();
  const resultRow = () => container.querySelector('[data-testid="trace-report-row"][data-result-id="41"]');
  await view.act(async () => button('Details', resultRow()).click());
  await settle();
  await change(field('Source'), 'auto');
  await view.act(async () => release());
  await settle();
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-detail"]')), false);
  await view.act(async () => button('Details', resultRow()).click());
  await settle();
  assert.equal(calls.filter((call) => call.url === '/api/trace_evaluations/41').length, 2, 'the late answer was not kept as the cached details');
});

test('source, outcome and page narrow the rows', async () => {
  respond = reportFor(reportBody({ total_rows: 120 }));
  await openReport();
  await change(field('Source'), 'auto');
  assert.equal(params(reports().at(-1)).source, 'auto');
  await change(field('Outcome'), 'failed');
  assert.equal(params(reports().at(-1)).outcome, 'failed');
  assert.equal(params(reports().at(-1)).source, 'auto');
  assert.equal(params(reports().at(-1)).page, undefined);
  await view.act(async () => button('Next').click());
  await settle();
  assert.equal(params(reports().at(-1)).page, '2');
  assert.match(container.textContent, /Page 2 of 3/);
  assert.equal(reports().length, 4, 'one request per change');
});

test('a page past the last row says so rather than that nothing was graded, and leads back', async () => {
  respond = (url) => {
    if (!url.startsWith('/api/trace_evaluations?')) return { status: 200, body: {} };
    const page = Number(params({ url }).page || 1);
    // Results were deleted between the two pages, so the second is past the last row.
    return { status: 200, body: page === 1 ? reportBody({ total_rows: 55 }) : reportBody({ rows: [], page, total_rows: 2 }) };
  };
  await openReport();
  await view.act(async () => button('Next').click());
  await settle();
  assert.equal(params(reports().at(-1)).page, '2');
  assert.equal(container.querySelector('[data-testid="trace-report-no-rows"]').textContent, 'No result on this page.');
  assert.ok(container.querySelector('[data-testid="trace-report-sources"]'), 'the counts still show');
  assert.match(container.textContent, /Page 2; the last page is 1/);
  assert.doesNotMatch(container.textContent, /Page 2 of 1/);
  await view.act(async () => button('Previous').click());
  await settle();
  assert.equal(params(reports().at(-1)).page, undefined);
  assert.equal(container.querySelectorAll('[data-testid="trace-report-row"]').length, 2);
});

test('a filtered page past the last row, or one left after every result was deleted, also leads back', async () => {
  let deleted = false;
  respond = (url) => {
    if (!url.startsWith('/api/trace_evaluations?')) return { status: 200, body: {} };
    const page = Number(params({ url }).page || 1);
    if (page === 1) return { status: 200, body: reportBody({ total_rows: 55 }) };
    return { status: 200, body: deleted ? { ...emptyBody(), page, total_rows: 0 } : reportBody({ rows: [], page, total_rows: 2 }) };
  };
  await openReport();
  await change(field('Source'), 'manual');
  await view.act(async () => button('Next').click());
  await settle();
  assert.equal(params(reports().at(-1)).source, 'manual');
  assert.equal(params(reports().at(-1)).page, '2');
  assert.equal(container.querySelector('[data-testid="trace-report-no-rows"]').textContent, 'No result on this page.', 'the filters match results, on an earlier page');
  await view.act(async () => button('Previous').click());
  await settle();
  await change(field('Source'), '');

  // Every result and replay was deleted before Next was pressed.
  deleted = true;
  await view.act(async () => button('Next').click());
  await settle();
  assert.equal(params(reports().at(-1)).page, '2');
  assert.equal(Boolean(container.querySelector('[data-testid="trace-report-empty"]')), false);
  assert.equal(container.querySelector('[data-testid="trace-report-no-rows"]').textContent, 'No result on this page.');
  assert.ok(button('Previous'), 'the way back stays');
  assert.match(container.textContent, /Page 2; the last page is 1/);
});

test('the evaluations page shows the report once above the list, and the policy only on a sampling evaluation', async () => {
  const sampling = {
    id: 3, name: 'Reply quality', agent: { id: 7, name: 'SupportAgent' }, criteria: [{ key: 'calls_lookup_order', type: 'tool_called', config: { tool: 'lookup_order' } }],
    judge_kind: 'rules', scenario_suite: false, run_count: 0, latest_run: null, created_at: '2026-12-01T00:00:00Z',
  };
  const suite = {
    id: 5, name: 'Checkout suite', agent: { id: 7, name: 'SupportAgent' }, criteria: [], judge_kind: 'rules',
    scenario_suite: true, scenarios: [], run_count: 0, latest_run: null, created_at: '2026-12-01T00:00:00Z',
  };
  respond = (url) => {
    if (url.startsWith('/api/evaluations?') || url === '/api/evaluations') return { status: 200, body: { evaluations: [suite, sampling], model_providers: [] } };
    if (url === '/api/evaluations/3') return { status: 200, body: { evaluation: { ...sampling, runs: [], run_count: 0 } } };
    if (url === '/api/evaluations/5') return { status: 200, body: { evaluation: suite } };
    if (url.startsWith('/api/trace_evaluations?')) return { status: 200, body: reportBody({ rows: [], total_rows: 0 }) };
    return { status: 200, body: {} };
  };
  await mount('page', { embedded: true });
  await settle();
  await settle();
  const cards = () => [...container.querySelectorAll('[data-testid="evaluation-card"]')];
  assert.equal(cards().length, 2);
  // The suite opens by default; open the sampling evaluation too.
  const samplingCard = cards().find((node) => node.getAttribute('data-kind') === 'sampling');
  const suiteCard = cards().find((node) => node.getAttribute('data-kind') === 'suite');
  if (samplingCard.getAttribute('data-open') !== 'true') {
    await view.act(async () => samplingCard.querySelector('[role="button"]').click());
    await settle();
  }
  assert.equal(suiteCard.getAttribute('data-open'), 'true', 'the suite is open');
  assert.equal(samplingCard.getAttribute('data-open'), 'true', 'the sampling evaluation is open');

  const report = container.querySelectorAll('[data-testid="trace-results-report"]');
  assert.equal(report.length, 1, 'one report for the page');
  assert.ok(report[0].compareDocumentPosition(cards()[0]) & window.Node.DOCUMENT_POSITION_FOLLOWING, 'above the list');
  assert.equal(cards().some((card) => card.contains(report[0])), false, 'not inside an evaluation');
  assert.equal(samplingCard.querySelectorAll('[data-testid="trace-policy"]').length, 1, 'the sampling evaluation has its policy panel');
  assert.equal(Boolean(suiteCard.querySelector('[data-testid="trace-policy"]')), false, 'a suite has none');
  assert.equal(reports().length, 0, 'the report loads nothing until opened');
  assert.equal(calls.some((call) => call.url.includes('/trace_policy')), false, 'the policy loads nothing until opened');

  // Opened, the report names a policy's evaluation from the page's list, with no row to take it from.
  await view.act(async () => report[0].querySelector(':scope > button').click());
  await settle();
  assert.equal(reports().length, 1);
  assert.match(report[0].querySelector('[data-testid="trace-report-coverage"]').textContent, /^Reply quality/);
});

test('a criterion whose type changed in the range is two told-apart rows, and a version with one result says so', async () => {
  const errors = [];
  const original = console.error;
  console.error = (...args) => { errors.push(args.join(' ')); };
  try {
    const base = { evaluation_id: 3, key: 'answers', source: 'auto', passed: 1, failed: 0, unscorable: 0, judge_error: 0, not_applicable: 0, reasons: {} };
    respond = reportFor(reportBody({
      criteria: [{ ...base, type: 'response_present' }, { ...base, type: 'contains' }],
      versions: [
        { evaluation_id: 3, version: DIGEST, results: 1, current: true, judge_models: [] },
        { evaluation_id: 3, version: DIGEST.replace('9f', '0a'), results: 3, current: false, judge_models: [] },
      ],
    }));
    await openReport();
  } finally {
    console.error = original;
  }
  const keys = [...container.querySelectorAll('[data-testid="trace-report-criterion"]')].map((node) => node.querySelectorAll('td')[1].textContent);
  assert.deepEqual(keys, ['answers · response_present', 'answers · contains']);
  assert.equal(errors.filter((line) => /same key/.test(line)).length, 0, 'no duplicate React key');
  assert.match(container.textContent, /· 1 result(?!s)/);
  assert.match(container.textContent, /· 3 results/);
});

test('a row reads its received time in UTC and does not repeat an action its agent is named for', async () => {
  respond = reportFor(reportBody({ rows: [
    row({ trace: { ...row().trace, received_at: '2026-12-02T21:00:00-06:00' } }),
    row({ id: 43, agent: { id: 8, name: 'Support' }, trace: { ...row().trace, id: 14, received_at: null } }),
  ] }));
  await openReport();
  const cells = (id) => [...container.querySelector(`[data-testid="trace-report-row"][data-result-id="${id}"]`).querySelectorAll('td')].map((node) => node.textContent);
  assert.equal(cells(41)[0], '2026-12-03 03:00');
  assert.equal(cells(41)[2], 'SupportAgent.reply');
  assert.equal(cells(43)[0], '—');
  assert.equal(cells(43)[2], 'Support · reply');
});

test('a range that holds only scenario replays says why no row is listed, and blames filters only when one is set', async () => {
  const zero = { total: 0, passed: 0, failed: 0, unscorable: 0, error: 0, pending: 0 };
  respond = reportFor(reportBody({
    sources: { manual: zero, auto: zero, scenario_replay: { total: 5, passed: 2, failed: 1, unscorable: 0, error: 1, pending: 1 } },
    criteria: [], coverage: [], versions: [], rows: [], total_rows: 0,
  }));
  await openReport();
  assert.ok(container.querySelector('[data-testid="trace-report-sources"]'), 'the replays are counted');
  assert.equal(container.querySelector('[data-testid="trace-report-no-rows"]').textContent,
    'No saved trace was graded in this range; scenario replays are counted above but not listed.');
  await change(field('Outcome'), 'failed');
  assert.equal(container.querySelector('[data-testid="trace-report-no-rows"]').textContent, 'No result matches these filters.');
});
