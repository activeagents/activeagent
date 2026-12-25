import assert from 'node:assert/strict';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { buildSync } from 'esbuild';
import { JSDOM } from 'jsdom';
import { dashboardViewPath, matchDashboardRoute } from '../utils/dashboardRoutes.mjs';

const script = buildSync({
  entryPoints: [fileURLToPath(new URL('../index.jsx', import.meta.url))],
  bundle: true, write: false, format: 'iife', define: { 'process.env.NODE_ENV': '"production"' },
}).outputFiles[0].text;
const agent = { id: 9, name: 'Library agent' };
const project = { id: 2, name: 'Library', target_agent: agent, sandbox_state: 'ready' };
const exploration = { id: 3, project_id: 2, agent_run_id: 4, status: 'review', source: 'explorer' };
const candidate = {
  id: 5, prompt: 'Which books can I renew?', verdict: 'answerable', state: 'proposed',
  expectations: { tools: ['list_loans'] },
};

function mount(t, { path = '', layout = 'explorer', meta = {}, responses = {} } = {}) {
  const base = '/admin/agents';
  const { window } = new JSDOM('<div id="active-agent-dashboard"></div>', {
    url: `http://localhost${base}${path}`, runScripts: 'outside-only', pretendToBeVisual: true,
  });
  t.after(() => window.close());
  const { document } = window;
  document.querySelector('div').dataset.props = JSON.stringify({ mountPath: base, meta, user: { name: 'Reviewer' } });
  if (layout) window.localStorage.setItem('dashboard-layout', layout);
  window.WebSocket = class { addEventListener() {} close() {} };
  window.HTMLElement.prototype.scrollIntoView = () => {};
  const api = {
    '/projects': { projects: [project] },
    '/explorations?project_id=2': { explorations: [exploration] },
    '/explorations/3': { exploration, candidates: [candidate], target_agent: agent },
    '/sessions/run/4/timeline': { timeline: { session: { trace_ids: ['trace-a'] } } },
    '/agents/9': { agent: { ...agent, instructions: '', tools: [] } },
    ...responses,
  };
  const requests = [];
  window.fetch = async (url, init) => {
    requests.push(`${init?.method || 'GET'} ${url}`);
    const value = api[url.slice((base + '/api').length)] ?? {};
    return { ok: value !== false, json: async () => value };
  };
  window.eval(script);
  const find = (selector) => document.querySelector(selector);
  const button = (name) => [...document.querySelectorAll('button')].find((el) => el.textContent.trim() === name);
  return { window, api, requests, button, find };
}

