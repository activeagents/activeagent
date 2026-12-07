import assert from 'node:assert/strict';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import test, { before, after } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';
const directory = fileURLToPath(new URL('..', import.meta.url));
const bundle = `${directory}/node_modules/.cache/login-${process.pid}.mjs`;
const sandbox = { session_id: 'fixture', status: 'ready', repository: 'fixture/support' };
const item = { kind: 'fault', fault: 'expected_tool_not_called', scenario_keys: ['lookup'], models: ['mock/demo'], recommendation: 'Call lookup before answering.' };
let window, views, login, requests, fixes, afterCode;
before(async () => {
  ({ window } = new JSDOM('<!doctype html><body></body>', { url: 'http://localhost/settings' }));
  for (const key of ['window', 'document', 'navigator', 'localStorage']) Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true, writable: true });
  window.matchMedia = () => ({ matches: false, addEventListener() {}, removeEventListener() {} });
  window.HTMLDialogElement.prototype.showModal = function () { this.open = true; };
  window.HTMLDialogElement.prototype.close = function () { this.open = false; };
  window.open = () => ({ location: 'about:blank', close() {} });
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  globalThis.fetch = async (url, init = {}) => {
    const method = init.method || 'GET'; requests.push({ url, method, body: init.body });
    let body;
    if (url === '/api/provider_keys') body = { provider_keys: [] };
    if (url.startsWith('/api/sandboxes?')) body = { sandboxes: [sandbox], claude_code_auth: 'sandbox_login', claude_code_connected: !!login.logged_in };
    if (url.endsWith('/fixes')) body = fixes || { project: { id: 1 }, sandboxes: [sandbox], code_sessions: [], supported: true, runners: {
      claude_code: { mode: 'sandbox_login', supported: true, connected: !!login.logged_in },
    } };
    if (url.endsWith('/claude_login')) {
      if (method === 'POST') login = { status: 'awaiting_code', logged_in: false, authorize_url: 'https://claude.ai/oauth/authorize?client_id=fixture' };
      if (method === 'DELETE') login = { status: 'disconnected', logged_in: false };
      body = { login };
    }
    if (method === 'POST' && url === '/api/sandboxes/fixture/code_sessions/12/cancel') {
      fixes.code_sessions[0].status = 'cancelled';
      body = { code_session: fixes.code_sessions[0] };
    }
    if (url === '/api/projects/1/boot' && method === 'POST') {
      fixes.sandboxes.unshift(sandbox);
      body = { sandbox };
    }
    if (url === '/api/sandboxes/fixture/code_sessions' && method === 'POST') {
      const { runner, fix_item, evaluation_run_id } = JSON.parse(init.body);
      fixes.code_sessions.unshift({ id: 41, runner, fix_item, evaluation_run_id, status: 'queued', sandbox_session_id: sandbox.session_id });
      body = { code_session: fixes.code_sessions[0] };
    }
    if (url === '/api/sandboxes/fixture/pull_request?code_session_id=41') {
      body = { pull_request: fixes.code_sessions[0].pull_request, publishing: { available: true, supported: true } };
    }
    if (url === '/api/sandboxes/fixture/pull_request/preview' && method === 'POST') {
      body = { preview: { files: [{ path: 'app/agent.rb', digest: 'abc', status: 'modified', diff: '+lookup' }], suggested_branch: 'fix-lookup' } };
    }
    if (url === '/api/sandboxes/fixture/pull_request' && method === 'POST') {
      const pr = { number: 9, title: item.recommendation, status: 'published', state: 'open', draft: true, url: 'https://github.com/example/support/pull/9', head_commit: 'abc' };
      fixes.code_sessions[0].pull_request = pr;
      body = { pull_request: pr };
    }
    if (url.endsWith('/claude_login/code')) { login = afterCode || { status: 'connected', logged_in: true, auth_method: 'claude.ai' }; body = { login }; }
    return { ok: !!body, status: body ? 200 : 404, json: async () => structuredClone(body || {}) };
  };
  const { outputFiles } = await build({ stdin: { contents: `
    import React, { act } from 'react'; import { createRoot } from 'react-dom/client';
    import { ThemeProvider } from './contexts/ThemeContext.jsx';
    import Settings from './components/dashboard/ClaudeCodeIntegrationCard.jsx';
    import Fix from './components/dashboard/evaluations/ImplementFixButton.jsx';
    export { act };
    export function mount(node, name, props, copies = 1) {
      const root = createRoot(node);
      const View = name === 'settings' ? Settings : Fix;
      root.render(React.createElement(ThemeProvider, null, ...Array.from({ length: copies }, (_, i) => React.createElement(View, { key: i, ...props }))));
      return root;
    }`, resolveDir: directory, loader: 'jsx' }, bundle: true, write: false, platform: 'node', format: 'esm', external: ['react', 'react-dom', 'react-dom/client'], logLevel: 'error' });
  mkdirSync(`${directory}/node_modules/.cache`, { recursive: true }); writeFileSync(bundle, outputFiles[0].text);
  views = await import(pathToFileURL(bundle).href);
});
after(() => { rmSync(bundle, { force: true }); window.close(); });
const button = (node, label) => [...node.querySelectorAll('button')].find((entry) => entry.textContent.trim() === label);
const fixButtons = (node) => [...node.querySelectorAll('[data-testid="fix-draft-pr"]')];
const click = async (node) => views.act(async () => { assert.ok(node); node.click(); });
async function waitFor(check) {
  for (let i = 0; i < 180; i += 1) {
    if (check()) return check();
    await views.act(() => new Promise((resolve) => setTimeout(resolve, 10)));
  }
  assert.fail('Expected UI did not appear');
}
for (const name of ['settings', 'fix']) test(`${name} shares the login protocol, clears the code and never silently launches a session`, async () => {
  requests = []; login = { status: 'disconnected', logged_in: false };
  const node = document.body.appendChild(document.createElement('div')); let mounted;
  await views.act(async () => { mounted = views.mount(node, name, { item, evaluation: { id: 1, name: 'Support' }, run: { id: 7 } }); });
  try {
    if (name === 'fix') {
      assert.equal(requests.length, 0);
      await click(fixButtons(node)[0]);
    }
    await waitFor(() => button(node, 'Sign in with your Claude subscription'));
    await click(button(node, 'Sign in with your Claude subscription'));
    const input = await waitFor(() => node.querySelector('input[placeholder="Paste the code from Claude"]'));
    assert.equal(input.type, 'password'); assert.ok(input.hasAttribute('data-aa-secret'));
    await views.act(async () => {
      Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set.call(input, 'one-use-fixture');
      input.dispatchEvent(new window.Event('input', { bubbles: true }));
    });
    await click(button(node, 'Complete connection'));
    assert.equal(input.value, '');
    await waitFor(() => !node.querySelector('dialog[aria-label="Connect your Claude subscription"]'));
    assert.match(node.textContent, /Your subscription connected/);
    const codes = requests.filter((request) => request.url.endsWith('/claude_login/code'));
    assert.equal(codes.length, 1); assert.deepEqual(JSON.parse(codes[0].body), { claude_login_code: 'one-use-fixture' });
    assert.equal(localStorage.getItem('claude_login_code'), null);
    assert.equal(requests.filter((request) => request.method === 'POST' && request.url.endsWith('/code_sessions')).length, 0);
  } finally { await views.act(async () => mounted.unmount()); node.remove(); }
});

