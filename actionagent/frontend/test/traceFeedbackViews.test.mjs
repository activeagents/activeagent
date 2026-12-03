import assert from 'node:assert/strict';
import test, { before, after } from 'node:test';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const output = fileURLToPath(new URL(`../node_modules/.cache/trace-feedback-${process.pid}.mjs`, import.meta.url));
let view, window, container, root;
let calls = [];
let feedback = [{ id: 1, rating: 'negative', source: 'implicit', signal: 'regenerated', user_reference: 'user-1', created_at: '2026-10-16T12:00:00Z' }];
const attention = {
  total: 1, truncated: false,
  users: [{ user_reference: 'user-1', traces: 1 }], sessions: [{ session_id: 'chat-1', traces: 1 }],
  traces: [{ id: 7, trace_id: 'trace-example', display_name: 'SupportAgent#reply', timestamp: '2026-10-16T12:00:00Z',
    attention: { reasons: ['thumbs down', 'failed'], signals: ['regenerated'], user_reference: 'user-1', comment: '<b>wrong</b>' } }],
};

before(async () => {
  ({ window } = new JSDOM('<!doctype html><body><div id="root"></div></body>', { url: 'http://localhost/dashboard' }));
  for (const key of ['window', 'document', 'navigator', 'Event']) Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true });
  window.ACTIVE_AGENT_DASHBOARD = { mountPath: '/dashboard' };
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url, method: init.method || 'GET', body: init.body });
    if (init.method === 'PUT') feedback = [...feedback, { id: 2, rating: JSON.parse(init.body).rating, source: 'reviewer', mine: true, comment: JSON.parse(init.body).comment, created_at: '2026-10-16T13:00:00Z' }];
    if (init.method === 'DELETE') feedback = feedback.filter((row) => !row.mine);
    return { ok: true, json: async () => (String(url).includes('/attention') ? attention : { feedback }) };
  };
  const result = await build({ stdin: { contents: `
    import React, { act } from 'react';
    import { createRoot } from 'react-dom/client';
    import TraceFeedback from './components/dashboard/TraceFeedback.jsx';
    import NeedsAttention from './components/dashboard/NeedsAttention.jsx';
    export { act };
    export function mount(node, kind) {
      const root = createRoot(node);
      root.render(kind === 'attention'
        ? React.createElement(NeedsAttention, { agentId: 5, darkMode: false })
        : React.createElement(TraceFeedback, { trace: { id: 7 }, darkMode: false }));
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

test('shows a trace\'s feedback and saves, then clears, the reviewer\'s own mark', async () => {
  await view.act(async () => { root = view.mount(container); });
  assert.match(container.textContent, /Implicit signal/);
  assert.match(container.textContent, /regenerated/);
  assert.equal(button('Clear'), undefined);

  await view.act(async () => button('Bad').click());
  await settle();
  const put = calls.find((call) => call.method === 'PUT');
  assert.equal(put.url, '/api/traces/7/review');
  assert.equal(JSON.parse(put.body).rating, 'negative');
  assert.equal(button('Bad').getAttribute('aria-pressed'), 'true');
  assert.match(container.textContent, /You/);

  await view.act(async () => button('Clear').click());
  await settle();
  assert.ok(calls.some((call) => call.method === 'DELETE'));
  assert.equal(button('Bad').getAttribute('aria-pressed'), 'false');
  await view.act(async () => root.unmount());
});

test('lists traces needing attention with their reasons, users and sessions once opened', async () => {
  await view.act(async () => { root = view.mount(container, 'attention'); });
  assert.match(calls.at(-1).url, /\/api\/feedback\/attention\?minutes=10080&agent_id=5/);
  assert.match(container.textContent, /Needs attention · 1 trace/);
  assert.equal(container.querySelector('a'), null);

  await view.act(async () => button('Needs attention').click());
  assert.equal(container.querySelector('a').getAttribute('href'), '/dashboard/traces?trace=trace-example');
  assert.match(container.textContent, /thumbs down, failed/);
  assert.match(container.textContent, /Users: user-1 \(1\)/);
  assert.match(container.textContent, /Sessions: chat-1 \(1\)/);
  assert.equal(container.querySelector('b'), null);

  await view.act(async () => {
    const select = container.querySelector('select');
    select.value = '1440';
    select.dispatchEvent(new window.Event('change', { bubbles: true }));
  });
  assert.match(calls.at(-1).url, /minutes=1440/);
  await view.act(async () => root.unmount());
});
