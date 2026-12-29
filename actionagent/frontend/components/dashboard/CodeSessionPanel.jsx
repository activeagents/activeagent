import React, { useState, useEffect, useCallback, useMemo } from 'react';
import { DiffView, StatusBadge, TranscriptRow, useSandboxStyles } from './SandboxUI';
import useTranscriptScroll from '../../hooks/useTranscriptScroll';
import SandboxClaudeLogin from './SandboxClaudeLogin';
import FixVerification from './evaluations/FixVerification';
import { timeAgo } from '../../utils/format';
import { dashboardPath, navigateTo } from '../../utils/dashboardPath';
import { conversationPath } from '../../utils/codeConversations.mjs';
import {
  CODE_SESSION_POLL_INTERVAL_MS,
  MODEL_CHOICE_STORAGE_KEY,
  OTHER_MODEL_CHOICE,
  apiErrorMessage,
  codeSessionRequestBody,
  codeSessionNeverRan,
  codeSessionStatus,
  isCodeSessionActive,
  isCodeSessionDiffPending,
  isCodeSessionFinished,
  isCodeSessionSettled,
  mergeEvents,
  modelForRequest,
  modelOptions,
  parseModelChoice,
  pollGivesUp,
  serializeModelChoice,
  sessionCounts,
  sessionModelLabel,
  sessionResultLine,
  sessionSummary,
  sessionTitle,
  transcriptRows,
  upsertBy,
  claudeCodeNotConnectedHint,
  codexNotConnectedHint,
} from '../../utils/codeSessions.mjs';

// The composer's limit, as the model validates it.
const MAX_PROMPT_CHARACTERS = 20000;

// The model choice the composer last used, in this browser. Storage can be
// missing or refuse (a private window, blocked site data): then it is the
// default, and nothing is remembered.
const readModelChoice = () => {
  try {
    return parseModelChoice(window.localStorage.getItem(MODEL_CHOICE_STORAGE_KEY));
  } catch (_error) {
    return parseModelChoice(null);
  }
};

const rememberModelChoice = (choice, custom) => {
  try {
    window.localStorage.setItem(MODEL_CHOICE_STORAGE_KEY, serializeModelChoice(choice, custom));
  } catch (_error) {
    // Not remembered; the session still runs on it.
  }
};

