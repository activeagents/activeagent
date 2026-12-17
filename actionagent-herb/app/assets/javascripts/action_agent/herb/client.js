// The page feedback tool: pick an element, write a note about it, and send
// the notes to a code session in the dashboard. It talks to the dashboard's
// own API as the person signed in to it, so everything that API checks
// (ownership, execution, quota) applies here too.

import { buildPrompt } from './prompt.js';
import { describeElement, locationLabel, sourceOf } from './source.js';

const STORE = 'action-agent-herb';
const settings = JSON.parse(document.querySelector('meta[name="action-agent-herb"]')?.content || '{}');
const dashboard = settings.dashboard;

const saved = (() => {
  try {
    return JSON.parse(sessionStorage.getItem(STORE)) || {};
  } catch {
    return {};
  }
})();

const state = {
  open: false,
  picking: false,
  draft: null,
  notes: saved.notes || [],
  sandboxId: saved.sandboxId || '',
  runner: 'claude_code',
  workspace: null,
  loadError: null,
  sending: false,
  error: null,
  busy: null,
  sent: null,
};

const persist = () => sessionStorage.setItem(STORE, JSON.stringify({ notes: state.notes, sandboxId: state.sandboxId }));

const STYLES = `
  :host { all: initial; }
  * { box-sizing: border-box; }
  .root { font: 13px/20px Inter, system-ui, sans-serif; color: #f5f5f4; }
  .mono { font-family: "JetBrains Mono", ui-monospace, Menlo, monospace; font-size: 12px; }
  button, select, textarea { font: inherit; color: inherit; }
  button { cursor: pointer; border-radius: 8px; border: 1px solid rgba(255,255,255,0.16); background: transparent; padding: 5px 10px; }
  button:hover:not(:disabled) { background: rgba(255,255,255,0.08); }
  button:disabled { opacity: 0.5; cursor: default; }
  button.primary { background: #ef4444; border-color: #ef4444; color: #fff; font-weight: 600; }
  button.primary:hover:not(:disabled) { background: #dc2626; }
  button:focus-visible, select:focus-visible, textarea:focus-visible { outline: 2px solid #ef4444; outline-offset: 1px; }
  .launcher { position: fixed; right: 16px; bottom: 16px; z-index: 2147483646; background: #1a1a1a; border-radius: 999px; padding: 8px 14px; box-shadow: 0 4px 16px rgba(0,0,0,0.35); }
  .launcher:hover:not(:disabled) { background: #262626; }
  .count { margin-left: 6px; background: #ef4444; border-radius: 999px; padding: 0 6px; font-size: 11px; font-weight: 600; }
  .panel { position: fixed; right: 16px; bottom: 60px; z-index: 2147483646; width: 360px; max-height: min(560px, calc(100vh - 80px)); overflow: auto; background: #1a1a1a; border: 1px solid rgba(255,255,255,0.1); border-radius: 12px; padding: 14px; box-shadow: 0 12px 32px rgba(0,0,0,0.45); }
  h2 { margin: 0 0 8px; font-size: 13px; font-weight: 600; }
  p { margin: 0 0 8px; }
  .muted { color: #a8a29e; }
  .error { color: #fca5a5; }
  a { color: #fca5a5; }
  ol { margin: 0 0 10px; padding: 0; list-style: none; }
  li { border: 1px solid rgba(255,255,255,0.1); border-radius: 8px; padding: 8px; margin-bottom: 6px; }
  li .where { color: #a8a29e; overflow-wrap: anywhere; }
  li .row { display: flex; justify-content: space-between; gap: 8px; align-items: start; }
  textarea, select { width: 100%; background: #0f0f0f; border: 1px solid rgba(255,255,255,0.16); border-radius: 8px; padding: 6px 8px; margin-bottom: 8px; }
  textarea { min-height: 72px; resize: vertical; }
  label { display: block; margin-bottom: 4px; color: #a8a29e; font-size: 12px; }
  .actions { display: flex; gap: 8px; justify-content: flex-end; flex-wrap: wrap; }
  .outline { position: fixed; z-index: 2147483645; pointer-events: none; border: 2px solid #ef4444; background: rgba(239,68,68,0.12); border-radius: 2px; }
  .tag { position: fixed; z-index: 2147483645; pointer-events: none; background: #1a1a1a; color: #f5f5f4; border-radius: 4px; padding: 1px 6px; max-width: 90vw; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .hint { pointer-events: none; position: fixed; left: 50%; top: 12px; transform: translateX(-50%); z-index: 2147483646; background: #1a1a1a; border: 1px solid rgba(255,255,255,0.1); border-radius: 999px; padding: 6px 14px; }
`;

