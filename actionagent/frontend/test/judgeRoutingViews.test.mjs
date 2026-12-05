import assert from 'node:assert/strict';
import test, { before, after, afterEach } from 'node:test';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const output = fileURLToPath(new URL(`../node_modules/.cache/judge-routing-${process.pid}.mjs`, import.meta.url));
let view, window, root, container;
before(async () => {
  ({ window } = new JSDOM('<!doctype html><body><div id="root"></div></body>', { url: 'http://localhost/dashboard' }));
  for (const key of ['window', 'document', 'navigator']) Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true });
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  const models = { anthropic: ['claude-haiku-4-5'], openai: ['gpt-4o-mini'], openrouter: ['anthropic/claude-haiku-4.5'], ollama: ['llama3.2'] };
  globalThis.fetch = async (url) => ({ ok: true, json: async () => ({ models: models[new URL(url, window.location.href).searchParams.get('provider')] || [] }) });
  const result = await build({ stdin: { contents: `
    import React, { act } from 'react';
    import { createRoot } from 'react-dom/client';
    import EvaluationForm from './components/dashboard/evaluations/EvaluationForm.jsx';
    import SuiteJudgeSettings from './components/dashboard/evaluations/SuiteJudgeSettings.jsx';
    import ScenarioSuitePanel from './components/dashboard/ScenarioSuitePanel.jsx';
    import { ThemeProvider } from './contexts/ThemeContext.jsx';
    export { act };
    export function mount(node, props={}) { const root = createRoot(node); root.render(<EvaluationForm agents={[]} {...props}
      judgeProvider="anthropic" modelProviders={['anthropic','openai','openrouter','ollama']} />); return root; }
    export function mountSuite(node, props) { const root = createRoot(node); root.render(<ThemeProvider><ScenarioSuitePanel {...props}/></ThemeProvider>); return root; }
    export function mountJudge(node, props) { const root = createRoot(node); root.render(<SuiteJudgeSettings {...props}/>); return root; }
  `, resolveDir: fileURLToPath(new URL('..', import.meta.url)), loader: 'jsx' }, bundle: true, write: false, platform: 'node', format: 'esm', packages: 'external', logLevel: 'error' });
  mkdirSync(dirname(output), { recursive: true }); writeFileSync(output, result.outputFiles[0].text);
  view = await import(pathToFileURL(output).href);
  container = window.document.getElementById('root');
});
afterEach(async () => { if (root) await view.act(async () => root.unmount()); root = null; });
after(() => { rmSync(output, { force: true }); window.close(); });

test('the judge picker offers credentialed native and explicit gateway routes', async () => {
  await view.act(async () => { root = view.mount(container); });
  const label = [...container.querySelectorAll('label')].find((node) => node.textContent === 'Judge model (optional)');
  const input = document.getElementById(label.htmlFor);
  const options = [...document.getElementById(input.getAttribute('list')).querySelectorAll('option')].map((node) => node.value);
  assert.deepEqual(options, ['claude-haiku-4-5', 'gpt-4o-mini', 'openrouter/anthropic/claude-haiku-4.5', 'ollama/llama3.2']);
  assert.match(document.getElementById(input.getAttribute('aria-describedby')).textContent, /unpinned judge defaults to Anthropic/);
  assert.match(container.textContent, /Pinning a model selects its provider/);
});

