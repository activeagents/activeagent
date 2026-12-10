import assert from 'node:assert/strict';
import test, { before, after, afterEach } from 'node:test';
import { build } from 'esbuild';
import { JSDOM } from 'jsdom';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
  EXHAUSTED_CODES,
  PAUSE_REASON_CODES,
  POLICY_PERMISSION_SENTENCE,
  exhaustedSentence,
  pauseReasonSentence,
  refusalSentence,
} from '../utils/traceEvaluations.mjs';

// An evaluation's trace grading policy panel, and the evaluation form's
// tool-call field, against a stubbed fetch.

const output = fileURLToPath(new URL(`../node_modules/.cache/trace-policy-${process.pid}.mjs`, import.meta.url));
let view, window, container, root;
let calls = [];
let respond = () => ({ status: 200, body: {} });

const DIGEST = '9f2c1a7b3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8';
const POLICY_PATH = '/api/evaluations/3/trace_policy';

const NO_PROVIDER = 'No provider has credentials for the judge (add a provider API key in Settings)';

// The readiness of a rules-only evaluation on a dashboard with no provider
// key: the judge is not needed, and, with no provider, neither ready nor
// priced.
const readiness = (overrides = {}) => ({
  refusal: null, evaluation_archived: false, judge_calls_per_trace: 0,
  judge: { needed: false, ready: false, provider: null, model: null, model_source: null, priced: false, credentials: null, reason: NO_PROVIDER },
  actions: ['reply', 'title'], recent_reported: 412,
  inline_queue: false, open_ingest: false, trigger_installed: true, match_stale: false,
  ...overrides,
});

// A judge the evaluation asks, ready on the account's own key, with a price.
const readyJudge = (overrides = {}) => ({
  needed: true, ready: true, provider: 'anthropic', model: 'claude-haiku-4-5', model_source: 'evaluation', priced: true, credentials: 'owner', reason: null,
  ...overrides,
});

const savedPolicy = (overrides = {}) => ({
  id: 2, evaluation_id: 3, agent_id: 7, agent_action: null, state: 'disabled', pause_reason: null,
  grade_fraction: '0.1', judge_call_cap: 200, cost_cap_usd: null, result_cap: 1000, cap_period: 'day',
  period: { started_at: '2026-12-03T00:00:00Z', ends_at: '2026-12-04T00:00:00Z', judge_calls: 37, unpriced_calls: 0, cost_usd: '0.0148', results: 37, exhausted: null },
  activated_at: null, deactivated_at: null, provider_ack_at: null, open_ingest_ack_at: null,
  pending_results: 0, updated_by_id: 5, updated_at: '2026-12-02T09:14:00Z',
  ...overrides,
});

const policyBody = ({ policy = savedPolicy(), ready = {}, permissions = { manage_evaluation_policies: true } } = {}) => ({
  available: true, policy, readiness: readiness(ready), version: DIGEST, project: { id: 1, name: 'Support' }, permissions,
});

// A server that keeps one policy and applies each PUT to it, answering with
// the GET body.
const policyServer = (initial) => {
  let body = initial;
  return (url, init = {}) => {
    if (url !== POLICY_PATH) return { status: 200, body: {} };
    if ((init.method || 'GET') === 'PUT') {
      const params = JSON.parse(init.body).policy;
      const policy = { ...(body.policy || savedPolicy()) };
      Object.entries(params).forEach(([key, value]) => {
        if (key.startsWith('acknowledge_')) return;
        policy[key] = key === 'grade_fraction' ? String(value) : value;
      });
      body = { ...body, policy };
    }
    return { status: 200, body };
  };
};

before(async () => {
  ({ window } = new JSDOM('<!doctype html><body><div id="root"></div></body>', { url: 'http://localhost/dashboard' }));
  for (const key of ['window', 'document', 'navigator', 'localStorage', 'Event']) Object.defineProperty(globalThis, key, { value: key === 'window' ? window : window[key], configurable: true });
  window.ACTIVE_AGENT_DASHBOARD = { mountPath: '/dashboard' };
  globalThis.IS_REACT_ACT_ENVIRONMENT = true;
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url: String(url), method: init.method || 'GET', body: init.body });
    const answer = await respond(String(url), init);
    if (answer instanceof Error) throw answer;
    return { ok: answer.status >= 200 && answer.status < 300, status: answer.status, json: async () => answer.body };
  };
  const result = await build({ stdin: { contents: `
    import React, { act } from 'react';
    import { createRoot } from 'react-dom/client';
    import TracePolicy from './components/dashboard/evaluations/TracePolicy.jsx';
    import EvaluationForm from './components/dashboard/evaluations/EvaluationForm.jsx';
    export { act };
    const KINDS = { policy: TracePolicy, form: EvaluationForm };
    export function createRootFor(node) { return createRoot(node); }
    export function render(root, kind, props) { root.render(React.createElement(KINDS[kind], props)); }
  `, resolveDir: fileURLToPath(new URL('..', import.meta.url)), loader: 'jsx' }, bundle: true, write: false, platform: 'node', format: 'esm', external: ['react', 'react-dom/client'], logLevel: 'error' });
  mkdirSync(dirname(output), { recursive: true }); writeFileSync(output, result.outputFiles[0].text);
  view = await import(pathToFileURL(output).href);
  container = window.document.getElementById('root');
});

