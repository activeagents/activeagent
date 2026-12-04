import assert from 'node:assert/strict';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import test, { after, before } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

// The run views are .jsx, so this suite bundles them with esbuild and renders
// them to static markup. Effects do not run in a server render, so each view
// renders from its props alone and fetches nothing: a suite's scenarios come
// from `evaluation.scenarios` (the show payload carries them) and its run's
// results from `evaluation.latest_run.results`.

const root = fileURLToPath(new URL('..', import.meta.url));
// Under node_modules, so the bundle's react imports resolve to the dashboard's own install.
const bundlePath = fileURLToPath(new URL(`../node_modules/.cache/evaluation-run-order-${process.pid}.mjs`, import.meta.url));
const at = '2026-01-05T10:00:00Z';

let render;
let runBars;

// ThemeProvider reads the saved theme while it renders (and readDetailChoice
// the remembered detail level): the stub answers 'light' to every key, so a
// remembered level has to be validated before it counts.
const storageStub = (getItem = () => 'light') => ({ getItem, setItem() {}, removeItem() {} });

before(async () => {
  // dashboardPath reads the engine's mount path off window.
  Object.defineProperty(globalThis, 'localStorage', { value: storageStub(), configurable: true, writable: true });
  Object.defineProperty(globalThis, 'window', { value: {}, configurable: true, writable: true });

  const { outputFiles } = await build({
    stdin: {
      contents: `
        import React from 'react';
        import { renderToStaticMarkup } from 'react-dom/server';
        import { ThemeProvider } from './contexts/ThemeContext.jsx';
        import ScenarioSuitePanel from './components/dashboard/ScenarioSuitePanel.jsx';
        import EvaluationRunDetail from './components/dashboard/evaluations/EvaluationRunDetail.jsx';
        import RunTimeline from './components/dashboard/evaluations/RunTimeline.jsx';
        import AgentList from './components/dashboard/AgentList.jsx';
        import { runBars } from './components/dashboard/EvaluationRunPanels.jsx';

        const views = { ScenarioSuitePanel, EvaluationRunDetail, RunTimeline, AgentList };
        export const render = (name, props) =>
          renderToStaticMarkup(React.createElement(ThemeProvider, null, React.createElement(views[name], props)));
        export { runBars };
      `,
      resolveDir: root,
      loader: 'jsx',
    },
    bundle: true,
    write: false,
    format: 'esm',
    platform: 'node',
    packages: 'external',
    logLevel: 'error',
  });
  mkdirSync(dirname(bundlePath), { recursive: true });
  writeFileSync(bundlePath, outputFiles[0].text);
  ({ render, runBars } = await import(pathToFileURL(bundlePath).href));
});

after(() => rmSync(bundlePath, { force: true }));

// Asserts that every marker is in the markup, in the order given.
function assertInOrder(html, markers) {
  const found = markers.map((marker) => html.indexOf(marker));
  markers.forEach((marker, index) => assert.ok(found[index] >= 0, `${marker} is missing`));
  assert.deepEqual([...found].sort((a, b) => a - b), found, `the sections read ${markers.join(', then ')}`);
}

const count = (html, pattern) => (html.match(pattern) || []).length;
// The texts of the value pills inside each element carrying `testId`.
const pillsIn = (html, testId) => [...html.matchAll(new RegExp(`data-testid="${testId}"[^>]*>(.*?)</div>`, 'g'))]
  .map((match) => [...match[1].matchAll(/class="aa-pill"[^>]*>([^<]+)</g)].map((pill) => pill[1]));
// The markup between two markers (to the end when `to` is absent).
const between = (html, from, to) => {
  const start = html.indexOf(from);
  assert.ok(start >= 0, `${from} is missing`);
  const end = to ? html.indexOf(to, start) : -1;
  return end >= 0 ? html.slice(start, end) : html.slice(start);
};

const spec = { label: 'gpt-5-mini', provider: 'openai', model: 'gpt-5-mini' };
const scenarioA = { id: 1, key: 'a', prompt: 'Where is order 4821?', group: null, enabled: true, expectations: { tools: ['lookup_order'] } };
const scenarioB = { id: 2, key: 'b', prompt: 'Cancel my subscription', group: null, enabled: true, expectations: {} };
const result = (key, status, extra = {}) => ({
  id: key.charCodeAt(0), scenario_key: key, prompt: key === 'a' ? scenarioA.prompt : scenarioB.prompt, model: 'gpt-5-mini', provider: 'openai', status, ...extra,
});
const suite = (latestRun, extra = {}) => ({
  evaluation: { id: 1, name: 'Support suite', agent: { name: 'SupportAgent' }, scenario_groups: [], scenarios: [scenarioA, scenarioB], latest_run: latestRun, ...extra },
  modelProviders: null,
});