const host = document.createElement('div');
host.setAttribute('data-action-agent-herb', '');
const shadow = host.attachShadow({ mode: 'open' });
const root = document.createElement('div');
root.className = 'root';
const style = document.createElement('style');
style.textContent = STYLES;
shadow.append(style, root);

// h('button', { class: 'primary', onclick }, 'Send')
function h(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (value == null || value === false) continue;
    if (name.startsWith('on')) node.addEventListener(name.slice(2), value);
    else if (name in node && name !== 'list') node[name] = value;
    else node.setAttribute(name, value === true ? '' : value);
  }
  node.append(...children.flat().filter((child) => child != null && child !== false));
  return node;
}

const runnerLabel = (runner) => (runner === 'codex' ? 'Codex' : 'Claude Code');
const sandboxLabel = (sandbox) => [sandbox.project?.name, [sandbox.repository, sandbox.repository_ref].filter(Boolean).join('@')]
  .filter(Boolean).join(' · ') || sandbox.session_id;

async function api(path, init = {}) {
  const token = document.querySelector('meta[name="csrf-token"]')?.content;
  const response = await fetch(`${dashboard}${path}`, {
    credentials: 'same-origin',
    ...init,
    headers: {
      Accept: 'application/json',
      ...(init.body ? { 'Content-Type': 'application/json' } : {}),
      ...(init.body && token ? { 'X-CSRF-Token': token } : {}),
    },
  });
  const json = (response.headers.get('content-type') || '').includes('json');
  return { response, data: json ? await response.json().catch(() => ({})) : null };
}

async function loadWorkspace() {
  state.loadError = null;
  if (!dashboard) {
    state.loadError = 'The Active Agent dashboard is not mounted in this app.';
    return render();
  }
  try {
    const { response, data } = await api('/api/sandboxes');
    if (!response.ok || !data) throw new Error('signed out');
    const checkouts = (data.sandboxes || []).filter((sandbox) => sandbox.sandbox_type === 'app_runtime' && sandbox.status === 'ready');
    state.workspace = { checkouts, claude: data.code_sessions_supported !== false, codex: data.codex_sessions_supported === true };
    if (!checkouts.some((sandbox) => sandbox.session_id === state.sandboxId)) state.sandboxId = checkouts[0]?.session_id || '';
    if (!state.workspace.claude && state.workspace.codex) state.runner = 'codex';
  } catch {
    state.loadError = 'Sign in to the dashboard to send notes.';
  }
  render();
}

// The notes as the first message of a new conversation, or, when `turn` is
// a session already running in the checkout, as that conversation's next
// message.
async function send(turn = null) {
  state.sending = true;
  state.error = null;
  render();
  const prompt = buildPrompt(state.notes);
  const base = `/api/sandboxes/${encodeURIComponent(state.sandboxId)}/code_sessions`;
  try {
    const { response, data } = turn
      ? await api(`${base}/${turn.id}/messages`, { method: 'POST', body: JSON.stringify({ prompt }) })
      : await api(base, { method: 'POST', body: JSON.stringify({ prompt, runner: state.runner, origin: 'chat' }) });
    const session = data?.code_session;
    if (response.status === 409 && !turn && session?.origin === 'chat') {
      state.busy = session;
      state.error = data.error;
    } else if (!response.ok || !session) {
      state.busy = null;
      state.error = data?.error || 'The dashboard did not take the notes. Try again.';
    } else {
      state.sent = { count: state.notes.length, runner: session.runner, conversation: session.conversation_id };
      state.notes = [];
      state.busy = null;
      persist();
    }
  } catch {
    state.error = 'Could not reach the dashboard. Check the app is running and try again.';
  }
  state.sending = false;
  render();
}

