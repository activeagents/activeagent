import assert from 'node:assert/strict';
import test, { before, after } from 'node:test';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const output = fileURLToPath(new URL(`../node_modules/.cache/judge-calibration-${process.pid}.mjs`, import.meta.url));
let view, window, container, root;
let calls = [];
let changed = 0;
const complete = {
  status: 'complete', judge: 'judge-model', examples: 4, scored: 4, agreement: 0.5, window_days: 30,
  ratings: { positive: 2, negative: 2 }, matrix: { agreed_good: 1, agreed_bad: 1, lenient: 1, strict: 1 },
  criteria: [{ key: 'resolves_request', prompt: 'The answer resolves what the user asked.', agreement: 0.75, scored: 4 }],
  disagreements: [
    { id: '12', trace_id: 'trace-example', kind: 'lenient', rating: 'negative', score: 0.9, comment: '<b>It never tried.</b>', preview: { input: 'Cancel order ABC-123', output: 'Sorry, I cannot help with that.' } },
    { id: '13', kind: 'strict', rating: 'positive', score: 0.2, trace_missing: true },
  ],
  suggestions: [{ key: 'resolves_request', current: 'The answer resolves what the user asked.', prompt: 'The answer attempts the request.', rationale: 'It accepted a refusal.', missing_evidence: 'The tools the agent could call.', disagreements: 1, new: false }],
};
let calibration = { status: 'none' };

before(async () => {
  ({ window } = new JSDOM('<!doctype html><body><div id="root"></div></body>', { url: 'http://localhost/dashboard' }));
  for (const key of ['window', 'document', 'navigator', 'Event']) Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true });
  window.ACTIVE_AGENT_DASHBOARD = { mountPath: '/dashboard' };
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url, method: init.method || 'GET', body: init.body });
    if (init.method === 'POST' && String(url).endsWith('/apply')) {
      calibration = { ...complete, suggestions: [{ ...complete.suggestions[0], applied_at: '2026-10-16T13:00:00Z' }] };
    } else if (init.method === 'POST') {
      calibration = complete;
    }
    return { ok: true, json: async () => ({ calibration }) };
  };
  const result = await build({ stdin: { contents: `
    import React, { act } from 'react';
    import { createRoot } from 'react-dom/client';
    import JudgeCalibration from './components/dashboard/evaluations/JudgeCalibration.jsx';
    export { act };
    export function mount(node, onChanged) {
      const root = createRoot(node);
      root.render(React.createElement(JudgeCalibration, { evaluation: { id: 7 }, onChanged }));
      return root;
    }
  `, resolveDir: fileURLToPath(new URL('..', import.meta.url)), loader: 'jsx' }, bundle: true, write: false, platform: 'node', format: 'esm', external: ['react', 'react-dom/client'], logLevel: 'error' });
  mkdirSync(dirname(output), { recursive: true }); writeFileSync(output, result.outputFiles[0].text);
  view = await import(pathToFileURL(output).href);
  container = window.document.getElementById('root');
});
after(async () => { rmSync(output, { force: true }); window.close(); });

const button = (label) => [...container.querySelectorAll('button')].find((node) => node.textContent.includes(label));
const settle = () => view.act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });

test('loads nothing until opened, then checks the judge and shows where it parts from people', async () => {
  await view.act(async () => { root = view.mount(container, () => { changed += 1; }); });
  assert.equal(calls.length, 0);

  await view.act(async () => button('Judge vs. people').click());
  await settle();
  assert.equal(calls.at(-1).url, '/api/evaluations/7/calibration');

  await view.act(async () => button('Check the judge').click());
  await settle();
  assert.equal(calls.at(-1).method, 'POST');
  assert.match(container.textContent, /judge-model agreed with people on 50% of 4 rated traces \(2 good, 2 bad\): 1 too lenient, 1 too strict\./);
  assert.match(container.textContent, /resolves_request75%4/);
  assert.equal(container.querySelector('a').getAttribute('href'), '/dashboard/traces?trace=trace-example');
  assert.match(container.textContent, /trace no longer stored/);
  assert.match(container.textContent, /asked: Cancel order ABC-123/);
  assert.equal(container.querySelector('b'), null);
  assert.match(container.textContent, /The judge is not shown: The tools the agent could call\./);
});

test('applies a suggested wording and tells the page its criteria changed', async () => {
  await view.act(async () => button('Use this wording').click());
  await settle();

  const apply = calls.at(-1);
  assert.equal(apply.url, '/api/evaluations/7/calibration/apply');
  assert.equal(JSON.parse(apply.body).key, 'resolves_request');
  assert.equal(changed, 1);
  assert.equal(button('Use this wording'), undefined);
  assert.match(container.textContent, /Applied/);
  await view.act(async () => root.unmount());
});

test('an expired running check can be restarted from the dashboard', async () => {
  calibration = { status: 'running', retryable: true };
  await view.act(async () => { root = view.mount(container); });
  try {
    await view.act(async () => button('Judge vs. people').click());
    await settle();
    assert.equal(button('Restart check').disabled, false);
    await view.act(async () => button('Restart check').click());
    await settle();
    assert.equal(calls.at(-1).method, 'POST');
    assert.match(container.textContent, /judge-model agreed with people/);
  } finally {
    await view.act(async () => root.unmount());
  }
});