test('a finished suite opens one report with its findings, scenario list, and model diagnostics', () => {
  const run = {
    id: 7, status: 'complete', created_at: at, samples_evaluated: 2, samples_passed: 1,
    selection: { models: [spec] }, scores: {},
    results: [
      result('a', 'failed', { fault: 'expected_tool_not_called', score: 0.4, tool_calls: [], diagnosis: { summary: 'Answered from memory.' } }),
      result('b', 'passed', { score: 0.95, output: 'Cancelled.' }),
    ],
    fix_items: [{ kind: 'fault', fault: 'expected_tool_not_called', count: 1, scenario_keys: ['a'], models: ['gpt-5-mini'], recommendation: 'Call lookup_order.' }],
  };
  const html = render('ScenarioSuitePanel', suite(run));
  assert.equal(count(html, /data-testid="run-overview"/g), 1);
  assertInOrder(html, ['data-testid="overview-headline"', 'data-testid="overview-findings"', 'data-testid="overview-scenarios"', 'Model and judge diagnostics']);
  assert.match(html, /The agent skipped a tool it was expected to use/);
  assert.match(html, /Call lookup_order/);
  assert.match(html, /data-testid="fix-draft-pr"/);
  assert.match(html, />Draft PR</);
  assert.match(html, /Where is order 4821/);
  assert.doesNotMatch(html, /data-testid="scenario-matrix"/);
});