// Settings -> Integrations: headless Claude Code sessions in a ready checkout
// sandbox. A prompt starts one; the selected session's stream-json
// transcript is polled incrementally (`?after=N`) until it finishes, then
// its diff is shown. One session runs per checkout at a time.
// `claudeCode` is claudeCodeAuth of the sandbox listing: whether sessions can
// run, by an API key connected below or this machine's own Claude Code login.
// With `readOnly` it only follows the sandbox's sessions, opening
// `focusSessionId` (the Project page's view of a boot fix): no composer,
// no sign-in, and `title` above them.
export default function CodeSessionPanel({ sandbox, claudeCode, codex, onRecheckConnection, readOnly = false, focusSessionId = null, title = 'Code sessions' }) {
  const { darkMode, muted, strong, border, secondaryButton, link: linkButton, errorBox } = useSandboxStyles();
  const base = `/api/sandboxes/${encodeURIComponent(sandbox.session_id)}/code_sessions`;
  const [sessions, setSessions] = useState(null); // summaries, newest first
  const [selectedId, setSelectedId] = useState(null);
  const [detail, setDetail] = useState(null); // the selected session's details, events accumulated
  const [detailError, setDetailError] = useState(null);
  const [reloadTick, setReloadTick] = useState(0);
  const [listTick, setListTick] = useState(0);
  const [prompt, setPrompt] = useState('');
  const [runner, setRunner] = useState('claude_code');
  const runnerLabel = runner === 'codex' ? 'Codex' : 'Claude Code';
  const [modelChoice, setModelChoice] = useState(readModelChoice);
  const [submitting, setSubmitting] = useState(false);
  const [cancelling, setCancelling] = useState(false);
  const [error, setError] = useState(null);

  const fetchSessions = useCallback(async () => {
    const res = await fetch(base);
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(apiErrorMessage(data, `Could not load code sessions (HTTP ${res.status}).`));
    return data.code_sessions || [];
  }, [base]);

  // The sandbox's earlier sessions; the one still going (or else the newest)
  // opens.
  useEffect(() => {
    let cancelled = false;
    setSessions(null);
    setSelectedId(null);
    fetchSessions()
      .then((list) => {
        if (cancelled) return;
        setSessions(list);
        const open = list.find((session) => session.id === focusSessionId) || list.find(isCodeSessionActive) || list[0];
        setSelectedId((current) => current ?? open?.id ?? null);
      })
      .catch((e) => {
        if (cancelled) return;
        setSessions([]);
        setError(e.message);
      });
    return () => { cancelled = true; };
  }, [fetchSessions]);

  // A newer session to follow (the Project page started another boot fix).
  useEffect(() => {
    if (focusSessionId != null) setSelectedId(focusSessionId);
  }, [focusSessionId]);

  // The selected session: fetched from its first event, then polled for the
  // events after the ones held until it settles. Stops on unmount, on a
  // different selection, once the server says nothing more will be
  // recorded (a cancelled session is finished at once, but its Claude Code
  // may still be stopping, adding events and then its diff), or when
  // pollGivesUp: on a refusal (4xx), or after MAX_POLL_FAILURES failures in
  // a row.
  useEffect(() => {
    if (selectedId == null) return undefined;
    let cancelled = false;
    let timer = null;
    let events = [];
    let failures = 0;
    setDetail(null);
    setDetailError(null);

    const poll = async () => {
      let again = true;
      let status = null;
      try {
        const res = await fetch(`${base}/${selectedId}?after=${events.length}`);
        status = res.status;
        const data = await res.json().catch(() => ({}));
        if (cancelled) return;
        if (!res.ok) throw new Error(apiErrorMessage(data, `Could not load the session (HTTP ${res.status}).`));
        const session = data.code_session;
        events = mergeEvents(events, session);
        failures = 0;
        setDetailError(null);
        setDetail({ ...session, events });
        setSessions((list) => upsertBy(list || [], sessionSummary(session), 'id'));
        const verifying = session.evaluation_run_id && session.status === 'succeeded' && session.diff && !session.verification?.error && !['complete', 'failed'].includes(session.verification?.status);
        if (isCodeSessionSettled(session) && !verifying) again = false;
      } catch (e) {
        if (cancelled) return;
        failures += 1;
        setDetailError(e.message);
        if (pollGivesUp(status, failures)) again = false;
      }
      if (again && !cancelled) timer = setTimeout(poll, CODE_SESSION_POLL_INTERVAL_MS);
    };

    poll();
    return () => { cancelled = true; clearTimeout(timer); };
  }, [base, selectedId, reloadTick]);

  // A session still going that is not the one open (another tab started it,
  // or the user opened an older one): refresh the list until it finishes, so
  // the composer unlocks when the checkout is free again.
  const activeSession = (sessions || []).find(isCodeSessionActive) || null;
  const watchedId = activeSession && activeSession.id !== selectedId ? activeSession.id : null;
  // Why the composer is locked: Claude Code cannot run (no API key, or this
  // machine is not logged in), or the checkout is busy with another session.
  const notConnected = runner === 'codex' ? codexNotConnectedHint(codex) : claudeCodeNotConnectedHint(claudeCode);
  const blockedReason = notConnected ? 'not_connected' : activeSession ? 'busy' : null;
  useEffect(() => {
    if (watchedId == null) return undefined;
    let cancelled = false;
    const timer = setTimeout(async () => {
      try {
        const list = await fetchSessions();
        if (!cancelled) setSessions(list);
      } catch (_error) {
        // Tried again on the next tick.
      }
      if (!cancelled) setListTick((tick) => tick + 1);
    }, CODE_SESSION_POLL_INTERVAL_MS * 2);
    return () => { cancelled = true; clearTimeout(timer); };
  }, [watchedId, listTick, fetchSessions]);

  const rows = useMemo(() => transcriptRows(detail?.events), [detail?.events]);

  const modelError = modelForRequest(modelChoice.choice, modelChoice.custom).error || null;
  const chooseModel = (next) => {
    setModelChoice((current) => {
      const value = { ...current, ...next };
      if (runner === 'claude_code') rememberModelChoice(value.choice, value.custom);
      return value;
    });
  };

  const run = async () => {
    const text = prompt.trim();
    if (!text || blockedReason || submitting || modelError) return;
    setSubmitting(true);
    setError(null);
    try {
      const res = await fetch(base, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(codeSessionRequestBody(text, modelChoice.choice, modelChoice.custom, runner)),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) {
        // 409: a session is already going in this checkout. Open it.
        if (data.code_session) {
          setSessions((list) => upsertBy(list || [], data.code_session, 'id'));
          setSelectedId(data.code_session.id);
        }
        throw new Error(apiErrorMessage(data, `Could not start ${runnerLabel} (HTTP ${res.status}).`));
      }
      setSessions((list) => upsertBy(list || [], data.code_session, 'id'));
      setSelectedId(data.code_session.id);
      setPrompt('');
    } catch (e) {
      setError(e.message);
    } finally {
      setSubmitting(false);
    }
  };

  const cancel = async (session) => {
    setCancelling(true);
    setError(null);
    try {
      const res = await fetch(`${base}/${session.id}/cancel`, { method: 'POST' });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(apiErrorMessage(data, `Could not cancel the session (HTTP ${res.status}).`));
      setSessions((list) => upsertBy(list || [], data.code_session, 'id'));
      setDetail((current) => (current && current.id === data.code_session.id ? { ...current, ...data.code_session } : current));
    } catch (e) {
      setError(e.message);
    } finally {
      setCancelling(false);
    }
  };

  const selected = detail && detail.id === selectedId ? detail : (sessions || []).find((s) => s.id === selectedId) || null;

  return (
    <div className={`mt-2 p-3 rounded-lg border space-y-3 ${border}`}>
      {!readOnly && claudeCode?.mode === 'sandbox_login' && <SandboxClaudeLogin sandbox={sandbox} onChange={onRecheckConnection} />}
      <div className="flex items-center justify-between">
        <p className={`text-sm font-medium ${strong}`}>{title}</p>
        <p className={`text-xs ${muted}`}>A session edits this checkout and never commits or pushes. Publishing is a separate step, below.</p>
      </div>

      {readOnly && error && <div className={errorBox}>{error}</div>}
      {!readOnly && (
      <div className="space-y-2">
        <label className={`flex items-center gap-2 text-xs ${muted}`}>
          Agent
          <select
            aria-label="Coding agent"
            value={runner}
            onChange={(e) => { setRunner(e.target.value); setModelChoice(e.target.value === 'claude_code' ? readModelChoice() : parseModelChoice(null)); }}
            disabled={submitting}
            className={`px-2 py-1 border rounded ${darkMode ? 'bg-gray-800 border-gray-700 text-white' : 'bg-white border-gray-300 text-gray-900'}`}
          >
            <option value="claude_code">Claude Code</option>
            <option value="codex" disabled={!codex?.supported}>Codex{!codex?.supported ? ' (backend unavailable)' : ''}</option>
          </select>
        </label>
        <textarea
          value={prompt}
          onChange={(e) => setPrompt(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) run(); }}
          rows={3}
          maxLength={MAX_PROMPT_CHARACTERS}
          // A busy checkout still takes a draft of the next prompt.
          disabled={blockedReason === 'not_connected' || submitting}
          placeholder={`What should ${runnerLabel} do in this checkout?`}
          className={`w-full px-3 py-2 border rounded-lg text-sm disabled:opacity-60 ${darkMode ? 'bg-gray-800 border-gray-700 text-white placeholder-gray-500' : 'bg-white border-gray-300 text-gray-900'}`}
        />
        <div className="flex flex-wrap items-center gap-2">
          <label htmlFor={`code-session-model-${sandbox.session_id}`} className={`text-xs ${muted}`}>Model</label>
          <select
            id={`code-session-model-${sandbox.session_id}`}
            value={modelChoice.choice}
            onChange={(e) => chooseModel({ choice: e.target.value })}
            disabled={submitting}
            className={`px-2 py-1 border rounded text-xs ${darkMode ? 'bg-gray-800 border-gray-700 text-white' : 'bg-white border-gray-300 text-gray-900'}`}
          >
            {modelOptions(runner).map((option) => <option key={option.value} value={option.value}>{option.label}</option>)}
          </select>
          {modelChoice.choice === OTHER_MODEL_CHOICE && (
            <input
              type="text"
              value={modelChoice.custom}
              onChange={(e) => chooseModel({ custom: e.target.value })}
              disabled={submitting}
              maxLength={100}
              placeholder={runner === 'codex' ? 'Model id' : 'claude-sonnet-4-5'}
              aria-label="Model id"
              aria-invalid={Boolean(modelError)}
              className={`flex-1 min-w-[10rem] px-2 py-1 border rounded text-xs font-mono ${darkMode ? 'bg-gray-800 border-gray-700 text-white placeholder-gray-500' : 'bg-white border-gray-300 text-gray-900'}`}
            />
          )}
        </div>
        {modelError && modelChoice.custom.trim() && <p className={`text-xs ${darkMode ? 'text-red-300' : 'text-red-700'}`}>{modelError}</p>}
        <div className="flex items-center justify-between gap-3">
          <p className={`text-xs ${muted}`}>
            {blockedReason === 'not_connected' && (
              <>
                {notConnected.text}
                {notConnected.loginHint && <> <code className="font-mono">{notConnected.loginHint}</code> {notConnected.after}</>}{' '}
                {onRecheckConnection && <button type="button" onClick={onRecheckConnection} className={linkButton}>Check again</button>}
              </>
            )}
            {blockedReason === 'busy' && (
              <>
                A session is {activeSession.status} in this checkout; wait for it to finish or cancel it.{' '}
                {activeSession.id !== selectedId && (
                  <button type="button" onClick={() => setSelectedId(activeSession.id)} className={linkButton}>Show it</button>
                )}
              </>
            )}
          </p>
          <button
            type="button"
            onClick={run}
            disabled={Boolean(blockedReason) || submitting || !prompt.trim() || Boolean(modelError)}
            className="shrink-0 px-3 py-1 text-sm bg-red-500 text-white rounded hover:bg-red-600 disabled:opacity-50"
          >
            {submitting ? 'Starting…' : `Run ${runnerLabel}`}
          </button>
        </div>
        {error && <div className={errorBox}>{error}</div>}
      </div>
      )}

      {sessions && sessions.length > 0 && (
        <div className="space-y-1">
          <p className={`text-xs font-medium uppercase tracking-wide ${muted}`}>Sessions</p>
          <div className="max-h-40 overflow-y-auto space-y-1">
            {sessions.map((session) => {
              const { label, tone } = codeSessionStatus(session.status);
              const isSelected = session.id === selectedId;
              return (
                <button
                  key={session.id}
                  type="button"
                  title={sessionResultLine(session)}
                  onClick={() => (isSelected ? setReloadTick((tick) => tick + 1) : setSelectedId(session.id))}
                  className={`w-full text-left px-2 py-1.5 rounded flex items-center gap-2 text-sm ${isSelected
                    ? (darkMode ? 'bg-gray-700' : 'bg-gray-200')
                    : (darkMode ? 'hover:bg-gray-800' : 'hover:bg-gray-100')}`}
                >
                  <StatusBadge tone={tone}>{label}</StatusBadge>
                  <span className={`text-xs ${muted}`}>{session.runner === 'codex' ? 'Codex' : 'Claude Code'}</span>
                  <span className={`flex-1 truncate ${strong}`}>{sessionTitle(session.prompt)}</span>
                  <span className={`shrink-0 text-xs font-mono ${muted}`}>{sessionModelLabel(session)}</span>
                  <span className={`shrink-0 text-xs ${muted}`}>{timeAgo(session.created_at)}</span>
                </button>
              );
            })}
          </div>
        </div>
      )}
      {sessions === null && <p className={`text-xs ${muted}`}>Loading sessions…</p>}

      {selected && (
        <SessionDetail
          key={selected.id}
          session={selected}
          rows={detail?.id === selected.id ? rows : []}
          loaded={Boolean(detail && detail.id === selected.id)}
          detailError={detailError}
          cancelling={cancelling}
          onCancel={() => cancel(selected)}
          onReload={() => setReloadTick((tick) => tick + 1)}
        />
      )}
    </div>
  );
}