test('finding cards load their checkout on demand and show setup when a fix cannot run', async () => {
  login = { status: 'disconnected', logged_in: false };
  for (const [project, supported] of [[null, true], [{ id: 1 }, false]]) {
    requests = [];
    fixes = { project, supported, sandboxes: [], code_sessions: [], auth_mode: 'api_key' };
    const node = document.body.appendChild(document.createElement('div')); let mounted;
    await views.act(async () => { mounted = views.mount(node, 'fix', { item, evaluation: { id: 1, name: 'Support' }, run: { id: 7 } }, 3); });
    try {
      assert.equal(fixButtons(node).length, 3);
      assert.equal(requests.length, 0);
      await click(fixButtons(node)[1]);
      const dialog = await waitFor(() => node.querySelector('dialog[aria-label="Draft PR for suggested fix"]'));
      assert.equal(requests.filter(request => request.url.endsWith('/fixes')).length, 1);
      assert.match(dialog.textContent, project ? /cannot refresh the checkout/ : /Link this evaluation to its repository/);
      assert.equal(dialog.querySelector('a').getAttribute('href'), project ? '/projects/1' : '/projects');
      assert.equal(button(dialog, 'Start fix with Claude Code'), undefined);
      assert.equal(requests.filter(request => request.method === 'POST').length, 0);
    } finally { await views.act(async () => mounted.unmount()); node.remove(); fixes = null; }
  }
});

