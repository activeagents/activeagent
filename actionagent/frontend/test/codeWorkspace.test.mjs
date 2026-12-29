import assert from 'node:assert/strict';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import test, { after, before, beforeEach } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';

// A code conversation's workspace mounted in jsdom against a stubbed API and
// driven through clicks. jsdom lays nothing out, so the workspace's width is
// stubbed: `layoutWidth` normally, and the screen's while it is expanded.

const root = fileURLToPath(new URL('..', import.meta.url));
const bundlePath = fileURLToPath(new URL(`../node_modules/.cache/code-workspace-${process.pid}.mjs`, import.meta.url));
const SCREEN_WIDTH = 1400;

const conversation = {
  id: 1, display_name: 'Fix the login page', origin: 'project', runner: 'claude_code', model: 'sample', status: 'succeeded',
  sandbox_session_id: 's-1', sandbox_status: 'ready', browser: null, turn_count: 1,
  turns: [{ id: 11, turn_index: 0, status: 'succeeded', prompt: 'Fix it', events: [], events_offset: 0, diff_stat: { files: 1, additions: 1, deletions: 0 } }],
};

let window;
let dashboard;
let responses;
let layoutWidth;
let container;
let reactRoot;

before(async () => {
  ({ window } = new JSDOM('<!doctype html><html><body></body></html>', { url: 'http://localhost/interactions/code-1' }));
  for (const key of ['window', 'document', 'navigator', 'localStorage', 'CustomEvent', 'Event']) {
    Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true, writable: true });
  }
  window.matchMedia = () => ({ matches: true, addEventListener() {}, removeEventListener() {} });
  window.HTMLElement.prototype.scrollIntoView = () => {};
  window.Element.prototype.getBoundingClientRect = function rect() {
    const width = this.closest('[data-expanded]') ? SCREEN_WIDTH : layoutWidth;
    return { top: 0, left: 0, bottom: 600, right: width, width, height: 600 };
  };
  globalThis.requestAnimationFrame = (callback) => setTimeout(callback, 0);
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  globalThis.fetch = async (url) => {
    const entry = responses[url];
    if (!entry) return { ok: false, status: 404, json: async () => ({}) };
    return typeof entry === 'function' ? entry() : { ok: true, status: 200, json: async () => entry };
  };

  const { outputFiles } = await build({
    stdin: {
      contents: `
        import React, { act } from 'react';
        import { createRoot } from 'react-dom/client';
        import { ThemeProvider } from './contexts/ThemeContext.jsx';
        import CodeInteraction from './components/dashboard/interactions/CodeInteraction.jsx';

        import ChangesView from './components/dashboard/ChangesView.jsx';

        export { act, ChangesView };
        export function mount(container, props, component = CodeInteraction) {
          const reactRoot = createRoot(container);
          reactRoot.render(React.createElement(ThemeProvider, null, React.createElement(component, props)));
          return reactRoot;
        }
      `,
      resolveDir: root,
      loader: 'jsx',
    },
    bundle: true,
    write: false,
    format: 'esm',
    platform: 'node',
    external: ['react', 'react-dom', 'react-dom/client', '@rails/actioncable'],
    logLevel: 'error',
  });
  mkdirSync(dirname(bundlePath), { recursive: true });
  writeFileSync(bundlePath, outputFiles[0].text);
  dashboard = await import(pathToFileURL(bundlePath).href);
});

after(() => rmSync(bundlePath, { force: true }));

beforeEach(() => {
  window.localStorage.clear();
  window.localStorage.setItem('dashboard-theme', 'light');
  window.history.replaceState(null, '', '/interactions/code-1');
  responses = { '/api/interactions/code-1': { interaction: conversation } };
});

async function open(width) {
  layoutWidth = width;
  container = window.document.createElement('div');
  window.document.body.replaceChildren(container);
  await dashboard.act(async () => { reactRoot = dashboard.mount(container, { rootId: 1 }); });
  await dashboard.act(async () => {});
  return container.querySelector('[data-testid="code-interaction"]');
}

const close = () => dashboard.act(async () => reactRoot.unmount());
const button = (label, within = container) => [...within.querySelectorAll('button')].find(b => b.getAttribute('aria-label') === label || b.textContent.trim() === label);
const click = (element) => dashboard.act(async () => { element.dispatchEvent(new window.MouseEvent('click', { bubbles: true })); });
const resize = () => dashboard.act(async () => { window.dispatchEvent(new window.Event('resize')); });

test('the side panel is opt-in: a conversation opens on its chat alone', async () => {
  const workspace = await open(1200);
  assert.equal(workspace.querySelector('.aa-chat').hidden, false);
  assert.equal(workspace.querySelector('.aa-inspector').hidden, true);
  assert.equal(workspace.querySelector('[role="separator"]'), null);

  await click(button('Context'));
  assert.equal(workspace.querySelector('.aa-inspector').hidden, false);
  assert.match(window.location.search, /pane=context/);
  await close();
});