function SessionDetail({ session, rows, loaded, detailError, cancelling, onCancel, onReload }) {
  const { muted, border, secondaryButton, link: linkButton, errorBox, surface } = useSandboxStyles();
  const scroll = useTranscriptScroll({ count: rows.length, threshold: 40 });
  const { label, tone } = codeSessionStatus(session.status);
  const active = isCodeSessionActive(session);
  const finished = isCodeSessionFinished(session);
  // Cancelled before Claude Code ran (in the queue, or refused by the
  // backend once cancelled): the server settled it with no diff, and no
  // transcript or diff will ever be recorded.
  const neverStarted = codeSessionNeverRan(session);
  const dropped = Number(session.dropped_events_count) || 0;

  return (
    <div className={`pt-3 border-t space-y-2 ${border}`}>
      <div className="flex items-center justify-between gap-3">
        <div className="flex items-center gap-2 min-w-0">
          <StatusBadge tone={tone}>{label}</StatusBadge>
          <span className={`text-xs truncate ${muted}`}>
            {[sessionCounts(session), sessionModelLabel(session)].filter(Boolean).join(' · ')}
          </span>
        </div>
        <div className="flex items-center gap-2 shrink-0">
          <a
            href={dashboardPath(conversationPath(session.conversation_id || session.id))}
            onClick={(event) => { event.preventDefault(); navigateTo(conversationPath(session.conversation_id || session.id)); }}
            className={linkButton}
            data-testid="code-session-open-interaction"
          >
            Open in Interactions
          </a>
          {active && (
            <button type="button" onClick={onCancel} disabled={cancelling} className={`${secondaryButton} shrink-0 disabled:opacity-50`}>
              {cancelling ? 'Cancelling…' : 'Cancel'}
            </button>
          )}
        </div>
      </div>

      <p className={`text-xs whitespace-pre-wrap break-words max-h-24 overflow-y-auto ${muted}`}>{session.prompt}</p>

      {detailError && <div className={errorBox}>{detailError}</div>}

      <div
        {...scroll}
        className="max-h-96 overflow-y-auto rounded p-2 space-y-1.5"
        style={surface}
      >
        {!loaded && <p className={`text-xs ${muted}`}>Loading transcript…</p>}
        {loaded && rows.length === 0 && (
          <p className={`text-xs ${muted}`}>
            {session.status === 'queued' ? 'Waiting for the sandbox to start the agent…'
              : active ? 'The agent is starting…'
                : neverStarted ? 'Cancelled before the agent started.' : 'No transcript was recorded.'}
          </p>
        )}
        {rows.map((row) => <TranscriptRow key={row.key} row={row} />)}
        {dropped > 0 && (
          <p className={`text-xs italic ${muted}`}>
            {dropped} later event{dropped === 1 ? ' was' : 's were'} not kept: a transcript keeps its first 1,000.
          </p>
        )}
      </div>

      {session.error_message && (
        <pre className={`${errorBox} whitespace-pre-wrap break-words font-mono max-h-48 overflow-y-auto`}>{session.error_message}</pre>
      )}

      {session.evaluation_run_id && <FixVerification session={session} evaluationId={session.evaluation_id} sandboxId={session.sandbox_session_id} />}

      {finished && loaded && (
        <DiffView
          diff={session.diff}
          // The server's word: a session stopped mid-run has its diff
          // taken once its Claude Code has stopped.
          pending={isCodeSessionDiffPending(session)}
          onReload={onReload}
        />
      )}
    </div>
  );
}