after(async () => { rmSync(output, { force: true }); window.close(); });

afterEach(async () => {
  if (root) await view.act(async () => root.unmount());
  root = null;
  calls = [];
  respond = () => ({ status: 200, body: {} });
});

const mount = async (kind, props) => {
  await view.act(async () => {
    if (!root) root = view.createRootFor(container);
    view.render(root, kind, props);
  });
};
const unmount = async () => { await view.act(async () => root.unmount()); root = null; calls = []; };
const toggleButton = () => container.querySelector('[data-testid="trace-policy"] > button');
const button = (label) => [...container.querySelectorAll('button')].find((node) => node.textContent.trim() === label);
const settle = () => view.act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
const openPanel = async (evaluation = { id: 3 }) => {
  await mount('policy', { evaluation });
  await view.act(async () => toggleButton().click());
  await settle();
};
const press = async (label) => { await view.act(async () => button(label).click()); await settle(); };
const field = (name) => container.querySelector(`[aria-label="${name}"]`);
const type = async (node, value) => {
  const prototype = node.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
  await view.act(async () => {
    Object.getOwnPropertyDescriptor(prototype, 'value').set.call(node, value);
    node.dispatchEvent(new window.Event('input', { bubbles: true }));
  });
};
const choose = async (node, value) => {
  await view.act(async () => {
    node.value = value;
    node.dispatchEvent(new window.Event('change', { bubbles: true }));
  });
};
const puts = () => calls.filter((call) => call.url === POLICY_PATH && call.method === 'PUT').map((call) => JSON.parse(call.body));
const stateBadge = () => container.querySelector('[data-testid="trace-policy-state-badge"]').textContent;
const moveButtons = () => ['Enable', 'Pause', 'Resume', 'Disable'].filter((label) => Boolean(button(label)));

test('closed it fetches nothing; opened it loads once, and says when it is loading, unavailable or failed', async () => {
  let release;
  respond = () => new Promise((resolve) => { release = () => resolve({ status: 200, body: policyBody() }); });
  await mount('policy', { evaluation: { id: 3 } });
  await settle();
  assert.equal(calls.length, 0, 'nothing is fetched before the panel opens');
  assert.equal(toggleButton().getAttribute('aria-expanded'), 'false');
  await view.act(async () => toggleButton().click());
  assert.match(container.textContent, /Loading the trace grading policy…/);
  await view.act(async () => release());
  await settle();
  assert.deepEqual(calls.map((call) => [call.method, call.url]), [['GET', POLICY_PATH]]);
  assert.doesNotMatch(container.textContent, /Loading the trace grading policy…/);
  assert.ok(field('Grade percent'));
  await unmount();

  respond = () => ({ status: 200, body: { available: false } });
  await openPanel();
  assert.match(container.textContent, /Trace evaluation is not set up on this dashboard yet\./);
  assert.equal(Boolean(field('Grade percent')), false);
  await unmount();

  respond = () => new Error('network down');
  await openPanel();
  assert.match(container.querySelector('[role="alert"]').textContent, /Could not load the trace grading policy\./);
  respond = policyServer(policyBody());
  await press('Try again');
  assert.equal(calls.filter((call) => call.url === POLICY_PATH).length, 2, 'Try again fetches again');
  assert.ok(field('Grade percent'));
});