test('opening an active fix allows cancelling its existing sandbox session', async () => {
  requests = [];
  fixes = { project: { id: 1 }, supported: true, sandboxes: [sandbox], auth_mode: 'api_key',
    code_sessions: [{ id: 12, status: 'running', fix_item: item, sandbox_session_id: sandbox.session_id }] };
  const node = document.body.appendChild(document.createElement('div')); let mounted;
  await views.act(async () => { mounted = views.mount(node, 'fix', { item, evaluation: { id: 1, name: 'Support' }, run: { id: 7 } }); });
  try {
    await click(fixButtons(node)[0]);
    await click(await waitFor(() => button(node, 'Cancel session')));
    await waitFor(() => node.textContent.includes('Claude Code · cancelled'));
    assert.deepEqual(requests.filter(request => request.method === 'POST').map(request => request.url), ['/api/sandboxes/fixture/code_sessions/12/cancel']);
  } finally { await views.act(async () => mounted.unmount()); node.remove(); fixes = null; }
});

test('a fix uses the selected runner, drafts during verification and restores the merged PR on reopen', async () => {
  requests = [];
  fixes = { project: { id: 1 }, supported: true, sandboxes: [sandbox], code_sessions: [], runners: {
    claude_code: { mode: 'api_key', supported: true, connected: true },
    codex: { mode: 'local_login', supported: true, connected: true, login: { auth_method: 'ChatGPT' } },
  } };
  const props = { item, evaluation: { id: 1, name: 'Support' }, run: { id: 7 } };
  const node = document.body.appendChild(document.createElement('div'));
  let mounted;
  const mount = () => views.act(async () => { mounted = views.mount(node, 'fix', props); });
  try {
    await mount();
    assert.match(fixButtons(node)[0].textContent, /Draft PR/);
    await click(fixButtons(node)[0]);
    const select = await waitFor(() => [...node.querySelectorAll('label')].find(label => label.textContent.includes('Coding agent'))?.querySelector('select'));
    await views.act(async () => { select.value = 'claude_code'; select.dispatchEvent(new window.Event('change', { bubbles: true })); });
    assert.match(node.textContent, /Anthropic API key · Connected/);
    await views.act(async () => { select.value = 'codex'; select.dispatchEvent(new window.Event('change', { bubbles: true })); });
    assert.match(node.textContent, /Local CLI login · ChatGPT · Connected/);
    await click(button(node, 'Start fix with OpenAI Codex'));
    const start = requests.find(request => request.url.endsWith('/code_sessions') && request.method === 'POST');
    assert.equal(JSON.parse(start.body).runner, 'codex');
    assert.equal(JSON.parse(start.body).evaluation_run_id, 7);
    assert.equal(node.querySelector('a[href="/interactions/code-41"]').textContent, 'Open sandbox session');
    await views.act(async () => mounted.unmount());
    Object.assign(fixes.code_sessions[0], { status: 'succeeded', diff: '+lookup', verification: { status: 'running', run_id: 8 } });
    await mount();
    await click(fixButtons(node)[0]);
    await click(await waitFor(() => button(node, 'Review and draft PR')));
    await waitFor(() => node.querySelector('input[aria-label="Publish app/agent.rb"]'));
    assert.equal(JSON.parse(requests.find(request => request.url.endsWith('/preview')).body).code_session_id, 41);
    await click(button(node, 'Open draft PR'));
    const published = JSON.parse(requests.find(request => request.url.endsWith('/pull_request') && request.method === 'POST').body);
    assert.equal(published.code_session_id, 41);
    assert.deepEqual(published.files, [{ path: 'app/agent.rb', digest: 'abc' }]);
    await views.act(async () => mounted.unmount());
    fixes.code_sessions[0].pull_request.state = 'merged';
    await mount();
    await click(fixButtons(node)[0]);
    await waitFor(() => node.querySelector('[aria-label="Fix progress"]')?.textContent.includes('Merged'));
    assert.ok(node.querySelector('a[href="https://github.com/example/support/pull/9"]'));
    assert.equal(button(node, 'Review and draft PR'), undefined);
    assert.equal(button(node, 'Update draft PR'), undefined);
  } finally { await views.act(async () => mounted.unmount()); node.remove(); fixes = null; }
});