test('creating a scenario suite can replay with a signed-in CLI and keeps its judge independent', async () => {
  const localRunners = [
    { id: 'codex', available: true },
    { id: 'claude_code', available: false, reason: 'Sign in with Claude Code.' },
  ];
  await view.act(async () => { root = view.mount(container, { localRunners }); });
  assert.equal(container.querySelector('[data-purpose="replay"]'), null);
  const scenarios = container.querySelector('textarea');
  await view.act(async () => {
    Object.getOwnPropertyDescriptor(window.HTMLTextAreaElement.prototype, 'value').set.call(scenarios, 'Count the open tickets');
    scenarios.dispatchEvent(new window.Event('input', { bubbles: true }));
  });
  const select = container.querySelector('[data-purpose="replay"] select');
  const changeRunner = (value) => view.act(async () => {
    select.value = value;
    select.dispatchEvent(new window.Event('change', { bubbles: true }));
  });
  await changeRunner('claude_code');
  assert.match(container.textContent, /Sign in with Claude Code/);
  assert.equal(container.querySelector('button[type="submit"]').disabled, true);
  await changeRunner('codex');
  assert.equal(container.querySelector('button[type="submit"]').disabled, false);
  const judge = container.querySelector('[data-purpose="judge"] select');
  const changeJudge = (id) => view.act(async () => {
    judge.value = id;
    judge.dispatchEvent(new window.Event('change', { bubbles: true }));
  });
  let submitted;
  const originalFetch = globalThis.fetch;
  try {
    globalThis.fetch = async (url, options) => {
      if (url === '/api/evaluations') submitted = JSON.parse(options.body).evaluation;
      return { ok: true, json: async () => ({}) };
    };
    await view.act(async () => container.querySelector('form').dispatchEvent(new window.Event('submit', { bubbles: true, cancelable: true })));
    assert.deepEqual(submitted.compare_models, ['codex/local']);
    assert.equal(submitted.judge_kind, 'rules');
    assert.equal(submitted.judge_model, undefined);
    await changeJudge('claude_code');
    assert.equal(container.querySelector('button[type="submit"]').disabled, true);
    await changeRunner('');
    await changeJudge('codex');
    await view.act(async () => container.querySelector('form').dispatchEvent(new window.Event('submit', { bubbles: true, cancelable: true })));
    assert.deepEqual(submitted.compare_models, []);
    assert.equal(submitted.judge_model, 'codex/local');
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('a suite saves a CLI judge independently and can return to its provider default', async () => {
  const requests = [], original = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    requests.push({ url, method: options.method, ...JSON.parse(options.body) });
    return { ok: true, json: async () => ({evaluation: {id: 3, judge_model: requests.at(-1).evaluation.judge_model}}) };
  };
  try {
    const runners = [{ id: 'codex', available: false, reason: 'Run codex login' }, { id: 'claude_code', available: true }];
    const show = async pin => {
      if (root) await view.act(async () => root.unmount());
      await view.act(async () => { root = view.mountJudge(container, {evaluation: {id: 3, judge_model: pin}, runners, models: []}); });
    };
    const select = async id => view.act(async () => {
      const field = container.querySelector('select');
      field.value = id; field.dispatchEvent(new window.Event('change', { bubbles: true }));
    });
    const save = () => view.act(async () => container.querySelector('button[type="submit"]').click());
    await show('gpt-4o-mini');
    await select('codex');
    assert.equal(container.querySelector('button[type="submit"]').disabled, true);
    await select('claude_code');
    assert.equal(requests.length, 0);
    await save();
    assert.deepEqual(requests[0], { url: '/api/evaluations/3', method: 'PATCH', evaluation: { judge_model: 'claude_code/local' } });
    await show('claude_code/local');
    assert.match(container.querySelector('summary').textContent, /Claude Code/);
    await select('');
    await save();
    assert.deepEqual(requests[1].evaluation, { judge_model: '' });
  } finally { globalThis.fetch = original; }
});


test('existing suite respects its replay adapter and preselects the saved CLI', async () => {
  const localRunners = [{ id: 'codex', available: true }, { id: 'claude_code', available: true }];
  const evaluation = { id: 3, compare_models: ['codex/local'], scenarios: [{ id: 4, key: 'count', prompt: 'Count records', enabled: true }] };
  let supported = false;
  const original = globalThis.fetch;
  globalThis.fetch = async url => ({
    ok: true,
    json: async () => url === '/api/evaluations/3' ? { evaluation: { ...evaluation, local_judge_supported: supported } } : {},
  });
  try {
    const show = async () => {
      if (root) await view.act(async () => root.unmount());
      await view.act(async () => { root = view.mountSuite(container, { evaluation, localRunners, modelProviders: [] }); });
    };
    const run = () => container.querySelector('[data-testid="suite-run-button"]');
    await show();
    assert.equal(container.querySelector('[data-purpose]'), null);
    assert.equal(run().disabled, true);
    assert.ok(container.querySelector('[placeholder="Choose a provider model"]'));

    supported = true;
    await show();
    const select = container.querySelector('[data-purpose="replay"] select');
    assert.equal(select.value, 'codex');
    assert.ok(container.querySelector('[data-purpose="judge"]'));
    assert.equal(run().disabled, false);
    await view.act(async () => {
      select.value = '';
      select.dispatchEvent(new window.Event('change', { bubbles: true }));
    });
    assert.equal(run().disabled, true);
    const input = container.querySelector('[placeholder="Choose a provider model"]');
    await view.act(async () => {
      Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set.call(input, 'gpt-4o-mini,');
      input.dispatchEvent(new window.Event('input', { bubbles: true }));
    });
    assert.equal(run().disabled, false);
  } finally { globalThis.fetch = original; }
});
