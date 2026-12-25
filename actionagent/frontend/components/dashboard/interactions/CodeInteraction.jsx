import React, { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import useTranscriptScroll from '../../../hooks/useTranscriptScroll';
import { dashboardPath, navigateTo } from '../../../utils/dashboardPath';
import {
  apiErrorMessage,
  codeSessionStatus,
  isCodeSessionActive,
  conversationActivity,
} from '../../../utils/codeSessions.mjs';
import {
  afterQuery,
  composerHint,
  conversationActive,
  conversationLine,
  CONVERSATION_POLL_INTERVAL_MS,
  mergeConversation,
  pendingPersonRequest,
  runnerLabel,
  showBrowserPreference,
  splitForKey,
  splitFromPointer,
  SPLIT_DEFAULT,
  SPLIT_MAX,
  SPLIT_MIN,
  clampSplit,
  turnLine,
} from '../../../utils/codeConversations.mjs';
import { DiffView, TranscriptRow, useSandboxStyles } from '../SandboxUI';
import SessionContext from './SessionContext';
import { Icon } from '../WorkspaceIcon';
import FullViewButton from '../FullViewButton';
import LiveView from '../LiveView';

const ORIGIN_LABELS = {
  settings: 'Started from Settings',
  boot_fix: 'Fixing a failed boot',
  evaluation_fix: 'Implementing an evaluation fix',
  chat: 'Chat',
};

// One turn: what the person sent (and the dashboard's note ahead of it),
// then Claude Code's transcript, its outcome, and the diff on demand.
function Turn({ turn, onViewDiff }) {
  const activity = useMemo(() => conversationActivity(turn.events), [turn.events]);
  const status = codeSessionStatus(turn.status);

  const renderRow = row => <TranscriptRow key={row.key} row={row} />;
  return (
    <li data-testid="code-interaction-turn">
      {turn.context_note && <p className="aa-note">{turn.context_note}</p>}
      <p className="aa-prompt">{turn.prompt}</p>
      {activity.length === 0 && <small>{isCodeSessionActive(turn) ? 'Waiting for the runner…' : 'No transcript was recorded.'}</small>}
      {activity.map(entry => {
        if (!Array.isArray(entry)) return renderRow(entry);
        const calls = entry.filter(row => row.kind === 'tool_use');
        const errors = entry.some(row => row.isError);
        const names = new Set(calls.map(({ name }) => name.split('__').pop().replace(/^browser_.+/, 'Browser')));
        return (
          <details key={entry[0].key} open={errors || undefined}>
            <summary><Icon name="Shell" />{calls.length ? `${calls.length} tool call${calls.length === 1 ? '' : 's'}` : 'Tool results'}
              <span className="truncate">{errors ? 'Tool error' : [...names].join(', ')}</span><Icon name="Next" />
            </summary>
            <div className="space-y-2">{entry.map(renderRow)}</div>
          </details>
        );
      })}
      {turn.error_message && <p className="text-sm text-red-500">{turn.error_message}</p>}
      <div className="aa-turn-meta">
        <span data-status={turn.status}>{status.label}</span>
        <span>{turnLine(turn)}</span>
        {!isCodeSessionActive(turn) && (
          <button type="button" onClick={() => onViewDiff(turn.id)}>
            <Icon name="Changes" />View diff
          </button>
        )}
      </div>
    </li>
  );
}

// Fetch just the recorded checkout patch, without replaying the transcript.
function TurnChanges({ sandboxId, turnId }) {
  const [result, setResult] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const retry = () => setAttempt(value => value + 1);
  useEffect(() => {
    const controller = new AbortController();
    const load = async () => {
      setResult(null);
      try {
        const path = `/api/sandboxes/${encodeURIComponent(sandboxId)}/code_sessions/${turnId}?after=${1e9}`;
        const response = await fetch(path, { signal: controller.signal });
        const data = await response.json().catch(() => ({}));
        if (!response.ok || !data.code_session) throw new Error(apiErrorMessage(data, 'Could not load changes.'));
        if (!controller.signal.aborted) setResult(data.code_session);
      } catch (error) {
        if (!controller.signal.aborted) setResult({ failure: error.message });
      }
    };
    void load();
    return () => controller.abort();
  }, [sandboxId, turnId, attempt]);
  if (!result) return <p role="status">Loading changes…</p>;
  if (result.failure) return <p role="alert">{result.failure} <button className="underline" onClick={retry}>Retry</button></p>;
  return <DiffView fill diff={result.diff} pending={result.diff_pending} onReload={retry} />;
}

const tools = ['Context', 'Changes', 'Browser'];

// A Claude Code or Codex conversation as an interaction: its turns, a
// composer that sends the next one, and the sandbox's browser beside them,
// which the person can take over and hand back. A hand-back is reported
// with the next message, so Claude Code knows the page may have changed.
export default function CodeInteraction(props) {
  return <Workspace key={props.rootId} {...props} />;
}

function Workspace({ rootId, onBack = null }) {
  const { darkMode, muted } = useSandboxStyles();
  const [conversation, setConversation] = useState(null);
  const [error, setError] = useState(null);
  const [draft, setDraft] = useState('');
  const [sending, setSending] = useState(false);
  const [handoff, setHandoff] = useState(null);
  const [pane, setPane] = useState(initialPane);
  const [visitedChanges, setVisitedChanges] = useState(pane === 'Changes');
  const [turnId, setTurnId] = useState(null);
  const [driving, setDriving] = useState(false);
  const held = useRef(null);
  held.current = conversation;
  const composerRef = useRef(null);
  const workspaceRef = useRef(null);
  const { height, width = 0 } = useViewportFill(workspaceRef, Boolean(conversation));
  const panelsRef = useRef(null);
  const [split, setSplit] = useState(initialSplit);
  const [dragging, setDragging] = useState(false);
  // Side by side only where the panels fill the window (wide screens). The
  // one-view layout's full-screen control lives in that layout, so it stays
  // while expanded: the workspace is then as wide as the screen, and
  // switching layouts would unmount the control and leave full screen.
  const [expandedNarrow, setExpandedNarrow] = useState(false);
  const wide = width >= 780 && !expandedNarrow;
  const min = wide ? Math.max(SPLIT_MIN, Math.ceil(31000 / width)) : SPLIT_MIN;
  const max = wide ? Math.min(SPLIT_MAX, Math.floor(100 - 32200 / width)) : SPLIT_MAX;
  const bounded = value => Math.min(max, Math.max(min, value));
  const sideBySide = wide && pane !== 'Chat';
  const showChat = wide || pane === 'Chat';

  const changeSplit = (value) => {
    setSplit(bounded(value));
    rememberSplit(bounded(value));
  };

  // Dragging the separator: pointer capture keeps the drag on it even over
  // the live view's frame. Refs, not state, carry the drag between events,
  // so a move that comes before the next render still counts.
  const dragRef = useRef(null);
  const splitRef = useRef(split);
  splitRef.current = split;
  const startDrag = (event) => {
    if (event.button !== 0 || !panelsRef.current) return;
    event.preventDefault();
    event.currentTarget.setPointerCapture?.(event.pointerId);
    dragRef.current = panelsRef.current.getBoundingClientRect();
    setDragging(true);
  };
  const drag = (event) => {
    if (!dragRef.current) return;
    const next = bounded(splitFromPointer(event.clientX, dragRef.current));
    splitRef.current = next;
    setSplit(next);
  };
  const endDrag = (event) => {
    if (!dragRef.current) return;
    event.currentTarget.releasePointerCapture?.(event.pointerId);
    dragRef.current = null;
    setDragging(false);
    rememberSplit(splitRef.current);
  };
  const keySplit = (event) => {
    const next = splitForKey(bounded(split), event.key);
    if (next === null) return;
    event.preventDefault();
    changeSplit(next);
  };

  const choosePane = next => {
    setPane(next);
    if (next === 'Changes') setVisitedChanges(true);
    rememberPane(next);
  };

  const load = useCallback(async () => {
    const query = afterQuery(held.current?.turns);
    let res;
    try {
      res = await fetch(`/api/interactions/code-${rootId}${query ? `?${query}` : ''}`);
    } catch (e) {
      setError(e.message);
      return;
    }
    const data = await res.json().catch(() => ({}));
    if (!res.ok) {
      setError(apiErrorMessage(data, `Could not load the conversation (HTTP ${res.status}).`));
      return;
    }
    setError(null);
    setConversation((current) => mergeConversation(current, data.interaction));
  }, [rootId]);

  useEffect(() => {
    setConversation(null);
    held.current = null;
    void load();
  }, [load]);

  const active = conversationActive(conversation);
  useEffect(() => {
    if (!active) return undefined;
    const timer = setInterval(() => void load(), CONVERSATION_POLL_INTERVAL_MS);
    return () => clearInterval(timer);
  }, [active, load]);

  // Follow the conversation as turns arrive, unless the person scrolled up
  // to read an earlier one.
  const turnCount = conversation?.turns?.length || 0;
  const eventCount = conversation?.turns?.reduce((sum, turn) => sum + (turn.events?.length || 0), 0) || 0;
  const scroll = useTranscriptScroll({ count: turnCount + eventCount, visible: showChat, height });

  const sandboxId = conversation?.sandbox_session_id;
  const lastTurn = conversation?.turns?.[conversation.turns.length - 1];
  const personRequest = pendingPersonRequest(conversation);
  const browserRunning = conversation?.browser?.status === 'running';

  const send = async (event) => {
    event?.preventDefault();
    const prompt = draft.trim();
    if (sending || !prompt || !sandboxId) return;
    setSending(true);
    setError(null);
    try {
      const res = await fetch(`/api/sandboxes/${encodeURIComponent(sandboxId)}/code_sessions/${rootId}/messages`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ prompt, ...(handoff ? { handoff } : {}) }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(apiErrorMessage(data, `The message was not sent (HTTP ${res.status}).`));
      setDraft('');
      setHandoff(null);
      await load();
    } catch (e) {
      setError(e.message);
    } finally {
      setSending(false);
    }
  };

  const cancel = async () => {
    const running = (conversation?.turns || []).filter(isCodeSessionActive);
    for (const turn of running) {
      // eslint-disable-next-line no-await-in-loop
      await fetch(`/api/sandboxes/${encodeURIComponent(sandboxId)}/code_sessions/${turn.id}/cancel`, { method: 'POST' });
    }
    await load();
  };

  // The person handed the browser back: say so with the next message.
  const handedBack = (report) => {
    setHandoff(report);
    setDraft((current) => current || "I've handed the browser back. ");
    if (!wide) choosePane('Chat');
    requestAnimationFrame(() => composerRef.current?.focus());
  };

  const card = `rounded-lg border p-4 ${darkMode ? 'bg-gray-900 border-gray-700' : 'bg-white border-gray-200'}`;
  const needsYouClass = `p-2 rounded text-sm border ${darkMode ? 'bg-blue-900/20 border-blue-800 text-blue-200' : 'bg-blue-50 border-blue-200 text-blue-800'}`;

  if (!conversation) {
    return (
      <div className={card} data-testid="code-interaction">
        {error ? <p className={`text-sm ${darkMode ? 'text-red-400' : 'text-red-600'}`}>{error}</p> : <p className={`text-sm ${muted}`}>Loading…</p>}
      </div>
    );
  }

  const runner = runnerLabel(conversation);
  const completed = conversation.turns.filter(turn => !isCodeSessionActive(turn));
  const snapshot = completed.find(turn => String(turn.id) === String(turnId)) || completed.at(-1);
  const viewDiff = id => {
    setTurnId(id);
    choosePane('Changes');
  };
  const controls = (choices) => (
    <nav aria-label="Session view">
      {choices.map(name => (
        <button key={name} type="button" aria-label={name} aria-pressed={pane === name} onClick={() => choosePane(name)}>
          <Icon name={name === 'Chat' ? 'Messages' : name} />{name}
          {name === 'Changes' && !!snapshot?.diff_stat?.files && <span className="aa-file-count">{snapshot.diff_stat.files}</span>}
          {name === 'Browser' && browserRunning && <i className="aa-online" title="Browser running" />}
        </button>
      ))}
      {!wide && <FullViewButton onToggle={setExpandedNarrow} />}
    </nav>
  );

  return (
    <div ref={workspaceRef} data-full-view="" className="aa-session" style={{ height }} data-testid="code-interaction">
      {!wide && controls(['Chat', ...tools])}
      {pane !== 'Browser' && (driving || personRequest) && (
        <p role="alert" className={needsYouClass}>
          {driving ? 'You have browser control.' : runner + ' needs you: ' + personRequest.reason}{' '}
          <button type="button" onClick={() => choosePane('Browser')} className="underline">Show browser</button>
        </p>
      )}
      {!showChat && active && <button type="button" onClick={cancel}>Stop {runner}</button>}
      <div ref={panelsRef} className={`aa-panels ${dragging ? 'select-none cursor-col-resize' : ''}`}>
        <section className="aa-pane aa-chat" hidden={!showChat}
          style={sideBySide ? { flex: `0 0 ${bounded(split)}%` } : undefined}
          aria-label="Conversation" id={`code-interaction-${rootId}-conversation`}>
          <header>
            {onBack && <button type="button" onClick={onBack} aria-label="Back to interactions"><Icon name="Back" /></button>}
            <div className="min-w-0">
              <h2 className="truncate" title={conversation.display_name}>{conversation.display_name}</h2>
              <small className="block truncate">
                {conversation.project ? <a href={dashboardPath(`/projects/${conversation.project.id}`)}
                  onClick={event => { event.preventDefault(); navigateTo(`/projects/${conversation.project.id}`); }}>
                  {conversation.project.name}</a> : ORIGIN_LABELS[conversation.origin] || conversation.origin}
                {' · '}{conversationLine(conversation)}
              </small>
            </div>
            {wide && !sideBySide && <>{controls(tools)}<FullViewButton /></>}
          </header>
          <ol {...scroll}>
            {conversation.turns.map(turn => (
              <Turn key={turn.id} turn={turn} onViewDiff={viewDiff} />
            ))}
          </ol>
          <form onSubmit={send}>
            <textarea
              aria-label={`Message ${runner}`}
              ref={composerRef}
              value={draft}
              onChange={event => setDraft(event.target.value)}
              onKeyDown={event => {
                if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !event.nativeEvent.isComposing) {
                  event.preventDefault();
                  event.currentTarget.form.requestSubmit();
                }
              }}
              rows={2}
              placeholder={lastTurn?.result ? 'Ask a follow-up…' : 'What should happen next?'}
            />
            <div className="aa-compose">
              <Icon name="Messages" /><span className="truncate">{runner}</span>
              <span className="truncate">{conversation.model}</span>
              {active && <button type="button" onClick={cancel}>Stop</button>}
              <button className="aa-send" type="submit" aria-label={sending ? 'Sending…' : 'Send'} disabled={sending || !draft.trim()}>
                <Icon name="Send" />
              </button>
            </div>
            <small role="status" className={!active && !handoff && conversation.sandbox_status === 'ready' ? 'sr-only' : ''}>
              {composerHint(conversation, { handoff })}
            </small>
            {error && <p className="text-xs text-red-500" role="alert">{error}</p>}
          </form>
        </section>
        {sideBySide && (
          <div
            role="separator"
            aria-orientation="vertical"
            aria-label="Resize chat and side panel"
            aria-controls={`code-interaction-${rootId}-conversation`}
            aria-valuenow={Math.round(bounded(split))}
            aria-valuemin={min}
            aria-valuemax={max}
            tabIndex={0}
            onPointerDown={startDrag}
            onPointerMove={drag}
            onPointerUp={endDrag}
            onPointerCancel={endDrag}
            onKeyDown={keySplit}
            onDoubleClick={() => changeSplit(SPLIT_DEFAULT)}
            className="group flex w-3 shrink-0 cursor-col-resize items-center justify-center touch-none focus:outline-none"
            data-testid="code-interaction-separator"
          >
            <span
              className={`h-12 w-1 rounded-full transition-colors ${dragging
                ? 'bg-red-500'
                : darkMode ? 'bg-gray-600 group-hover:bg-gray-400 group-focus-visible:bg-red-500' : 'bg-gray-300 group-hover:bg-gray-500 group-focus-visible:bg-red-500'}`}
            />
          </div>
        )}

        <section className="aa-pane aa-inspector" data-full-view="" hidden={pane === 'Chat'} aria-label="Session details">
          {wide && <header>
            {controls(tools)}
            <FullViewButton />
            <button aria-label="Close side panel" onClick={() => choosePane('Chat')}><Icon name="Close" /></button>
          </header>}
          <div className="aa-scroll" hidden={pane !== 'Context'}>
            <SessionContext turns={conversation.turns} />
          </div>
          <div className="aa-snapshot" hidden={pane !== 'Changes'}>
            {snapshot ? <>
              <select aria-label="Checkout snapshot" value={snapshot.id} onChange={event => setTurnId(event.target.value)}>
                {completed.map(turn => <option key={turn.id} value={turn.id}>
                  Checkout after turn {Number(turn.turn_index) + 1}
                </option>)}
              </select>
              {visitedChanges && <TurnChanges key={snapshot.id} sandboxId={sandboxId} turnId={snapshot.id} />}
            </> : <p>Changes appear when the first turn finishes.</p>}
          </div>
          <div className="aa-scroll p-4 space-y-3" hidden={pane !== 'Browser'} data-testid="code-interaction-browser">
            {/* Connected only while shown, or while the person is driving: a
                handoff stays connected, and flagged, until it is released. */}
            {(pane === 'Browser' || driving) && (<>
              {personRequest && (
                <p role="alert" className={needsYouClass}>{runner} needs you: {personRequest.reason}</p>
              )}
              {browserRunning ? (
                <LiveView sessionId={sandboxId} watchOnOpen onControlChange={setDriving} onHandBack={handedBack} handBackLabel={`Hand back to ${runner}`} />
              ) : (
                <p className={`text-xs ${muted}`}>
                  The browser is not running.{' '}
                  {conversation.project ? (
                    <a
                      href={dashboardPath(`/projects/${conversation.project.id}?tab=browser`)}
                      onClick={(event) => { event.preventDefault(); navigateTo(`/projects/${conversation.project.id}?tab=browser`); }}
                      className="underline"
                    >
                      Start it from the project
                    </a>
                  ) : 'Start it from Settings → Integrations'}
                  .
                </p>
              )}
            </>)}
          </div>
        </section>
      </div>
    </div>
  );
}