test('an expired fix can start a fresh checkout and keeps its earlier transcript and verification', async () => {
  requests = [];
  const attempt = { id: 12, evaluation_run_id: 7, runner: 'codex', fix_item: { ...item, target: 'ux' }, sandbox_session_id: 'ended',
    status: 'succeeded', diff: '+previous', result: 'Previous implementation', verification: { status: 'complete', run_id: 8 } };
  fixes = { project: { id: 1 }, supported: true, sandboxes: [{ ...sandbox, session_id: 'ended', expires_at: '2020-01-01T00:00:00Z' }],
    code_sessions: [attempt], runners: { codex: { mode: 'local_login', supported: true, connected: true } } };
  const node = document.body.appendChild(document.createElement('div'));
  let mounted;
  await views.act(async () => { mounted = views.mount(node, 'fix', { item, evaluation: { id: 1, name: 'Support' }, run: { id: 7 } }); });
  try {
    await click(fixButtons(node)[0]);
    await click(await waitFor(() => button(node, 'Start in another checkout')));
    assert.equal(requests.filter(request => request.method === 'POST').length, 0);
    await click(button(node, 'Start checkout sandbox'));
    await click(await waitFor(() => button(node, 'Start fix with OpenAI Codex')));
    const writes = requests.filter(request => request.method === 'POST');
    assert.deepEqual(writes.map(request => request.url), ['/api/projects/1/boot', '/api/sandboxes/fixture/code_sessions']);
    const payload = JSON.parse(writes[1].body);
    assert.equal(payload.previous_code_session_id, undefined);
    assert.equal(payload.fix_item.target, 'ux');
    assert.equal(payload.evaluation_run_id, 7);
    await waitFor(() => node.querySelector('a[href="/interactions/code-41"]'));
    const select = [...node.querySelectorAll('label')].find(label => label.textContent.includes('Fix attempt')).querySelector('select');
    await views.act(async () => { select.value = '12'; select.dispatchEvent(new window.Event('change', { bubbles: true })); });
    assert.ok(node.querySelector('a[href="/interactions/code-12"]'));
    assert.match(node.textContent, /Previous implementation/);
    assert.ok(node.querySelector('a[href="/evaluations/1/runs/8"]'));
    assert.equal(button(node, 'Start in another checkout'), undefined);
  } finally { await views.act(async () => mounted.unmount()); node.remove(); fixes = null; }
});

test('an ended checkout keeps a published branch or pending publish attached to the same fix', async () => {
  for (const pull_request of [{ status: 'failed', head_commit: 'captured' }, { status: 'publishing' }]) {
    requests = [];
    fixes = { project: { id: 1 }, supported: true, sandboxes: [{ ...sandbox, status: 'completed' }], runners: {},
      code_sessions: [{ id: 12, runner: 'codex', fix_item: item, status: 'succeeded', sandbox_session_id: 'fixture', pull_request }] };
    const node = document.body.appendChild(document.createElement('div'));
    let mounted;
    await views.act(async () => { mounted = views.mount(node, 'fix', { item, evaluation: { id: 1 }, run: { id: 7 } }); });
    try {
      await click(fixButtons(node)[0]);
      await waitFor(() => node.querySelector('a[href="/interactions/code-12"]'));
      assert.equal(button(node, 'Start in another checkout'), undefined);
      assert.equal(requests.filter(request => request.method === 'POST').length, 0);
    } finally { await views.act(async () => mounted.unmount()); node.remove(); fixes = null; }
  }
});

test('a sign-in that completes without a Claude subscription stops polling and says why', async () => {
  requests = []; login = { status: 'disconnected', logged_in: false }; afterCode = { status: 'completed', logged_in: false, auth_method: null };
  const node = document.body.appendChild(document.createElement('div')); let mounted;
  await views.act(async () => { mounted = views.mount(node, 'settings', {}); });
  try {
    await click(await waitFor(() => button(node, 'Sign in with your Claude subscription')));
    const input = await waitFor(() => node.querySelector('input[placeholder="Paste the code from Claude"]'));
    await views.act(async () => {
      Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set.call(input, 'one-use-fixture');
      input.dispatchEvent(new window.Event('input', { bubbles: true }));
    });
    await click(button(node, 'Complete connection'));
    await waitFor(() => /not with a Claude subscription/.test(node.textContent));
    const polls = requests.filter((request) => request.method === 'GET' && request.url.endsWith('/claude_login')).length;
    await views.act(() => new Promise((resolve) => setTimeout(resolve, 1500)));
    assert.equal(requests.filter((request) => request.method === 'GET' && request.url.endsWith('/claude_login')).length, polls);
    assert.ok(button(node, 'Start sign-in again'));
  } finally { await views.act(async () => mounted.unmount()); node.remove(); afterCode = null; }
});
