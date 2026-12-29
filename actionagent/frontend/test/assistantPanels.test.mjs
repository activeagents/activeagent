import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';

test('Ask opens native forms, saves a reviewed suite without running, and sends only conversation text', async t => {
  const { window } = new JSDOM('<!doctype html><body><main></main></body>', { url: 'http://localhost/assistant' });
  for (const key of ['window', 'document', 'navigator', 'localStorage']) {
    Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true });
  }
  window.matchMedia = () => ({ matches: false, addEventListener() {}, removeEventListener() {} });
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  const directory = fileURLToPath(new URL('..', import.meta.url));
  const bundle = directory + '/node_modules/.cache/assistant-' + process.pid + '.mjs';
  t.after(() => { rmSync(bundle, { force: true }); window.close(); });
  const { outputFiles } = await build({
    stdin: { resolveDir: directory, loader: 'jsx', contents: `
      import React, { act, useState } from 'react';
      import { createRoot } from 'react-dom/client';
      import { ThemeProvider } from './contexts/ThemeContext.jsx';
      import Assistant from './components/dashboard/DashboardAssistant.jsx';
      export { act };
      function Conversation({ message }) {
        const [session, change] = useState({provider:'openai', model:'fixture', messages:[message]});
        return <ThemeProvider><Assistant session={session} onSessionChange={change}
          agents={[{id:1,name:'Library'}, {id:2,name:'Other'}]} /></ThemeProvider>;
      }
      export function mount(message) {
        const root = createRoot(document.querySelector('main'));
        root.render(<Conversation message={message} />);
        return root;
      }` },
    bundle: true, write: false, platform: 'node', format: 'esm', external: ['react', 'react-dom', 'react-dom/client'],
  });
  mkdirSync(directory + '/node_modules/.cache', { recursive: true });
  writeFileSync(bundle, outputFiles[0].text);
  const { act, mount } = await import(pathToFileURL(bundle).href);
  const writes = [];
  globalThis.fetch = async (path, init = {}) => {
    if (init.body) writes.push([path, JSON.parse(init.body)]);
    const payload = {
      '/api/dashboard_assistant': init.body ? { answer: 'OK' } : { providers: [{ id: 'openai', configured: true }] },
      '/api/evaluations': { evaluation: { id: 33, name: 'Holds' } },
      '/api/provider_keys': { provider_keys: [{ provider: 'openai', configured: false }] },
    }[path] || {};
    return { ok: true, json: async () => payload };
  };
  const click = async label => {
    const target = [...document.querySelectorAll('button')].find(b => b.textContent.trim() === label);
    assert.ok(target, label);
    await act(async () => target.click());
  };
  const fill = (node, value) => act(async () => {
    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(node), 'value').set.call(node, value);
    node.dispatchEvent(new window.Event('input', { bubbles: true }));
    node.dispatchEvent(new window.Event('change', { bubbles: true }));
  });
  let root;
  await act(async () => {
    root = mount({ role: 'assistant', content: 'Review these cases', panels: ['provider_keys', 'unknown-panel'],
      evaluation: { name: 'Holds', agent_id: 1, scenarios: [{ prompt: 'Status', contains: ['ready'] }] } });
  });
  assert.doesNotMatch(document.body.textContent, /unknown-panel/);
  assert.equal(document.querySelector('input[type=password]'), null);
  await click('Provider keys');
  await click('Configure');
  await fill(document.querySelector('input[data-aa-secret]'), 'fixture-secret');
  await click('Save');
  assert.equal(writes[0][0], '/api/provider_keys');
  await click('Review evaluation →');
  const select = document.querySelector('select');
  assert.equal(select.value, '1');
  await fill(select, '2');
  assert.equal(writes.length, 1);
  await click('Save evaluation');
  assert.equal(writes[1][0], '/api/evaluations');
  const suite = writes[1][1].evaluation;
  assert.equal(suite.agent_id, '2');
  assert.equal(suite.run, false);
  assert.equal(JSON.parse(suite.scenarios_text)[0].contains[0], 'ready');
  await fill(document.querySelector('#assistant-question'), 'Next');
  await act(async () => document.querySelector('input[type=checkbox]').click());
  await click('Ask ActiveAgents →');
  assert.equal(writes[2][0], '/api/dashboard_assistant');
  assert.deepEqual(writes[2][1].history, [{ role: 'assistant', content: 'Review these cases' }]);
  assert.doesNotMatch(JSON.stringify(writes.slice(1)), /fixture-secret/);
  await act(async () => root.unmount());
});