test('a policy never saved shows the defaults, disabled, with Enable', async () => {
  respond = policyServer(policyBody({ policy: null }));
  await openPanel();
  assert.equal(field('Grade percent').value, '10');
  assert.equal(field('Judge calls per period').value, '100');
  assert.equal(field('Period').value, 'day');
  assert.equal(field('Results per period').value, '1000');
  assert.equal(field('Cost cap (USD)').value, '');
  assert.equal(field('Action').value, '');
  assert.deepEqual([...field('Action').querySelectorAll('option')].map((node) => node.textContent), ['Every action', 'reply', 'title']);
  assert.equal(stateBadge(), 'Disabled');
  assert.deepEqual(moveButtons(), ['Enable']);
  assert.equal(Boolean(container.querySelector('[data-testid="trace-policy-period"]')), false, 'no usage before the first save');

  // The first request creates the policy the form shows, not the columns' zeros.
  await press('Enable');
  assert.deepEqual(puts(), [{ policy: { grade_fraction: 0.1, judge_call_cap: 100, cap_period: 'day', result_cap: 1000, state: 'active' } }]);
  assert.equal(stateBadge(), 'Active');
});

test('the buttons follow the state', async () => {
  for (const [state, labels] of [['disabled', ['Enable']], ['active', ['Pause', 'Disable']], ['paused', ['Resume', 'Disable']]]) {
    for (const label of labels) {
      respond = policyServer(policyBody({ policy: savedPolicy({ state }) }));
      await openPanel();
      assert.equal(stateBadge().toLowerCase(), state);
      assert.deepEqual(moveButtons(), labels, `${state} offers ${labels.join(' and ')}`);
      const pauseHelp = container.querySelector('[data-testid="trace-policy-pause-help"]');
      if (state === 'active') assert.match(pauseHelp.textContent, /Traces already queued for grading are dropped, not graded later\./);
      else assert.equal(Boolean(pauseHelp), false);

      const target = { Enable: 'active', Pause: 'paused', Resume: 'active', Disable: 'disabled' }[label];
      await press(label);
      assert.deepEqual(puts(), [{ policy: { state: target } }], `${label} sends its state alone`);
      assert.equal(stateBadge().toLowerCase(), target, 'the panel shows the returned state');
      await unmount();
    }
  }
});

test('settings are sent one at a time', async () => {
  respond = policyServer(policyBody());
  await openPanel();
  assert.equal(button('Save').disabled, true, 'nothing to save yet');

  await type(field('Grade percent'), '25');
  await press('Save');
  assert.deepEqual(puts().at(-1), { policy: { grade_fraction: 0.25 } });
  assert.equal(field('Grade percent').value, '25');

  await type(field('Judge calls per period'), '500');
  await choose(field('Period'), 'month');
  await press('Save');
  assert.deepEqual(puts().at(-1), { policy: { judge_call_cap: 500, cap_period: 'month' } });

  await type(field('Results per period'), '50');
  await press('Save');
  assert.deepEqual(puts().at(-1), { policy: { result_cap: 50 } });

  await type(field('Cost cap (USD)'), '2.5');
  await choose(field('Action'), 'reply');
  await press('Save');
  assert.deepEqual(puts().at(-1), { policy: { cost_cap_usd: 2.5, agent_action: 'reply' } });
  assert.equal(puts().length, 4);
});