let outline = null;
let tag = null;

function showTarget(element) {
  if (!outline) {
    outline = h('div', { class: 'outline' });
    tag = h('div', { class: 'tag mono' });
    root.append(outline, tag);
  }
  const box = element.getBoundingClientRect();
  Object.assign(outline.style, { left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`, height: `${box.height}px` });
  tag.textContent = locationLabel(sourceOf(element));
  Object.assign(tag.style, { left: `${Math.max(4, box.left)}px`, top: `${box.top > 26 ? box.top - 24 : box.bottom + 4}px` });
}

function clearTarget() {
  outline?.remove();
  tag?.remove();
  outline = tag = null;
}

const pageTarget = (event) => {
  const element = event.composedPath()[0];
  return element instanceof Element && !host.contains(element) && event.target !== host ? element : null;
};

function onMove(event) {
  const element = pageTarget(event);
  if (element) showTarget(element);
}

function onClick(event) {
  const element = pageTarget(event);
  if (!element) return;
  event.preventDefault();
  event.stopImmediatePropagation();
  state.draft = { page: location.pathname, element: describeElement(element), source: sourceOf(element), comment: '' };
  stopPicking();
}

function onKey(event) {
  if (event.key !== 'Escape') return;
  if (state.picking) stopPicking();
  else if (state.draft) state.draft = null;
  else if (state.open) state.open = false;
  else return;
  render();
}

function startPicking() {
  state.picking = true;
  state.sent = null;
  document.addEventListener('mousemove', onMove, true);
  document.addEventListener('click', onClick, true);
  document.documentElement.style.cursor = 'crosshair';
  render();
}

function stopPicking() {
  state.picking = false;
  document.removeEventListener('mousemove', onMove, true);
  document.removeEventListener('click', onClick, true);
  document.documentElement.style.cursor = '';
  clearTarget();
  render();
}

function draftView() {
  const { draft } = state;
  const field = h('textarea', {
    id: 'note',
    placeholder: 'What should change about this element?',
    value: draft.comment,
    oninput: (event) => {
      draft.comment = event.target.value;
      add.disabled = !draft.comment.trim();
    },
  });
  const add = h('button', {
    class: 'primary',
    disabled: !draft.comment.trim(),
    onclick: () => {
      state.notes.push(draft);
      state.draft = null;
      state.open = true;
      persist();
      if (state.workspace) render();
      else loadWorkspace();
    },
  }, 'Add note');
  queueMicrotask(() => field.focus());
  return [
    h('h2', {}, `Note on ${draft.element}`),
    h('p', { class: 'mono muted' }, locationLabel(draft.source)),
    !draft.source && h('p', { class: 'muted' }, 'Herb left no marker on this element or above it, so the note names the page only.'),
    h('label', { for: 'note' }, 'Note'),
    field,
    h('div', { class: 'actions' },
      h('button', { onclick: () => { state.draft = null; render(); } }, 'Cancel'),
      add),
  ];
}

function destinationView() {
  const { workspace } = state;
  if (state.loadError) return [h('p', { class: 'error' }, state.loadError)];
  if (!workspace) return [h('p', { class: 'muted' }, 'Loading checkouts…')];
  if (!workspace.claude && !workspace.codex) {
    return [h('p', { class: 'muted' }, 'This dashboard’s sandbox backend cannot run code sessions.')];
  }
  if (workspace.checkouts.length === 0) {
    return [h('p', { class: 'muted' }, 'No checkout is ready. ',
      h('a', { href: `${dashboard}/settings?tab=integrations` }, 'Start one in the dashboard'), ', then reopen this panel.')];
  }
  return [
    h('label', { for: 'checkout' }, 'Checkout'),
    h('select', { id: 'checkout', onchange: (event) => { state.sandboxId = event.target.value; state.busy = null; persist(); } },
      workspace.checkouts.map((sandbox) => h('option', { value: sandbox.session_id, selected: sandbox.session_id === state.sandboxId }, sandboxLabel(sandbox)))),
    workspace.claude && workspace.codex && h('select', { 'aria-label': 'Coding agent', onchange: (event) => { state.runner = event.target.value; render(); } },
      ['claude_code', 'codex'].map((runner) => h('option', { value: runner, selected: runner === state.runner }, runnerLabel(runner)))),
  ];
}

function notesView() {
  const ready = state.workspace?.checkouts.length > 0 && state.sandboxId;
  const count = state.notes.length;
  return [
    h('h2', {}, 'Page feedback'),
    state.sent && h('p', {}, `Sent ${state.sent.count} ${state.sent.count === 1 ? 'note' : 'notes'} to ${runnerLabel(state.sent.runner)}. `,
      h('a', { href: `${dashboard}/interactions/code-${state.sent.conversation}`, target: '_blank', rel: 'noopener' }, 'Open the conversation')),
    count === 0 && !state.sent && h('p', { class: 'muted' }, 'Pick an element of this page and say what should change. Notes carry the template and line that rendered the element.'),
    count > 0 && h('ol', {}, state.notes.map((note, index) => h('li', {},
      h('div', { class: 'row' },
        h('span', {}, note.comment),
        h('button', { 'aria-label': `Remove note ${index + 1}`, onclick: () => { state.notes.splice(index, 1); persist(); render(); } }, 'Remove')),
      h('div', { class: 'where mono' }, `${note.element} · ${locationLabel(note.source)}`)))),
    ...(count > 0 ? destinationView() : []),
    state.error && h('p', { class: 'error', role: 'alert' }, state.error),
    h('div', { class: 'actions' },
      h('button', { onclick: startPicking }, count > 0 ? 'Pick another element' : 'Pick an element'),
      count > 0 && state.busy && h('button', { class: 'primary', disabled: state.sending, onclick: () => send(state.busy) }, 'Send as its next message'),
      count > 0 && !state.busy && h('button', { class: 'primary', disabled: !ready || state.sending, onclick: () => send() },
        state.sending ? 'Sending…' : `Send to ${runnerLabel(state.runner)}`)),
  ];
}

function render() {
  const keep = [outline, tag].filter(Boolean);
  root.replaceChildren(...keep);
  if (state.picking) {
    root.append(h('div', { class: 'hint', role: 'status' }, 'Click an element to leave a note on it. Esc to cancel.'));
    return;
  }
  root.append(h('button', {
    class: 'launcher',
    'aria-expanded': String(state.open || !!state.draft),
    onclick: () => {
      state.open = !state.open;
      if (state.open && !state.workspace) loadWorkspace();
      render();
    },
  }, 'Feedback', state.notes.length > 0 && h('span', { class: 'count' }, String(state.notes.length))));
  if (state.draft) root.append(h('div', { class: 'panel', role: 'dialog', 'aria-label': 'New note' }, draftView()));
  else if (state.open) root.append(h('div', { class: 'panel', role: 'dialog', 'aria-label': 'Page feedback' }, notesView()));
}

function start() {
  if (document.querySelector('[data-action-agent-herb]')) return;
  document.body.append(host);
  document.addEventListener('keydown', onKey, true);
  // Turbo swaps the body, and the tool with it.
  document.addEventListener('turbo:load', () => host.isConnected || document.body.append(host));
  render();
}

if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
else start();
