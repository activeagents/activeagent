import assert from 'node:assert/strict';
import test, { before, after, afterEach, mock } from 'node:test';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

// A link to one trace (/traces?trace=<id>) on the Traces view, in both
// themes: a trace older than the loaded window is fetched and shown, and a
// fetch that answers with another trace shows nothing.

const output = fileURLToPath(new URL(`../node_modules/.cache/trace-deep-link-${process.pid}.mjs`, import.meta.url));
let view, window, root, container;
let calls = [];
let windowTraces = [];
let answers = {};
// A target whose fetch is held until the test releases it.
let held = {};

const EXTERNAL_ID = '5f0c2b7d9e8a4c1b5f0c2b7d9e8a4c1b';
const supportTrace = (overrides = {}) => ({
  id: 31, trace_id: EXTERNAL_ID, short_id: EXTERNAL_ID.slice(0, 8), display_name: 'SupportAgent#reply',
  agent: 'SupportAgent', action: 'reply', status: 'OK', duration_ms: 812, timestamp: '2026-11-01T10:00:00Z',
  spans: [], tokens: { input: 10, output: 5 }, ...overrides,
});

// A new array on every load, as a server answer is.
const listPayload = () => ({
  traces: [...windowTraces],
  agents: windowTraces.length ? ['SupportAgent'] : [],
  total_count: windowTraces.length, truncated: false,
  summary: { requests: windowTraces.length, errors: 0, avg_latency_ms: 0, throughput_per_minute: 0 },
  buckets: [],
});

before(async () => {
  ({ window } = new JSDOM('<!doctype html><body><div id="root"></div></body>', { url: 'http://localhost/dashboard/traces' }));
  for (const key of ['window', 'document', 'navigator', 'localStorage']) Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true });
  window.matchMedia = () => ({ matches: false, addEventListener() {}, removeEventListener() {} });
  window.HTMLElement.prototype.scrollIntoView = () => {};
  globalThis.ResizeObserver = class { observe() {} unobserve() {} disconnect() {} };
  window.ACTIVE_AGENT_DASHBOARD = { mountPath: '/dashboard' };
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  globalThis.fetch = async (input) => {
    const url = String(input);
    calls.push(url);
    let body = {};
    if (url.startsWith('/api/traces?')) body = listPayload();
    else if (url.startsWith('/api/traces/')) {
      const target = decodeURIComponent(url.slice('/api/traces/'.length));
      if (held[target]) await held[target];
      if (!answers[target]) return { ok: false, status: 404, json: async () => ({ error: 'Not found' }) };
      body = { trace: answers[target] };
    } else if (url.startsWith('/api/feedback/attention')) body = { total: 0, truncated: false, users: [], sessions: [], traces: [] };
    else if (url.startsWith('/api/feedback')) body = { feedback: [] };
    return { ok: true, status: 200, json: async () => body };
  };
  const result = await build({ stdin: { contents: `
    import React, { act } from 'react';
    import { createRoot } from 'react-dom/client';
    import TracesView from './components/dashboard/TracesView.jsx';
    import { ThemeProvider } from './contexts/ThemeContext.jsx';
    import { TimeWindowProvider } from './contexts/TimeWindowContext.jsx';
    export { act };
    export function mount(node) { const root = createRoot(node); root.render(
      <ThemeProvider><TimeWindowProvider><TracesView /></TimeWindowProvider></ThemeProvider>); return root; }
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
  held = {};
  windowTraces = [];
  answers = {};
});

const settle = () => view.act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
const open = async ({ theme, link }) => {
  localStorage.setItem('dashboard-theme', theme);
  window.history.replaceState({}, '', link == null ? '/dashboard/traces' : `/dashboard/traces?trace=${encodeURIComponent(link)}`);
  await view.act(async () => { root = view.mount(container); });
  for (let i = 0; i < 4; i += 1) await settle();
};
const traceFetches = (target) => calls.filter((url) => url === `/api/traces/${encodeURIComponent(target)}`);
const emptyState = () => /No traces yet/.test(container.textContent);

for (const theme of ['light', 'dark']) {
  test(`${theme}: a link to a trace outside the window opens it`, async () => {
    answers[EXTERNAL_ID] = supportTrace();
    await open({ theme, link: EXTERNAL_ID });
    assert.equal(traceFetches(EXTERNAL_ID).length, 1, 'fetched once');
    assert.ok(container.querySelector('#trace-row-31'), "the trace's row renders");
    assert.match(container.textContent, /SupportAgent#reply/);
    assert.equal(emptyState(), false, 'not the empty state');
  });

  test(`${theme}: a link answered with another trace pins nothing`, async () => {
    const target = '12ab34cd56ef7890abcdef0123456789';
    // The lookup read the target's leading digits as record 12.
    answers[target] = supportTrace({ id: 12, trace_id: 'ffff0000aaaa1111ffff0000aaaa1111', short_id: 'ffff0000', display_name: 'OtherAgent#run' });
    await open({ theme, link: target });
    assert.equal(traceFetches(target).length, 1);
    assert.equal(Boolean(container.querySelector('#trace-row-12')), false);
    assert.doesNotMatch(container.textContent, /OtherAgent#run/);
    assert.equal(emptyState(), true);
  });

  test(`${theme}: with no link an empty window still shows the empty state`, async () => {
    await open({ theme, link: null });
    assert.equal(calls.filter((url) => url.startsWith('/api/traces/')).length, 0);
    assert.equal(emptyState(), true);
  });
}

test('a window refresh while the link is being fetched does not fetch it again', async () => {
  // Only the list's refresh interval is mocked, so the test can fire it.
  mock.timers.enable({ apis: ['setInterval'] });
  let release;
  held[EXTERNAL_ID] = new Promise((resolve) => { release = resolve; });
  answers[EXTERNAL_ID] = supportTrace();
  await open({ theme: 'light', link: EXTERNAL_ID });
  assert.equal(traceFetches(EXTERNAL_ID).length, 1);
  const listFetches = () => calls.filter((url) => url.startsWith('/api/traces?')).length;
  const before = listFetches();
  await view.act(async () => { mock.timers.tick(30000); });
  for (let i = 0; i < 4; i += 1) await settle();
  assert.ok(listFetches() > before, 'the window loaded again');
  assert.equal(traceFetches(EXTERNAL_ID).length, 1, 'the link is fetched once');
  await view.act(async () => release());
  for (let i = 0; i < 4; i += 1) await settle();
  assert.equal(traceFetches(EXTERNAL_ID).length, 1);
  assert.ok(container.querySelector('#trace-row-31'));
});

test('a short-id link opens the trace with that prefix', async () => {
  const short = EXTERNAL_ID.slice(0, 8);
  answers[short] = supportTrace();
  await open({ theme: 'light', link: short });
  assert.equal(traceFetches(short).length, 1);
  assert.ok(container.querySelector('#trace-row-31'));
  assert.equal(emptyState(), false);
});

test('a link to a trace inside the loaded window makes no extra fetch', async () => {
  windowTraces = [supportTrace()];
  answers[EXTERNAL_ID] = supportTrace();
  await open({ theme: 'light', link: EXTERNAL_ID });
  assert.equal(calls.filter((url) => url.startsWith('/api/traces/')).length, 0);
  assert.ok(container.querySelector('#trace-row-31'));
});