const SHOW_BROWSER_KEY = 'activeagents.codeInteraction.showBrowser';
const SPLIT_KEY = 'activeagents.codeInteraction.split';

function initialSplit() {
  try {
    const stored = window.localStorage.getItem(SPLIT_KEY);
    return stored === null ? SPLIT_DEFAULT : clampSplit(stored);
  } catch {
    return SPLIT_DEFAULT;
  }
}

function rememberSplit(value) {
  try {
    window.localStorage.setItem(SPLIT_KEY, String(value));
  } catch {
    // Storage may be off; the split lasts for this page.
  }
}

function initialPane() {
  const search = window.location.search;
  const params = new URLSearchParams(search);
  let stored = null;
  try {
    stored = window.localStorage.getItem(SHOW_BROWSER_KEY);
  } catch { /* URL alone decides. */ }
  if (params.get('browser') === '1') return 'Browser';
  if (params.get('pane') === 'changes') return 'Changes';
  if (params.get('pane') === 'context') return 'Context';
  if (!params.has('browser') && stored === 'changes') return 'Changes';
  if (!params.has('browser') && stored === 'context') return 'Context';
  if (showBrowserPreference(search, stored)) return 'Browser';
  return 'Chat';
}

function rememberPane(pane) {
  const value = pane === 'Browser' ? '1' : pane === 'Chat' ? '0' : pane.toLowerCase();
  try {
    window.localStorage.setItem(SHOW_BROWSER_KEY, value);
  } catch { /* Storage may be disabled. */ }
  const url = new URL(window.location.href);
  url.searchParams.set('browser', pane === 'Browser' ? '1' : '0');
  if (pane === 'Context' || pane === 'Changes') url.searchParams.set('pane', value);
  else url.searchParams.delete('pane');
  if (url.protocol !== 'file:') window.history.replaceState(window.history.state, '', url);
}

function useViewportFill(ref, ready) {
  const [size, setSize] = useState({});
  useLayoutEffect(() => {
    if (!ready) return;
    const el = ref.current;
    const measure = () => {
      const { top, width } = el.getBoundingClientRect();
      const height = Math.max(360, Math.floor(window.innerHeight - top - window.scrollY - 16));
      setSize({ height, width });
    };
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(measure);
    observer?.observe(el);
    measure();
    window.addEventListener('resize', measure);
    return () => {
      observer?.disconnect();
      window.removeEventListener('resize', measure);
    };
  }, [ref, ready]);
  return size;
}