test('full screen from the one-view layout stays open when the workspace becomes as wide as the screen', async () => {
  const workspace = await open(600);
  assert.ok(workspace.querySelector(':scope > nav'), 'the narrow layout has its view switcher on top');

  await click(button('Full screen'));
  assert.ok(workspace.hasAttribute('data-expanded'));
  // Expanded, the workspace measures as wide as the screen.
  await resize();
  assert.ok(workspace.hasAttribute('data-expanded'), 'still expanded after it is measured again');
  assert.ok(button('Exit full screen'), 'and the control that leaves full screen is still there');
  assert.ok(workspace.querySelector(':scope > nav'));

  await click(button('Exit full screen'));
  await resize();
  assert.equal(workspace.hasAttribute('data-expanded'), false);
  assert.ok(button('Full screen'));
  await close();
});

test('a wide workspace lays chat and the side panel out together once it is not pinned', async () => {
  const workspace = await open(1200);
  await click(button('Changes'));
  assert.equal(workspace.querySelector(':scope > nav'), null);
  assert.ok(workspace.querySelector('[role="separator"]'));
  await close();
});

test('the Changes tab says so, in its own words, when the answer is not JSON', async () => {
  responses['/api/sandboxes/s-1/code_sessions/11?after=1000000000'] = () => ({
    ok: false, status: 502, json: async () => { throw new SyntaxError('Unexpected token < in JSON at position 0'); },
  });
  const workspace = await open(1200);
  await click(button('Changes'));
  await dashboard.act(async () => {});
  const alert = workspace.querySelector('.aa-snapshot [role="alert"]');
  assert.match(alert.textContent, /Could not load changes\./);
  assert.doesNotMatch(alert.textContent, /Unexpected token/);
  await close();
});

test('the browser view is mounted only while it is shown', async () => {
  const workspace = await open(1200);
  const browser = workspace.querySelector('[data-testid="code-interaction-browser"]');
  assert.equal(browser.textContent, '');

  await click(button('Browser'));
  assert.match(browser.textContent, /The browser is not running/);
  await click(button('Context'));
  assert.equal(browser.textContent, '', 'leaving the Browser tab unmounts the view, on any width');
  await close();

  const narrow = await open(600);
  await click(button('Browser'));
  await click(button('Chat'));
  assert.equal(narrow.querySelector('[data-testid="code-interaction-browser"]').textContent, '');
  await close();
});

test('a meter whose current size is unknown shows the last known request, and says so', async () => {
  const reported = { type: 'assistant', message: { id: 'a', model: 'sample', content: [], usage: { input_tokens: 100000 } } };
  const result = { type: 'result', subtype: 'success', modelUsage: { sample: { contextWindow: 200000 } } };
  responses['/api/interactions/code-1'] = { interaction: { ...conversation, turns: [
    { ...conversation.turns[0], events: [reported, result] },
    { id: 12, turn_index: 1, status: 'succeeded', prompt: 'Go on', events_offset: 0, events: [{ type: 'system', subtype: 'compact_boundary' }] },
  ] } };
  const workspace = await open(1200);
  await click(button('Context'));
  const context = workspace.querySelector('.aa-context');
  assert.match(context.querySelector('h3').textContent, /Last known request/);
  assert.match(context.querySelector('.aa-usage').textContent, /50%/);
  assert.ok(context.querySelector('.aa-usage').hasAttribute('data-stale'));
  assert.match(context.querySelector('[role="status"]').textContent, /compacted since, so its current size is unknown\. Showing request #1\./);
  await close();
});

test('stacked review follows manual scrolling and reselecting a file returns to its header', async () => {
  container = document.createElement('div');
  document.body.replaceChildren(container);
  const files = ['one.rb', 'two.rb', 'three.rb'].map(path => ({ path, diff: '@@ -1 +1 @@\n-a\n+b' }));
  await dashboard.act(async () => {
    reactRoot = dashboard.mount(container, { files, stacked: true }, dashboard.ChangesView);
  });
  const stack = container.querySelector('.aa-stack');
  const rows = container.querySelectorAll('.aa-file-list button');
  [...stack.children].forEach((section, i) => {
    section.getBoundingClientRect = () => ({ top: i * 500 - stack.scrollTop, bottom: (i + 1) * 500 - stack.scrollTop });
  });
  await click(rows[1]);
  assert.equal(stack.scrollTop, 500);
  stack.scrollTop = 740;
  await click(rows[1]);
  assert.equal(stack.scrollTop, 500);
  stack.scrollTop = 1020;
  await dashboard.act(async () => stack.dispatchEvent(new window.Event('scroll')));
  assert.equal(rows[2].getAttribute('aria-current'), 'true');
  assert.equal(stack.scrollTop, 1020);
  await click(button('Previous file'));
  assert.equal(stack.scrollTop, 500);
  await close();
});
