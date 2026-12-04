import assert from 'node:assert/strict';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import test, { after, before } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

// The "copy link" affordances on evaluation views, rendered to static
// markup. A shared result opens its scenario page on the named trial.

const root = fileURLToPath(new URL('..', import.meta.url));
const bundlePath = fileURLToPath(new URL(`../node_modules/.cache/evaluation-link-views-${process.pid}.mjs`, import.meta.url));

let render;

before(async () => {
  Object.defineProperty(globalThis, 'localStorage', { value: { getItem: () => 'light', setItem() {} }, configurable: true, writable: true });
  Object.defineProperty(globalThis, 'window', {
    value: {
      location: { search: '', pathname: '/activeagents/evaluations/3', origin: 'https://app.example.com' },
      addEventListener() {}, removeEventListener() {}, ACTIVE_AGENT_DASHBOARD: { mountPath: '/activeagents' },
    },
    configurable: true, writable: true,
  });

  const { outputFiles } = await build({
    stdin: {
      contents: `
        import React from 'react';
        import { renderToStaticMarkup } from 'react-dom/server';
        import { ThemeProvider } from './contexts/ThemeContext.jsx';
        import RunOverview from './components/dashboard/evaluations/RunOverview.jsx';
        import CopyLinkButton from './components/dashboard/evaluations/CopyLinkButton.jsx';
        import { ScenarioDetail } from './components/dashboard/EvaluationRunPanels.jsx';

        const views = { RunOverview, CopyLinkButton, ScenarioDetail };
        export const render = (name, props) =>
          renderToStaticMarkup(React.createElement(ThemeProvider, null, React.createElement(views[name], props)));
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
  ({ render } = await import(pathToFileURL(bundlePath).href));
});

after(() => rmSync(bundlePath, { force: true }));

const run = { id: 12, status: 'complete', created_at: '2026-10-21T09:00:00Z', completed_at: '2026-10-21T09:01:00Z', scores: {} };

test('a suite run report copies a link to the run', () => {
  const html = render('RunOverview', { run, evaluationId: 3 });
  assert.match(html, /data-testid="overview-copy-link"/);
  assert.match(html, />Copy link</);

  assert.doesNotMatch(render('RunOverview', { run }), /overview-copy-link/, 'no link without the evaluation it belongs to');
});

test('the copy button renders only for a complete link', () => {
  assert.match(render('CopyLinkButton', { evaluationId: 3, runId: 12, resultId: 40 }), /data-testid="copy-link"/);
  assert.equal(render('CopyLinkButton', { evaluationId: 3, resultId: 40 }), '');
  assert.equal(render('CopyLinkButton', {}), '');
});

const scenario = { id: 1, key: 's1', prompt: 'Where is order 1234?', expectations: {} };
const result = (id, model) => ({
  id, scenario_key: 's1', model, provider: 'mock', status: 'passed', score: 1, scores: {}, output: 'Shipped.',
});

test('each result card copies a link to itself and the linked one is marked', () => {
  const columns = ['model-a', 'model-b'];
  const resultsByKey = { s1: { 'model-a': result(40, 'model-a'), 'model-b': result(41, 'model-b') } };
  const html = render('ScenarioDetail', { scenario, run, columns, resultsByKey, running: false, evaluationId: 3, linkedResultId: 41 });

  assert.equal(html.match(/data-testid="scenario-result-copy-link"/g)?.length, 2);
  assert.match(html, /data-result-id="40"/);
  assert.match(html, /data-result-id="41" data-linked="true"/);
  assert.doesNotMatch(html, /data-result-id="40" data-linked/);
});

test('a result card without its evaluation offers no link', () => {
  const html = render('ScenarioDetail', {
    scenario, run, columns: ['model-a'], resultsByKey: { s1: { 'model-a': result(40, 'model-a') } }, running: false,
  });
  assert.doesNotMatch(html, /scenario-result-copy-link/);
});

test('a result link opens the scenario and retains each trial of the same model', () => {
  const first = { ...result(40, 'model-a'), trial: 1, output: 'First replay.' };
  const second = { ...result(41, 'model-a'), trial: 2, output: 'Second replay.' };
  const comparison = { results: { 41: { kind: 'regressed', current_status: 'failed', baseline_run_id: 8, baseline_number: 2, baseline_result_id: 36 } } };
  const props = { run: { ...run, comparison, results: [first, second] }, evaluationId: 3, runNumber: 4, columns: ['model-a'],
    results: [first, second], resultsByKey: { s1: { 'model-a': second } }, scenarios: [scenario], linkedResultId: 41 };
  const html = render('RunOverview', props);
  assert.match(html, /data-testid="scenario-report"/);
  assert.match(html, /Where is order 1234/);
  assert.match(html, /Trial 1/);
  assert.match(html, /Trial 2/);
  assert.match(html, /data-result-id="41" data-linked="true"/);
  assert.match(html, /newly failing/i);
  assert.match(html, /href="\/activeagents\/evaluations\/3\/runs\/8\/results\/36"/);
  assert.doesNotMatch(html, /overview-findings/);

  assert.match(render('RunOverview', { ...props, linkedResultId: 99 }), /result is unavailable/);
  assert.match(render('RunOverview', { ...props, linkedResultId: 99, loading: true }), /Loading scenario/);
});