test('timeline shows run dates and releases and computes change only among matched replays', () => {
  const previous = { id: 9, status: 'complete', created_at: at, samples_passed: 6, samples_evaluated: 15, agent_version: { number: 3 } };
  const current = {
    id: 11, status: 'complete', created_at: at, samples_passed: 13, samples_evaluated: 20, agent_version: { number: 4 },
    comparison: { summary: { total: 20, matched: 10, current_passed: 8, previous_passed: 6, improved: 3, regressed: 1 } },
  };
  const props = { run: current, number: 4, latest: true, rows: [{ run: current, number: 4 }, { run: previous, number: 3 }] };
  const html = render('RunTimeline', props);
  assert.match(html, /Open previous run #3/);
  assert.match(html, /Run history/);
  assert.match(html, /Agent v3/);
  assert.match(html, /Agent v4/);
  assert.match(html, /Improved 20 percentage points/);
  assert.match(html, /3 newly passing · 1 newly failing/);
  assert.match(html, /10 of 20 replays/);
  const decrease = render('RunTimeline', { ...props, run: { ...current, comparison: { summary: { total: 20, matched: 5, current_passed: 0, previous_passed: 1, improved: 0, regressed: 1 } } } });
  assert.match(decrease, /Regressed 20 percentage points/);
  const none = render('RunTimeline', { ...props, run: { ...current, comparison: { summary: { total: 20, matched: 0 } } } });
  assert.match(none, /No comparable earlier results/);
});

test('timeline shows the run a change was measured against, and no single run when baselines differ', () => {
  const run = (id, passed, total, summary) => ({ id, status: 'complete', created_at: at, samples_passed: passed, samples_evaluated: total, comparison: summary && { summary } });
  const full = run(2, 12, 14);
  const partial = run(3, 2, 2);
  const failedRun = { ...run(4, 0, 0), status: 'failed' };
  const summary = { total: 14, matched: 13, current_passed: 12, previous_passed: 13, improved: 0, regressed: 1 };
  const rows = (current, number) => [{ run: current, number }, { run: failedRun, number: 4 }, { run: partial, number: 3 }, { run: full, number: 2 }];

  // A full run after a two-scenario rerun: twelve replays are measured
  // against run #2, so run #3's 2/2 is not shown as what it regressed from.
  const mixed = run(5, 13, 14, { ...summary, baselines: [{ run_id: 3, number: 3, replays: 2 }, { run_id: 2, number: 2, replays: 11 }] });
  const html = render('RunTimeline', { run: mixed, number: 5, latest: true, rows: rows(mixed, 5) });
  assert.doesNotMatch(html, /Open previous run/);
  assert.doesNotMatch(html, /2\/2 passed/);
  assert.match(html, /100% → 92% passed among matched replays/);
  assert.match(html, /13 of 14 replays matched[^<]*each scenario’s last completed run: #3 \(2 replays\), #2 \(11 replays\)/);

  // One baseline that is not the run before: the failed run #4 is skipped.
  const single = run(5, 13, 14, { ...summary, baselines: [{ run_id: 2, number: 2, replays: 13 }] });
  const one = render('RunTimeline', { run: single, number: 5, latest: true, rows: rows(single, 5) });
  assert.match(one, /Compared with/);
  assert.match(one, /Open previous run #2/);
  assert.match(one, /12\/14 passed/);
  assert.match(one, /matched[^<]*in run #2\./);
});

test('a finding says how many of its scenarios are newly failing', () => {
  const run = {
    id: 7, status: 'complete', created_at: at, samples_evaluated: 2, samples_passed: 0, selection: { models: [spec] }, scores: {},
    results: [
      result('a', 'failed', { fault: 'expected_tool_not_called', score: 0.4 }),
      result('b', 'failed', { fault: 'expected_tool_not_called', score: 0.4 }),
    ],
    fix_items: [{ kind: 'fault', fault: 'expected_tool_not_called', count: 2, scenario_keys: ['a', 'b'], models: ['gpt-5-mini'], recommendation: 'Call lookup_order.' }],
    comparison: { summary: { total: 2, matched: 2, current_passed: 0, previous_passed: 1, improved: 0, regressed: 1 },
      results: { ['a'.charCodeAt(0)]: { kind: 'regressed' }, ['b'.charCodeAt(0)]: { kind: 'unchanged', current_status: 'failed' } } },
  };
  assert.match(render('ScenarioSuitePanel', suite(run)), /2 scenarios · 1 newly failing →/);
});

test('an agent card says when its only evaluation results are stale, and how many suites it left out', () => {
  const agent = (stats) => ({ id: 1, name: 'Support', status: 'active', provider: 'openai', model: 'gpt-5-mini', updated_at: at, stats });
  const props = (stats) => ({ agents: [agent(stats)], meta: {}, onSelect() {}, onNew() {}, onBrowseTemplates() {}, onDuplicate() {}, onDelete() {} });
  const stale = render('AgentList', props({ eval_not_counted: 2, eval_not_counted_last_run_at: at }));
  assert.match(stale, /No results for the current version/);
  assert.match(stale, /2 suites not counted \(stale or archived\) · Last evaluated [A-Z][a-z]{2} \d+, 2026/);
  const mixed = render('AgentList', props({ eval_score: 0.5, eval_samples_passed: 1, eval_samples_evaluated: 2, eval_runs: 1, eval_last_run_at: at, eval_not_counted: 1 }));
  assert.match(mixed, /1 suite · Last evaluated [^<]* · 1 suite not counted \(stale or archived\)/);
  assert.match(render('AgentList', props({})), /No scored evaluations yet/);
});

test('a sampling run reads its scorecards, then the criteria, then what to fix', () => {
  const run = {
    id: 3,
    status: 'complete',
    created_at: at,
    completed_at: at,
    samples_evaluated: 4,
    samples_passed: 3,
    scores: { response_present: { score: 0.5, passed: 2, total: 4 } },
  };
  const html = render('EvaluationRunDetail', {
    evaluation: { id: 2, name: 'Sampled replies', agent: { id: 5, name: 'SupportAgent' }, criteria: [] },
    runs: [run],
    runId: 3,
  });

  assertInOrder(html, ['data-testid="model-scorecard"', 'data-testid="criteria-matrix"', 'data-testid="fix-item"']);
});

test('the overview labels partial judge costs without understating the cost of the evaluation', () => {
  const run = (judge) => ({
    id: 7, status: 'complete', created_at: at, completed_at: at, selection: { scenario_keys: ['a'], models: [spec] },
    scores: {}, usage: { replays: 1, priced: 1, cost: 0.01, judge },
    results: [result('a', 'passed', { cost: 0.01, score: 1, judge_usage: { calls: 1 } })],
  });
  const html = render('ScenarioSuitePanel', suite(run({ calls: 1, source: 'reported', cost: null })));
  assert.doesNotMatch(between(html, 'data-testid="overview-lede"', '</p>'), /\$/);
  assert.match(html, /Known run cost \$0\.0100/);
  assert.match(html, /Judge total unpriced/);
  const metered = render('ScenarioSuitePanel', suite(run({ calls: 1, source: 'meter', cost: 0.02, run: { cost: null } })));
  assert.match(between(metered, 'data-testid="overview-lede"', '</p>'), /~\$0\.0300/);
});

test('a run whose results have not landed reads as loading', () => {
  const html = render('ScenarioSuitePanel', suite({
    id: 7, status: 'complete', created_at: at, completed_at: at, samples_evaluated: 1, samples_passed: 1,
    selection: { scenario_keys: ['a'], models: [spec] }, scores: {},
  }));

  assert.match(html, /[Ll]oading[^<]*results/);
  assert.doesNotMatch(html, /every replay passed|data-testid="overview-findings"|data-testid="overview-rerun-failed"/);
});

test('a running run reads as a build in progress', () => {
  const html = render('ScenarioSuitePanel', suite({
    id: 8, status: 'running', created_at: at, selection: { scenario_keys: ['a', 'b'], models: [spec] }, scores: {},
    results: [result('a', 'passed', { score: 0.9, tool_calls: ['lookup_order'] }), result('b', 'pending')],
  }));

  assert.match(html, /data-step="passed"/);
  assert.match(html, /data-step="running"/);
  assert.equal(count(html, /data-current="true"/g), 1);
  assert.match(html, /data-scenario-key="b"[^>]*data-current="true"/);
  assert.match(between(html, 'data-testid="suite-follow"', '</button>'), /follow/);
  assert.doesNotMatch(html, /data-testid="overview-findings"/);
  const box = between(html, 'data-testid="scenario-matrix"', 'data-testid="criteria-footer"');
  assert.equal(count(box, /tabindex="0"/g), 1);
  assert.match(box, /data-scenario-key="b"[^>]*tabindex="0"/);
});

test('a run that failed before replaying hides the models and fixes', () => {
  const failed = {
    id: 9, status: 'failed', created_at: at, error_message: 'Provider refused: rate limited',
    selection: { scenario_keys: ['a'], models: [spec] }, results: [],
  };
  const html = render('ScenarioSuitePanel', suite(failed));

  assert.match(html, /Provider refused: rate limited/);
  assert.match(html, /Run again/);
  assert.doesNotMatch(html, /overview-findings|suite-models-panel|data-testid="overview-bar"/);
});

test('model bars count settled replays and distinguish a missing score from zero', () => {
  const scenarioC = { id: 3, key: 'c', prompt: 'Refund order 4821', group: null, enabled: true, expectations: {} };
  const catalog = [scenarioA, scenarioB, scenarioC];
  const barsFor = (run) => runBars(run, run.results || [], { agent: { name: 'SupportAgent' } }, catalog);
  const running = {
    id: 13, status: 'running', created_at: at, selection: { scenario_keys: ['a', 'b', 'c'], models: [spec] }, scores: {},
    results: [result('a', 'passed', { score: 0.9 }), result('b', 'failed', { score: 0.4, fault: 'expected_tool_not_called' }), result('c', 'pending')],
  };
  assert.deepEqual(barsFor(running), [{ label: 'gpt-5-mini', short: 'gpt-5-mini', passed: 1, failed: 1, total: 3 }]);

  // From the summary once the run is complete; nothing at all for a model a
  // failed run never reached.
  assert.deepEqual(
    barsFor({ id: 8, status: 'complete', scores: { _models: { 'gpt-5-mini': { scenarios: 3, passed: 2 } } } }),
    [{ label: 'gpt-5-mini', short: 'gpt-5-mini', passed: 2, failed: 1, total: 3 }],
  );
  assert.deepEqual(
    barsFor({ id: 9, status: 'failed', selection: { models: [spec] }, scores: {}, results: [] }),
    [{ label: 'gpt-5-mini', short: 'gpt-5-mini', passed: null, failed: null, total: null }],
  );
});

test("the run total closes the suite's spend line only; the sampling run page has its TOTAL tile", () => {
  const run = {
    id: 3, status: 'complete', created_at: at, completed_at: at, samples_evaluated: 4, samples_passed: 3,
    scores: { response_present: { score: 0.5, passed: 2, total: 4 } },
    usage: { samples: 4, cost: 0.44, judge: { calls: 24, cost: 0.12, by_kind: {} } },
  };
  const html = render('EvaluationRunDetail', {
    evaluation: { id: 2, name: 'Sampled replies', agent: { id: 5, name: 'SupportAgent' }, criteria: [] },
    runs: [run],
    runId: 3,
  });

  assert.equal(count(html, /data-testid="run-spend-total"/g), 1);
  const footer = between(html, 'data-testid="criteria-footer"');
  assert.match(footer, /judge ~\$0\.1200 · 24 calls</, 'the spend line ends with the judge');
  assert.doesNotMatch(footer, /total/, 'the strip above already shows it');
});

test('a partial run lists only scenarios it covered', () => {
  const install = { ...scenarioA, group: 'Install & setup' };
  const agents = { ...scenarioB, group: 'Agents' };
  const html = render('ScenarioSuitePanel', suite({
    id: 10, status: 'complete', created_at: at, completed_at: at, samples_evaluated: 1, samples_passed: 1,
    selection: { scenario_keys: ['a'], group: 'Install & setup', models: [spec] }, scores: {},
    results: [result('a', 'passed', { score: 0.95, tool_calls: ['lookup_order'] })],
  }, { scenarios: [install, agents] }));

  assert.match(html, /Where is order 4821/);
  assert.doesNotMatch(html, /Cancel my subscription/);
});

test('a suite with no runs lists its catalog', () => {
  const html = render('ScenarioSuitePanel', suite(undefined));

  assert.doesNotMatch(html, /suite-run-header/);
  assert.doesNotMatch(html, /data-testid="run-overview"/);
  assert.equal(count(html, /data-testid="scenario-row"/g), 2);
  assert.equal(count(html, /data-step="none"/g), 2);
  assert.match(html, /data-testid="scenario-step" title="not run yet"/);
  assert.doesNotMatch(between(html, 'data-testid="scenario-matrix"', 'data-testid="criteria-footer"'), /\d+\/\d+</, 'no model column, so no PassBar');
  assert.doesNotMatch(html, /suite-models-panel/);
  assert.doesNotMatch(html, /fix-list/);
  assert.match(html, /data-testid="criteria-footer"/);
});

test('the tools level restores the three-line cells', () => {
  const run = {
    id: 7, status: 'running', created_at: at, completed_at: at, samples_evaluated: 1, samples_passed: 1,
    selection: { scenario_keys: ['a'], models: [spec] }, scores: {},
    results: [result('a', 'passed', { score: 0.9, tool_calls: ['lookup_order'], cost: 0.0016, cost_source: 'reported' })],
  };
  const remembered = storageStub((key) => (key === 'aa.evaluations.detail' ? 'tools' : 'light'));
  Object.defineProperty(globalThis, 'localStorage', { value: remembered, configurable: true, writable: true });
  try {
    const tools = render('ScenarioSuitePanel', suite(run));
    assert.match(tools, /data-detail="tools"/);
    assert.match(tools, /scenario-cell-cost/);
  } finally {
    Object.defineProperty(globalThis, 'localStorage', { value: storageStub(), configurable: true, writable: true });
  }

  const steps = render('ScenarioSuitePanel', suite(run));
  assert.match(steps, /data-detail="steps"/);
  assert.doesNotMatch(steps, /scenario-cell-cost/);
});

test('a step shows each model\'s score alone; the tools level adds its time and tokens, and the box adds them up per group, per scenario and per model', () => {
  const specs = [spec, { label: 'claude-haiku-5-5', provider: 'anthropic', model: 'claude-haiku-5-5' }];
  const ticket = (key, prompt) => ({ id: key.charCodeAt(1), key, prompt, group: 'Tickets', enabled: true, expectations: {} });
  const scenarios = [ticket('t1', 'Which clients have overdue tickets?'), ticket('t2', 'What tickets are on my plate?')];
  const row = (id, key, model, provider, extra = {}) => ({
    id, scenario_key: key, group: 'Tickets', prompt: scenarios.find((s) => s.key === key).prompt, model, provider, status: 'passed', score: 0.9, tool_calls: [], ...extra,
  });
  const run = {
    id: 9, status: 'running', created_at: at, completed_at: at, samples_evaluated: 4, samples_passed: 3,
    selection: { scenario_keys: ['t1', 't2'], models: specs }, scores: {},
    usage: { replays: 4, cost: 0.02, judge: { calls: 4, cost: 0.01, by_kind: {} } },
    results: [
      row(1, 't1', 'gpt-5-mini', 'openai', { duration_ms: 5200, input_tokens: 1200, output_tokens: 340 }),
      row(2, 't1', 'claude-haiku-5-5', 'anthropic', { status: 'failed', fault: 'low_quality', score: 0.4, duration_ms: 2100, input_tokens: 900, output_tokens: 120 }),
      row(3, 't2', 'gpt-5-mini', 'openai', { duration_ms: 65000, input_tokens: 2000, output_tokens: 500 }),
      row(4, 't2', 'claude-haiku-5-5', 'anthropic', { status: 'pending', score: null }),
    ],
  };
  const html = render('ScenarioSuitePanel', suite(run, { scenarios }));

  const header = between(html, 'data-testid="scenario-matrix"', 'data-testid="scenario-group-row"');
  assert.match(header, /scenario-column-totals[^>]*>1m 10s · 3\.2K→840</, "the header adds up gpt-5-mini's answers over the run");
  assert.match(header, /scenario-column-totals[^>]*>2\.1s · 900→120</, 'a pending answer adds nothing to its model');

  const stepGroup = between(html, 'data-testid="scenario-group-row"', 'data-scenario-key="t1"');
  assert.match(stepGroup, /scenario-group-time[^>]*>1m 10s</, "the group's time is its scenarios' slowest answers added up");
  assert.doesNotMatch(stepGroup, /scenario-group-metrics|scenario-group-cost-tokens/, 'a step group row keeps to passes, cost and time');

  const step1 = between(html, 'data-scenario-key="t1"', 'data-scenario-key="t2"');
  assert.equal(count(step1, /scenario-cell-score/g), 2, 'a step shows one score pill per model');
  assert.doesNotMatch(step1, /scenario-cell-metrics|scenario-row-cost-tokens/, 'a step keeps its time and tokens for the tools level');
  assert.match(step1, /scenario-cell-score"[^>]*>\[\+\] 90%</);
  assert.match(step1, /title="[^"]*low quality · 2\.1s · 900→120[^"]*"/, "a step's tooltip carries the fault, time and tokens");
  assert.match(step1, /scenario-row-time[^>]*>5\.2s</, 'TIME stays the slowest answer');
  assert.match(between(html, 'data-scenario-key="t2"', 'data-testid="criteria-footer"'), /scenario-row-time[^>]*>1m 05s</);

  Object.defineProperty(globalThis, 'localStorage', { value: storageStub((key) => (key === 'aa.evaluations.detail' ? 'tools' : 'light')), configurable: true, writable: true });
  let tools;
  try {
    tools = render('ScenarioSuitePanel', suite(run, { scenarios }));
  } finally {
    Object.defineProperty(globalThis, 'localStorage', { value: storageStub(), configurable: true, writable: true });
  }
  const group = between(tools, 'data-testid="scenario-group-row"', 'data-scenario-key="t1"');
  assert.deepEqual(pillsIn(group, 'scenario-group-metrics'), [['1m 10s', '3.2K→840'], ['2.1s', '900→120']], "each model's group time and tokens are pills");
  assert.match(group, /scenario-group-cost-tokens[^>]*>4\.1K→960</, "the group's tokens sit under its cost");

  const t1 = between(tools, 'data-scenario-key="t1"', 'data-scenario-key="t2"');
  assert.deepEqual(pillsIn(t1, 'scenario-cell-metrics'), [['5.2s', '1.2K→340'], ['2.1s', '900→120']], 'a passed cell and a failed cell each carry time and token pills');
  assert.match(t1, /scenario-row-cost-tokens[^>]*>2\.1K→460</, "the scenario's tokens across the models sit under its cost");

  const t2 = between(tools, 'data-scenario-key="t2"', 'data-testid="criteria-footer"');
  assert.equal(count(t2, /scenario-cell-metrics/g), 1, 'a pending cell has no metrics line');
  assert.match(t2, /scenario-row-cost-tokens[^>]*>2\.0K→500</);
});