test('enabling sends the acknowledgements only when their boxes are ticked', async () => {
  const judge = readyJudge();
  const refuseWithout = (key, code) => (url, init = {}) => {
    if ((init.method || 'GET') === 'PUT' && !JSON.parse(init.body).policy[key]) return { status: 422, body: { error: 'refused', code } };
    return policyServer(policyBody({ ready: { judge, open_ingest: key === 'acknowledge_open_ingest' } }))(url, init);
  };

  respond = refuseWithout('acknowledge_provider_processing', 'acknowledgement_required');
  await openPanel();
  assert.match(container.textContent, /Send the captured answers of sampled traces to anthropic \(claude-haiku-4-5\)/);
  assert.equal(Boolean(field('Enable with an open ingest endpoint')), false, 'the ingest box shows only for an open ingest endpoint');
  const sentence = refusalSentence('acknowledgement_required');
  assert.equal(container.textContent.includes(sentence), false);
  await press('Enable');
  assert.deepEqual(puts(), [{ policy: { state: 'active' } }], 'no acknowledgement without the tick');
  const notice = container.querySelector('[data-testid="trace-policy-notice"]');
  assert.equal(notice.textContent, sentence);
  assert.ok(notice.parentElement.contains(button('Enable')), 'the sentence is beside the button that was refused');
  await view.act(async () => field('Send captured answers to the judge').click());
  await press('Enable');
  assert.deepEqual(puts().at(-1), { policy: { state: 'active', acknowledge_provider_processing: true } });
  assert.equal(stateBadge(), 'Active');
  await unmount();

  respond = refuseWithout('acknowledge_open_ingest', 'open_ingest_acknowledgement_required');
  await openPanel();
  assert.match(container.textContent, /Anyone who can reach this dashboard's ingest endpoint can add traces, spend this budget and choose the text sent to the judge\. Enable anyway/);
  await view.act(async () => field('Send captured answers to the judge').click());
  await press('Enable');
  assert.deepEqual(puts(), [{ policy: { state: 'active', acknowledge_provider_processing: true } }]);
  assert.equal(container.querySelector('[data-testid="trace-policy-notice"]').textContent, refusalSentence('open_ingest_acknowledgement_required'));
  await view.act(async () => field('Enable with an open ingest endpoint').click());
  await press('Enable');
  assert.deepEqual(puts().at(-1), { policy: { state: 'active', acknowledge_provider_processing: true, acknowledge_open_ingest: true } });
});

test('a saved policy shows its usage, when it resets and which cap was reached', async () => {
  respond = policyServer(policyBody({ policy: savedPolicy({ state: 'active' }), ready: { judge: readyJudge(), judge_calls_per_trace: 1 } }));
  await openPanel();
  const period = container.querySelector('[data-testid="trace-policy-period"]').textContent;
  assert.match(period, /37 of 200 judge calls used today/);
  assert.match(period, /resets 00:00 UTC/);
  assert.match(period, /37 of 1,000 results · \$0\.0148 spent/);
  assert.equal(Boolean(container.querySelector('[data-testid="trace-policy-exhausted"]')), false);
  await unmount();

  respond = policyServer(policyBody({ policy: savedPolicy({ state: 'active', cap_period: 'month', period: { ...savedPolicy().period, ends_at: '2027-01-01T00:00:00Z' } }), ready: { judge: readyJudge() } }));
  await openPanel();
  assert.match(container.querySelector('[data-testid="trace-policy-period"]').textContent, /37 of 200 judge calls used this month · resets 2027-01-01 00:00 UTC/);
  await unmount();

  // The same instant written with an offset reads the same.
  respond = policyServer(policyBody({ policy: savedPolicy({ state: 'active', cap_period: 'month', period: { ...savedPolicy().period, ends_at: '2026-12-31T18:00:00-06:00' } }), ready: { judge: readyJudge() } }));
  await openPanel();
  assert.match(container.querySelector('[data-testid="trace-policy-period"]').textContent, /37 of 200 judge calls used this month · resets 2027-01-01 00:00 UTC/);
  await unmount();

  assert.deepEqual(EXHAUSTED_CODES, ['judge_calls', 'results', 'cost', 'cost_unknown']);
  const lines = [];
  for (const exhausted of ['judge_calls', 'results', 'cost', 'cost_unknown']) {
    respond = policyServer(policyBody({ policy: savedPolicy({ state: 'active', period: { ...savedPolicy().period, exhausted } }) }));
    await openPanel();
    const line = container.querySelector('[data-testid="trace-policy-exhausted"]').textContent;
    assert.equal(line, exhaustedSentence(exhausted));
    lines.push(line);
    await unmount();
  }
  assert.equal(new Set(lines).size, 4, 'each cap reads differently');
  assert.match(lines[3], /cost unknown: a judge call could not be priced/i);
});

test('the cost cap reads to the four places it is stored, like the spend beside it', async () => {
  for (const [cap, spent, line] of [['1.2345', '1.234', '$1.2340 spent of $1.2345'], ['0.004', '0.0039', '$0.0039 spent of $0.0040']]) {
    respond = policyServer(policyBody({
      policy: savedPolicy({ state: 'active', cost_cap_usd: cap, period: { ...savedPolicy().period, cost_usd: spent } }),
      ready: { judge: readyJudge() },
    }));
    await openPanel();
    assert.equal(field('Cost cap (USD)').value, String(Number(cap)));
    const period = container.querySelector('[data-testid="trace-policy-period"]').textContent;
    assert.ok(period.endsWith(`37 of 1,000 results · ${line}`), period);
    assert.equal(Boolean(container.querySelector('[data-testid="trace-policy-exhausted"]')), false);
    await unmount();
  }
});

test('a policy the dashboard paused says why and what to fix', async () => {
  assert.deepEqual(PAUSE_REASON_CODES, [
    'judge_unavailable', 'evaluation_incompatible',
    'judge_call_cap_zero', 'judge_on_host_credentials', 'cost_cap_unpriced', 'acknowledgement_required',
  ]);
  for (const reason of ['judge_unavailable', 'evaluation_incompatible']) {
    respond = policyServer(policyBody({ policy: savedPolicy({ state: 'paused', pause_reason: reason }) }));
    await openPanel();
    const line = container.querySelector('[data-testid="trace-policy-pause-reason"]').textContent;
    assert.equal(line, pauseReasonSentence(reason));
    assert.match(line, /then resume\./);
    assert.ok(button('Resume'));
    await unmount();
  }
  assert.match(pauseReasonSentence('judge_unavailable'), /provider key/);
  assert.match(pauseReasonSentence('evaluation_incompatible'), /fix the evaluation/);
});

test('a policy paused because its judge may no longer be asked says what to fix, and can be resumed once it is', async () => {
  const generic = pauseReasonSentence('no_such_reason');
  // Every reason but the last arises after the answers were acknowledged.
  const acknowledged = { provider_ack_at: '2026-12-01T08:00:00Z' };
  const cases = [
    ['judge_call_cap_zero', { ...acknowledged, judge_call_cap: 0 }, /judge call cap was 0.*raise it above 0/],
    ['judge_on_host_credentials', acknowledged, /host's provider credentials.*add a provider API key for the judge's provider or ask the host to allow it/],
    ['cost_cap_unpriced', { ...acknowledged, cost_cap_usd: '2.5' }, /no known price.*pin a priced judge model or remove the cost cap/],
    ['acknowledgement_required', {}, /sent to the judge's provider.*If a box below asks to send captured answers to the judge's provider, tick it/],
  ];
  const sentences = [];
  for (const [reason, settings, words] of cases) {
    // The API still refuses activation for the same reason until it is fixed.
    const refuse = (url, init = {}) => {
      if ((init.method || 'GET') === 'PUT' && !(reason === 'acknowledgement_required' && JSON.parse(init.body).policy.acknowledge_provider_processing)) {
        return { status: 422, body: { error: 'refused', code: reason } };
      }
      return policyServer(policyBody({
        policy: savedPolicy({ state: 'paused', pause_reason: reason, activated_at: '2026-12-01T08:00:00Z', ...settings }),
        ready: { refusal: reason, judge_calls_per_trace: 1, judge: readyJudge(reason === 'judge_on_host_credentials' ? { credentials: 'host' } : {}) },
      }))(url, init);
    };
    respond = refuse;
    await openPanel();
    const line = container.querySelector('[data-testid="trace-policy-pause-reason"]').textContent;
    assert.equal(line, pauseReasonSentence(reason));
    assert.notEqual(line, generic, reason);
    assert.match(line, words);
    assert.match(line, /then resume\.$/);
    sentences.push(line);
    assert.deepEqual(moveButtons(), ['Resume', 'Disable']);

    if (reason === 'acknowledgement_required') {
      // The boxes say it; no second line repeats it, and resuming can confirm it.
      assert.doesNotMatch(container.textContent, /would be refused/);
      await press('Resume');
      assert.equal(container.querySelector('[data-testid="trace-policy-notice"]').textContent, refusalSentence(reason));
      await view.act(async () => field('Send captured answers to the judge').click());
      await press('Resume');
      assert.deepEqual(puts().at(-1), { policy: { state: 'active', acknowledge_provider_processing: true } });
      assert.equal(stateBadge(), 'Active');
    } else {
      assert.match(container.textContent, new RegExp(`Resuming now would be refused: ${refusalSentence(reason).replace(/[.()$]/g, '\\$&')}`));
      assert.doesNotMatch(container.textContent, /Enabling now/);
      assert.equal(Boolean(field('Send captured answers to the judge')), false, 'the answers were already acknowledged');
      await press('Resume');
      assert.equal(container.querySelector('[data-testid="trace-policy-notice"]').textContent, refusalSentence(reason));
    }
    await unmount();
  }
  assert.equal(new Set(sentences).size, cases.length, 'each reason reads differently');
});

test('a pause sentence stays true once its cause is fixed without resuming', async () => {
  // A save never clears pause_reason, so the sentence is still shown after
  // the operator fixed what it names. It must not state the old cause as
  // still holding, nor point at a box the panel no longer shows.
  const acknowledged = { provider_ack_at: '2026-12-01T08:00:00Z' };
  const cases = [
    ['judge_unavailable', acknowledged, { judge: readyJudge() }, /evaluation\. Add a provider key/],
    ['evaluation_incompatible', acknowledged, { judge: readyJudge() }, /can no longer grade/],
    ['judge_call_cap_zero', { ...acknowledged, judge_call_cap: 50 }, { judge: readyJudge() }, /cap is 0/],
    ['judge_on_host_credentials', acknowledged, { judge: readyJudge() }, /would now run/],
    ['cost_cap_unpriced', { ...acknowledged, cost_cap_usd: '2.5' }, { judge: readyJudge() }, /cap is set|has no known price/],
    // The judge criterion was removed: the evaluation is rules-only, and no box asks for the acknowledgement.
    ['acknowledgement_required', {}, {}, /now asks|nobody has confirmed|Tick the box below/],
  ];
  for (const [reason, settings, ready, stale] of cases) {
    respond = policyServer(policyBody({
      policy: savedPolicy({ state: 'paused', pause_reason: reason, activated_at: '2026-12-01T08:00:00Z', ...settings }),
      ready: { refusal: null, ...ready },
    }));
    await openPanel();
    const line = container.querySelector('[data-testid="trace-policy-pause-reason"]').textContent;
    assert.equal(line, pauseReasonSentence(reason));
    assert.doesNotMatch(line, stale, reason);
    assert.match(line, /\bIf\b/, `${reason}: what to do is asked only if the cause still holds`);
    assert.match(line, /then resume\.$/);
    assert.doesNotMatch(container.textContent, /would be refused/, reason);
    assert.equal(Boolean(field('Send captured answers to the judge')), false, reason);
    await press('Resume');
    assert.deepEqual(puts().at(-1), { policy: { state: 'active' } });
    assert.equal(stateBadge(), 'Active');
    await unmount();
  }
});

test('each readiness problem is its own warning line', async () => {
  const cases = [
    [{ open_ingest: true }, 'open_ingest', /ingest endpoint takes traces without a key/],
    [{ inline_queue: true }, 'inline_queue', /Jobs run inline/],
    [{ evaluation_archived: true }, 'evaluation_archived', /archived/],
    // With no provider there is no model to price: only the judge not being ready is named.
    [{ judge: { ...readiness().judge, needed: true } }, 'judge_not_ready', /The judge is not ready: No provider has credentials for the judge/],
    [{ judge: readyJudge({ credentials: 'host' }) }, 'judge_on_host_credentials', /runs on the provider key in this dashboard's configuration/],
    [{ judge: readyJudge({ model: 'unpriced-model', priced: false }) }, 'judge_unpriced', /unpriced-model\) has no known price/],
    [{ recent_reported: 0 }, 'recent_reported', /None of this agent's last 500 traces was reported by an application\. Dashboard runs are not graded automatically/],
    [{ trigger_installed: false }, 'trigger_installed', /never reach automatic grading/],
    [{ match_stale: true }, 'match_stale', /The agent's class name changed\. Save the policy to follow it/],
  ];
  for (const [ready, key, words] of cases) {
    respond = policyServer(policyBody({ ready }));
    await openPanel();
    const lines = [...container.querySelectorAll('[data-warning]')];
    assert.deepEqual(lines.map((node) => node.getAttribute('data-warning')), [key], `${key} alone`);
    assert.match(lines[0].textContent, words);
    if (key === 'match_stale') {
      // Saving with nothing changed is what makes the policy follow the new name.
      assert.equal(button('Save').disabled, false);
      await press('Save');
      assert.deepEqual(puts(), [{ policy: {} }]);
    }
    await unmount();
  }

  respond = policyServer(policyBody());
  await openPanel();
  assert.equal(container.querySelectorAll('[data-warning]').length, 0, 'a ready evaluation has no warnings');
  await unmount();

  // Only a multi-tenant dashboard has accounts whose own keys the host's
  // differ from.
  window.ACTIVE_AGENT_DASHBOARD = { mountPath: '/dashboard', meta: { multiTenant: true } };
  try {
    respond = policyServer(policyBody({ ready: { judge: readyJudge({ credentials: 'host' }) } }));
    await openPanel();
    const line = container.querySelector('[data-warning="judge_on_host_credentials"]').textContent;
    assert.match(line, /The judge \(anthropic claude-haiku-4-5\) runs on the host's provider credentials, not this account's\./);
  } finally {
    window.ACTIVE_AGENT_DASHBOARD = { mountPath: '/dashboard' };
  }
});

test('a never-saved policy names only the refusals the first Enable would meet', async () => {
  // Before the first save the API decides the refusal for a policy with a
  // judge call cap of 0; the form sends 100.
  const firstEnable = readiness({
    refusal: 'judge_call_cap_zero', judge_calls_per_trace: 1, actions: [], recent_reported: 412,
    judge: readyJudge({ model: null, model_source: 'provider_default', priced: false }),
  });
  respond = policyServer({ ...policyBody({ policy: null }), readiness: firstEnable });
  await openPanel();
  assert.doesNotMatch(container.textContent, /Enabling now would be refused/);
  await type(field('Judge calls per period'), '0');
  assert.match(container.textContent, new RegExp(`Enabling now would be refused: ${refusalSentence('judge_call_cap_zero').replace(/[.()]/g, '\\$&')}`));
  await unmount();

  // A saved policy's own cap of 0 is named as it is.
  respond = policyServer({ ...policyBody({ policy: savedPolicy({ judge_call_cap: 0 }) }), readiness: firstEnable });
  await openPanel();
  assert.match(container.textContent, /Enabling now would be refused: The judge call cap is 0/);
  await unmount();

  // The judge cannot be asked: the line says why, as the API does.
  respond = policyServer({ ...policyBody({ policy: null }), readiness: readiness({ refusal: 'judge_unavailable', judge_calls_per_trace: 1, judge: { ...readiness().judge, needed: true } }) });
  await openPanel();
  assert.match(container.textContent, /Enabling now would be refused: The evaluation asks the judge, and the judge cannot be asked: No provider has credentials for the judge \(add a provider API key in Settings\)\./);
  assert.doesNotMatch(container.textContent, /No judge is configured/);
});

test('without permission the form is read-only and says so', async () => {
  respond = policyServer(policyBody({ permissions: { manage_evaluation_policies: false } }));
  await openPanel();
  assert.equal(container.querySelector('[data-testid="trace-policy-permission"]').textContent, POLICY_PERMISSION_SENTENCE);
  for (const name of ['Grade percent', 'Judge calls per period', 'Period', 'Cost cap (USD)', 'Results per period', 'Action']) {
    assert.equal(field(name).disabled, true, name);
  }
  assert.equal(button('Enable').disabled, true);
  assert.equal(button('Save').disabled, true);
});

test('a refused save shows its sentence beside Save', async () => {
  respond = (url, init = {}) => ((init.method || 'GET') === 'PUT'
    ? { status: 403, body: { error: 'Forbidden', permission: 'manage_evaluation_policies' } }
    : { status: 200, body: policyBody() });
  await openPanel();
  await type(field('Grade percent'), '25');
  await press('Save');
  const notice = container.querySelector('[data-testid="trace-policy-notice"]');
  assert.equal(notice.textContent, POLICY_PERMISSION_SENTENCE);
  assert.ok(notice.parentElement.contains(button('Save')));
  assert.equal(field('Grade percent').value, '25', 'the edit is kept');
  await unmount();

  respond = (url, init = {}) => ((init.method || 'GET') === 'PUT'
    ? { status: 422, body: { error: 'invalid', code: 'invalid', errors: ['Judge call cap must be at most 1000000'] } }
    : { status: 200, body: policyBody() });
  await openPanel();
  await type(field('Judge calls per period'), '2000000');
  await press('Save');
  assert.match(container.querySelector('[data-testid="trace-policy-notice"]').textContent, /Some values are not valid: Judge call cap must be at most 1000000\./);
  await unmount();

  respond = (url, init = {}) => ((init.method || 'GET') === 'PUT'
    ? { status: 422, body: { error: 'incompatible', code: 'incompatible', detail: 'scenario_suite' } }
    : { status: 200, body: policyBody() });
  await openPanel();
  await press('Enable');
  assert.equal(container.querySelector('[data-testid="trace-policy-notice"]').textContent,
    `${refusalSentence('incompatible')} ${refusalSentence('scenario_suite')}`);
  await unmount();

  // A judge that cannot be asked, though one is configured: the reason the
  // API gives is the fix.
  respond = (url, init = {}) => ((init.method || 'GET') === 'PUT'
    ? { status: 422, body: { error: 'The evaluation asks the judge, and the judge cannot be asked.', code: 'judge_unavailable', detail: 'A judge signed in through a local CLI does not grade saved traces' } }
    : { status: 200, body: policyBody({ ready: { judge: readyJudge() } }) });
  await openPanel();
  await view.act(async () => field('Send captured answers to the judge').click());
  await press('Enable');
  assert.equal(container.querySelector('[data-testid="trace-policy-notice"]').textContent,
    'The evaluation asks the judge, and the judge cannot be asked: A judge signed in through a local CLI does not grade saved traces.');
});

test('a rules-only evaluation shows no judge budget', async () => {
  const policy = savedPolicy({ state: 'active', judge_call_cap: 0, period: { ...savedPolicy().period, judge_calls: 0, cost_usd: '0.0', results: 4 } });
  respond = policyServer(policyBody({ policy }));
  await openPanel();
  const period = container.querySelector('[data-testid="trace-policy-period"]').textContent;
  assert.doesNotMatch(period, /judge calls/);
  assert.doesNotMatch(period, /spent/);
  assert.match(period, /resets 00:00 UTC/);
  assert.match(period, /4 of 1,000 results/);
});

test('a second press while a change is in flight sends nothing, and an answer after unmount is dropped', async () => {
  let release;
  respond = (url, init = {}) => {
    if ((init.method || 'GET') !== 'PUT') return { status: 200, body: policyBody() };
    return new Promise((resolve) => { release = () => resolve({ status: 200, body: policyBody({ policy: savedPolicy({ state: 'active' }) }) }); });
  };
  await openPanel();
  await view.act(async () => { button('Enable').click(); button('Enable').click(); });
  assert.equal(puts().length, 1);
  assert.equal(button('Enable').disabled, true, 'disabled while saving');
  await view.act(async () => release());
  await settle();
  assert.equal(stateBadge(), 'Active');

  await press('Pause');
  assert.equal(puts().length, 2);
  await view.act(async () => root.unmount());
  root = null;
  await view.act(async () => release());
  await settle();
  assert.equal(puts().length, 2);
});

test('the panel names the version of the evaluation it grades against', async () => {
  respond = policyServer(policyBody());
  await openPanel();
  const version = container.querySelector('[data-testid="trace-policy-version"]').textContent;
  assert.equal(version, DIGEST.slice(0, 12));
  assert.equal(version.length, 12);
});

// The evaluation form's "Must call tool" field.
const formProps = { agents: [{ id: 1, name: 'SupportAgent' }], agentId: 1, judgeProvider: 'anthropic', modelProviders: ['anthropic'] };
const toolField = () => {
  const label = [...container.querySelectorAll('label')].find((node) => node.textContent.startsWith('Must call tool'));
  return label ? container.querySelector(`#${CSS.escape(label.htmlFor)}`) : null;
};
const submitted = () => {
  const call = calls.filter((entry) => entry.url === '/api/evaluations' && entry.method === 'POST').at(-1);
  return call ? JSON.parse(call.body).evaluation : null;
};
const submit = async () => {
  await view.act(async () => container.querySelector('form').dispatchEvent(new window.Event('submit', { bubbles: true, cancelable: true })));
  await settle();
};

test('the evaluation form can require a tool call, except on a suite or a judge-defined evaluation', async () => {
  globalThis.CSS ||= { escape: (value) => String(value).replace(/[^a-zA-Z0-9_-]/g, (character) => `\\${character}`) };
  respond = () => ({ status: 200, body: {} });
  await mount('form', formProps);
  await settle();
  assert.ok(toolField(), 'the field is offered');
  assert.match(container.textContent, /Scored when a saved trace is graded\. A run over recorded generations skips it\./);
  const contains = [...container.querySelectorAll('input[type="text"]')].find((node) => node.placeholder === 'e.g. password reset');
  await type(contains, 'shipped');
  await type(toolField(), '  lookup_order ');
  await submit();
  const criteria = submitted().criteria;
  assert.ok(criteria.some((criterion) => criterion.type === 'contains' && criterion.config.pattern === 'shipped'));
  assert.deepEqual(criteria.filter((criterion) => criterion.type === 'tool_called'),
    [{ key: 'calls_lookup_order', type: 'tool_called', config: { tool: 'lookup_order' } }]);
  await unmount();

  await mount('form', formProps);
  await settle();
  await type([...container.querySelectorAll('input[type="text"]')].find((node) => node.placeholder === 'e.g. password reset'), 'shipped');
  await submit();
  assert.equal(submitted().criteria.some((criterion) => criterion.type === 'tool_called'), false, 'left blank, nothing is sent');
  await unmount();

  await mount('form', formProps);
  await settle();
  await type(toolField(), 'lookup_order');
  await type(container.querySelector('textarea'), 'Where is my order?');
  assert.equal(Boolean(toolField()), false, 'a suite is not offered the field');
  await submit();
  assert.equal(submitted().criteria.some((criterion) => criterion.type === 'tool_called'), false, 'nor sends the criterion');
  await unmount();

  await mount('form', formProps);
  await settle();
  await type(toolField(), 'lookup_order');
  const kind = [...container.querySelectorAll('select')].find((node) => [...node.options].some((option) => option.value === 'judge_defined'));
  await choose(kind, 'judge_defined');
  assert.equal(Boolean(toolField()), false, 'a judge-defined evaluation is not offered the field');
  await submit();
  assert.deepEqual(submitted().criteria, []);
});