async function until(check) {
  for (let attempt = 0; attempt < 150; attempt++) {
    const result = check();
    if (result) return result;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  assert.fail(`Timed out waiting for ${check}`);
}

test('only Explorer takes over the root and gives Agents a distinct path', () => {
  const features = { explorerLayout: true, assistantEnabled: false };
  assert.equal(matchDashboardRoute('/').view, 'list');
  assert.equal(dashboardViewPath('explore'), null);
  assert.equal(dashboardViewPath('list'), '');
  assert.equal(matchDashboardRoute('/', features).view, 'explore');
  assert.equal(dashboardViewPath('list', { features }), '/agents');
  assert.equal(matchDashboardRoute('/agents', features).view, 'list');
  assert.equal(matchDashboardRoute('/assistant', features).view, 'list');
  assert.equal(matchDashboardRoute('/projects/8', features).view, 'projects');
});

test('switching layouts in Settings keeps the mount and restores Classic', async (t) => {
  const { window, button, find, requests } = mount(t, { path: '/settings', layout: null });
  (await until(() => button('Explorer first'))).click();
  await until(() => find('.aa-explorer-layout'));
  assert.equal(window.localStorage.getItem('dashboard-layout'), 'explorer');
  assert.equal(window.location.pathname, '/admin/agents/settings');
  button('Classic').click();
  await until(() => !find('.aa-explorer-layout'));
  assert.equal(window.localStorage.getItem('dashboard-layout'), 'classic');
  assert.ok(!requests.some((url) => url.endsWith('/projects')));
});

test('a finding opens its run, review and editable agent prompt without submitting anything', async (t) => {
  const { window, requests, find, button } = mount(t);
  await until(() => find('.aa-explore-finding'));
  assert.ok(requests.includes('GET /admin/agents/api/explorations?project_id=2'));
  assert.match(find('.aa-explore-evidence').textContent, /No browser recording/);
  button('Trace').click();
  await until(() => button('Open trace trace-a'));
  button('Eval').click();
  await until(() => find('[data-testid="exploration-accept-run"]'));
  button('Replay').click();
  (await until(() => button('Try agent'))).click();
  await until(() => find('textarea')?.value === candidate.prompt);
  assert.equal(window.location.pathname, '/admin/agents/agents/9/run');
  assert.equal(window.location.search, '');
  assert.ok(requests.every((request) => request.startsWith('GET ')));
});

test('reviewing an accepted finding opens its saved evaluation without starting another run', async (t) => {
  const evaluation = { id: 17, name: 'Library loans', scenario_suite: true };
  const { window, button, find, requests } = mount(t, { responses: {
    '/explorations/3': {
      exploration, evaluation, target_agent: agent,
      candidates: [{ ...candidate, state: 'accepted' }],
    },
    '/evaluations': { evaluations: [evaluation] },
    '/evaluations/17': { evaluation: { ...evaluation, runs: [], scenarios: [] } },
  } });
  (await until(() => button('Review all in Eval'))).click();
  const checkbox = await until(() => find('[aria-label="Accept candidate 5"]'));
  assert.ok(checkbox.disabled);
  assert.equal(checkbox.checked, false);
  // jsdom lacks CSS.escape. The linked card selector here uses a numeric ID.
  window.CSS ??= { escape: String };
  button('Open evaluation').click();
  await until(() => requests.includes('GET /admin/agents/api/evaluations/17'));
  await until(() => find('[data-evaluation-id="17"]')?.textContent.includes(evaluation.name));
  assert.equal(window.location.pathname, '/admin/agents/evaluations/17');
  assert.ok(requests.every((request) => request.startsWith('GET ')));
});

test('the assistant receives a draft with expected tools only after an explicit click', async (t) => {
  const { button, find, requests } = mount(t);
  (await until(() => button('Suggest a draft'))).click();
  const draft = await until(() => find('#assistant-question'));
  assert.ok(draft.value.includes(candidate.prompt));
  assert.match(draft.value, /list_loans/);
  assert.ok(requests.every((request) => request.startsWith('GET ')));
});

test('disabled features do not expose launch actions or draft suggestions', async (t) => {
  const { button, find } = mount(t, { meta: { assistantEnabled: false, executionEnabled: false } });
  await until(() => find('.aa-explore-finding'));
  for (const action of ['Explore app', 'Ask ActiveAgents', 'Try agent', 'Suggest a draft']) {
    assert.equal(button(action), undefined);
  }
  button('Eval').click();
  await until(() => find('[data-testid="exploration-review"]'));
  assert.equal(find('[data-testid="exploration-accept-run"]'), null);
});

test('retrying a project load can recover into first-time setup', async (t) => {
  const { api, button, requests } = mount(t, { responses: { '/projects': false } });
  const retry = await until(() => button('Retry'));
  api['/projects'] = { projects: [] };
  retry.click();
  await until(() => button('New project'));
  assert.ok(!requests.some((url) => url.includes('/api/explorations')));
});

test('opening setup is read-only, starting explicitly opens live review', async (t) => {
  const running = { ...exploration, id: 8, status: 'running' };
  const { button, find, requests } = mount(t, { responses: {
    '/explorations?project_id=2': { explorations: [] },
    '/projects/2/explorations': { exploration: running },
    '/explorations/8': { exploration: running, candidates: [], target_agent: agent },
  } });
  (await until(() => button('Explore app'))).click();
  const start = await until(() => find('[data-testid="explorer-start-button"]'));
  assert.ok(requests.every((request) => request.startsWith('GET ')));
  start.click();
  await until(() => button('View live browser'));
  assert.ok(find('[data-testid="exploration-stop"]'));
  assert.equal(button('Explore app'), undefined);
  assert.deepEqual(requests.filter((url) => url.startsWith('POST')), ['POST /admin/agents/api/projects/2/explorations']);
});

test('switching findings seeks to each offset in the same recording', async (t) => {
  const first = '2026-01-01T12:00:00Z';
  const choices = [1, 2].map((id) => ({
    ...candidate, id, provenance: { recording_id: 6, range: { from_ms: id * 1000 } },
  }));
  const { window, find } = mount(t, { responses: {
    '/explorations/3': { exploration, candidates: choices, target_agent: agent },
    '/session_recordings/6/timeline': { timeline: { recordings: [{
      id: 6, created_at: first, rrweb: { event_count: 2, first_at: first, last_at: '2026-01-01T12:00:05Z' },
    }] } },
  } });
  const position = () => find('[aria-label="Recording position"]')?.value;
  await until(() => position() === '1000');
  const select = find('[aria-label="Finding"]');
  select.value = '2';
  select.dispatchEvent(new window.Event('change', { bubbles: true }));
  await until(() => position() === '2000');
});
