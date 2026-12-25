import React, { useCallback, useEffect, useState } from 'react';
import { Badge, Button, statusTone } from '../primitives';
import SandboxClaudeLogin, { FlowDialog, loginInputStyle, loginPanelStyle } from '../SandboxClaudeLogin';
import ChangesView from '../ChangesView';
import BrowserPanel from '../BrowserPanel';
import DraftPullRequestPanel from '../DraftPullRequestPanel';
import FixVerification from './FixVerification';
import { selectionModelLabels } from '../../../utils/evaluationRuns.mjs';
import { dashboardPath } from '../../../utils/dashboardPath';
import { conversationPath } from '../../../utils/codeConversations.mjs';
import { pullRequestStatus } from '../../../utils/draftPullRequests.mjs';

const RUNNER_LABEL = { codex: 'OpenAI Codex', claude_code: 'Claude Code' };
const note = { margin: 0, fontSize: 13, lineHeight: '20px', color: 'var(--color-text-secondary)' };

function connectionLabel(runner, auth, credentialMode) {
  if (auth.mode === 'local_login') {
    const method = auth.login?.auth_method;
    return method ? `Local CLI login · ${method}` : 'Local CLI login';
  }
  if (runner === 'claude_code' && auth.mode === 'sandbox_login' && credentialMode !== 'api_key') return 'Claude subscription in this sandbox';
  return runner === 'codex' ? 'OpenAI API key' : 'Anthropic API key';
}

function checkoutEnded(sandbox) {
  return sandbox && (['completed', 'expired', 'failed'].includes(sandbox.status) || Date.parse(sandbox.expires_at) <= Date.now());
}
const checkoutReady = sandbox => sandbox?.status === 'ready' && !checkoutEnded(sandbox);

function FixProgress({ session, checkoutUnavailable }) {
  const verification = session.verification || {};
  const pr = session.pull_request;
  const reviewable = session.status === 'succeeded' && session.diff;
  const prStatus = pr && pullRequestStatus(pr);
  const waiting = ['failed', 'cancelled'].includes(session.status) || (session.status === 'succeeded' && !session.diff && !session.diff_pending);
  const evalLabel = verification.error ? 'Failed' : verification.status || (waiting ? 'Did not run' : 'Pending');
  const stages = [
    ['Development', session.status, statusTone(session.status)],
    ['Evaluation', evalLabel, verification.error ? 'error' : statusTone(verification.status)],
    ['Pull request', prStatus?.label || (reviewable && !checkoutUnavailable ? 'Ready to draft' : 'No PR yet'),
      ({ success: 'success', error: 'error', progress: 'info' })[prStatus?.tone] || 'muted'],
  ];
  return <dl aria-label="Fix progress" className="aa-fix-progress">
    {stages.map(([label, value, tone]) => <div key={label}>
      <dt>{label}</dt><dd><Badge tone={tone}>{value}</Badge></dd>
    </div>)}
  </dl>;
}

const sameFix = (left, right) => left?.kind === right?.kind && (right?.kind === 'instruction' ? left?.quote === right?.quote : left?.fault === right?.fault)
  && [...(left?.scenario_keys || [])].sort().join('\0') === [...(right?.scenario_keys || [])].sort().join('\0')
  && (!(right?.models || []).length || [...(left?.models || [])].sort().join('\0') === [...right.models].sort().join('\0'));

// Polls and sign-in callbacks can refresh the same open workspace at once.
const pending = new Map();
const loadFixWorkspace = (endpoint) => {
  if (!pending.has(endpoint)) {
    pending.set(endpoint, (async () => {
      const response = await fetch(endpoint);
      const data = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(data.error || 'Could not load the fix workspace.');
      return data;
    })().finally(() => pending.delete(endpoint)));
  }
  return pending.get(endpoint);
};

export default function ImplementFixButton({ item, evaluation, run }) {
  const [open, setOpen] = useState(false);
  const [context, setContext] = useState(null);
  const [sandboxId, setSandboxId] = useState('');
  const [error, setError] = useState(null);
  const [busy, setBusy] = useState(false);
  const [sessionId, setSessionId] = useState(null);
  const [chosenRunner, setChosenRunner] = useState('');
  const [rerun, setRerun] = useState(null);
  const [bootId, setBootId] = useState(null);
  const endpoint = `/api/evaluations/${evaluation?.id}/runs/${run?.id}/fixes`;
  const load = useCallback(async () => {
    const data = await loadFixWorkspace(endpoint);
    setContext(data);
    setSandboxId((current) => current || data.sandboxes?.find(checkoutReady)?.session_id || '');
    return data;
  }, [endpoint]);
  useEffect(() => {
    if (!open || !evaluation?.id || !run?.id) return undefined;
    let stopped = false;
    let timer;
    const poll = async () => {
      try { await load(); } catch (e) { if (!stopped) setError(e.message); }
      if (!stopped) timer = setTimeout(poll, 2500);
    };
    poll();
    return () => { stopped = true; clearTimeout(timer); };
  }, [load, open, evaluation?.id, run?.id]);
  if (!evaluation?.id || !run?.id || !['fault', 'instruction'].includes(item.kind)) return null;
  const sessions = (context?.code_sessions || []).filter((session) => sameFix(session.fix_item, item));
  const sandboxes = context?.sandboxes || [];
  const readySandboxes = sandboxes.filter(checkoutReady);
  const lookupSandbox = id => sandboxes.find(candidate => candidate.session_id === id);
  // One live attempt or published branch is enough to keep this fix on its current workflow.
  const canReplaceCheckout = sessions.length > 0 && sessions.every(attempt => {
    const pr = attempt.pull_request;
    return checkoutEnded(lookupSandbox(attempt.sandbox_session_id))
      && (!pr || (pr.status === 'failed' && !pr.head_commit && !pr.number && !pr.url));
  });
  const replacing = sessionId === 'new' && canReplaceCheckout;
  const session = replacing ? null : sessions.find(candidate => candidate.id === sessionId) || sessions[0];
  const selectedCheckout = lookupSandbox(session?.sandbox_session_id || sandboxId);
  const sandbox = session || (selectedCheckout && !checkoutEnded(selectedCheckout)) ? selectedCheckout : readySandboxes[0];
  const active = session && (['queued', 'running'].includes(session.status) || (session.status === 'succeeded' && session.diff && !session.verification?.error && !['complete', 'failed'].includes(session.verification?.status)));
  const runners = context?.runners || {};
  const runnerIds = Object.keys(RUNNER_LABEL);
  const runner = chosenRunner || session?.runner || runnerIds.find((id) => runners[id]?.supported && runners[id].connected)
    || runnerIds.find((id) => runners[id]?.supported) || 'claude_code';
  const auth = runners[runner];
  const credentialMode = sandbox?.claude_login?.credential_mode;
  const needsSandboxLogin = runner === 'claude_code' && auth?.mode === 'sandbox_login';
  const connected = auth?.supported && (needsSandboxLogin ? Boolean(credentialMode) : auth.connected);
  const canStart = checkoutReady(sandbox) && connected && context.supported && !auth.refusal && !active && !busy;
  // A runner receives its sidecar credentials when its turn starts. Bring up
  // the browser before launching the turn so the viewer and runner share it.
  const prepareBrowser = async () => {
    if (!context.browser_modes?.length || sandbox.browser?.status === 'running') return;
    if (sandbox.browser?.status === 'starting') throw new Error('The browser is starting. Try again once it is ready.');
    const mode = context.browser_modes.includes('headless') ? 'headless' : context.browser_modes[0];
    const response = await fetch(`/api/sandboxes/${encodeURIComponent(sandbox.session_id)}/browser`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ mode }),
    });
    const data = await response.json();
    if (!response.ok || data.browser?.status !== 'running') throw new Error(data.error || 'The checkout browser is not ready yet.');
  };
  const implement = async (previous = null) => {
    if (!canStart) return;
    setBusy(true); setError(null);
    try {
      await prepareBrowser();
      const response = await fetch(`/api/sandboxes/${encodeURIComponent(sandbox.session_id)}/code_sessions`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          runner, evaluation_run_id: run.id, previous_code_session_id: previous?.id,
          fix_item: { target: (previous || (replacing && sessions[0]))?.fix_item?.target, kind: item.kind, fault: item.fault, quote: item.quote, scenario_keys: item.scenario_keys, models: item.models },
        }),
      });
      const data = await response.json();
      if (!response.ok) throw new Error(data.error || 'Could not start this fix.');
      setSessionId(data.code_session.id);
      await load();
    } catch (e) { setError(e.message); }
    finally { setBusy(false); }
  };
  const reevaluate = async () => {
    if (busy || !checkoutReady(sandbox) || !item.scenario_keys?.length) return;
    const models = item.models?.length ? item.models : selectionModelLabels(run);
    if (!models.length) { setError('The original models were not recorded for this fix.'); return; }
    setBusy(true);
    setError(null);
    try {
      await prepareBrowser();
      const response = await fetch(`/api/evaluations/${evaluation.id}/run`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ sandbox_id: sandbox.session_id, keys: item.scenario_keys, models, browser: Boolean(context.browser_modes?.length || sandbox.browser?.status === 'running') }),
      });
      const data = await response.json();
      if (!response.ok) throw new Error(data.error || 'Could not reevaluate the checkout.');
      setRerun({ id: data.run.id, sandboxId: sandbox.session_id });
    } catch (e) { setError(e.message); }
    finally { setBusy(false); }
  };
  const boot = async () => {
    if (busy || !context?.project) return;
    setBusy(true);
    setError(null);
    try {
      const response = await fetch(`/api/projects/${context.project.id}/boot`, { method: 'POST' });
      const data = await response.json();
      if (!response.ok) throw new Error(data.error || 'Open the project to finish sandbox setup.');
      setBootId(data.sandbox.session_id);
      setSandboxId(data.sandbox.session_id);
      await load();
    } catch (e) { setError(e.message); }
    finally { setBusy(false); }
  };
  const refresh = () => load().catch((e) => setError(e.message));
  const completedPR = ['merged', 'closed'].includes(session?.pull_request?.state);
  const canRetry = session && !active && !completedPR && checkoutReady(sandbox);
  const fixText = item.quote || item.recommendation;
  const scenarioCount = item.scenario_keys?.length || 0;
  const tracked = context ? sessions.length > 0 : item.attempts?.some(scope => sameFix({ ...item, ...scope }, item));
  return <>
    <button type="button" data-testid="fix-draft-pr" className="aa-fix-launch" title="Open this fix in a checkout sandbox" onClick={() => { setOpen(true); setError(null); }}>
      {fixText && <span>{fixText}</span>}
      <strong>{tracked ? 'Track fix' : 'Draft PR'}</strong>
    </button>
    {session?.verification?.status === 'complete' && <span style={note}>{session.verification.counts?.fixed || 0} fixed · {session.verification.counts?.regressed || 0} regressed</span>}
    {open && <FlowDialog title="Draft PR for suggested fix" onClose={() => setOpen(false)}>
      <div><p style={{ margin: 0 }}>{fixText}</p>
        <p style={{ ...note, marginTop: 6 }}>{evaluation.name} · {scenarioCount} {scenarioCount === 1 ? 'scenario' : 'scenarios'} · {item.models?.join(', ') || 'original models'}</p>
      </div>
      {!context && !error && <p role="status">Loading fix workspace…</p>}
      {(sessions.length > 1 || replacing) && <label className="aa-fix-label">Fix attempt
        <select style={loginInputStyle} value={replacing ? 'new' : session.id} onChange={(e) => { setSessionId(Number(e.target.value)); setChosenRunner(''); }}>
          {replacing && <option value="new">New checkout</option>}
          {sessions.map((attempt) => <option key={attempt.id} value={attempt.id}>#{attempt.id} · {RUNNER_LABEL[attempt.runner] || 'Claude Code'} · {attempt.status}</option>)}
        </select>
      </label>}
      {session && <>
        <FixProgress session={session} checkoutUnavailable={checkoutEnded(sandbox)} />
        <div className="aa-fix-links">
          <a href={dashboardPath(conversationPath(session.conversation_id || session.id))}>Open sandbox session</a>
          {session.pull_request?.url && <a href={session.pull_request.url} target="_blank" rel="noreferrer">View PR #{session.pull_request.number} on GitHub</a>}
        </div>
      </>}
      {session && canReplaceCheckout && context?.project && <div style={loginPanelStyle}>
        <p style={note}>This checkout has ended. Start a fresh attempt from the repository and keep this attempt’s transcript and results here.</p>
        <Button size="sm" disabled={busy || !context.supported} onClick={() => {
          setSessionId('new'); setSandboxId(readySandboxes[0]?.session_id || ''); setChosenRunner(session.runner || ''); setError(null);
        }}>Start in another checkout</Button>
      </div>}
      {!session && context?.project && !context.supported && <p role="alert">This backend cannot refresh the checkout for verification.</p>}
      {!session && readySandboxes.length > 0 && <label className="aa-fix-label">Checkout sandbox
        <select style={loginInputStyle} value={sandbox?.session_id || ''} onChange={(event) => setSandboxId(event.target.value)}>
          {readySandboxes.map((candidate) => <option key={candidate.session_id} value={candidate.session_id}>{candidate.repository} · {candidate.repository_ref} · {candidate.session_id.slice(0, 8)}</option>)}
        </select>
      </label>}
      {context && !sandbox && !session && <div style={loginPanelStyle}>
        <p style={note}>{context.project ? 'Start a checkout to work on this fix.' : 'Link this evaluation to its repository in Projects to start a checkout.'}</p>
        <div className="aa-fix-links">
          {context.project && <Button size="sm" onClick={boot} disabled={busy || !context.supported}>Start checkout sandbox</Button>}
          <a href={dashboardPath(context.project ? `/projects/${context.project.id}` : '/projects')}>Open {context.project?.name || 'Projects'}</a>
          <Button size="sm" onClick={refresh}>Check again</Button>
        </div>
      </div>}
      {bootId && sandbox && sandbox.status !== 'ready' && <p role="status">Sandbox {sandbox.status}. {sandbox.error_message}</p>}
      {context?.project && (!session || canRetry) && <div>
        <label className="aa-fix-label">Coding agent
          <select style={loginInputStyle} value={runner} onChange={(e) => setChosenRunner(e.target.value)}>
            {runnerIds.map((id) => <option key={id} value={id} disabled={!runners[id]?.supported}>
              {RUNNER_LABEL[id]}{!runners[id]?.supported ? ' (unavailable)' : ''}
            </option>)}
          </select>
        </label>
        {auth && <p style={{ ...note, marginTop: 6 }}>
          {auth.supported ? connectionLabel(runner, auth, credentialMode) : auth.refusal || 'Unavailable on this backend.'}
          {auth.supported && (connected ? ' · Connected' : ' · Connection required')}
        </p>}
        {auth?.refusal && auth.supported && <p style={note}>{auth.refusal}</p>}
        {!connected && <a href={dashboardPath('/settings?tab=integrations')}>Coding agent settings</a>}
      </div>}
      {checkoutReady(sandbox) && needsSandboxLogin && (!session || canRetry) && <SandboxClaudeLogin sandbox={sandbox} onChange={load} />}
      {!session && sandbox && <div>
        <Button variant="primary" onClick={() => implement()} disabled={!canStart}>{busy ? 'Starting…' : `Start fix with ${RUNNER_LABEL[runner]}`}</Button>
        <p style={{ ...note, marginTop: 8 }}>The coding agent edits this checkout. Review its changes to open a draft PR, and follow the affected scenarios here.</p>
      </div>}
      {session && <>
        <div className="aa-fix-links"><Badge tone={statusTone(session.status)}>{RUNNER_LABEL[session.runner] || 'Claude Code'} · {session.status}</Badge>
          {['queued', 'running'].includes(session.status) && sandbox &&
            <Button size="sm" onClick={async () => {
              try {
                const response = await fetch(`/api/sandboxes/${encodeURIComponent(sandbox.session_id)}/code_sessions/${session.id}/cancel`, { method: 'POST' });
                if (!response.ok) throw new Error('Could not cancel this session.');
                await load();
              } catch (e) { setError(e.message); }
            }}>Cancel session</Button>}
        </div>
        {session.error_message && <p role="alert" style={note}>{session.error_message}</p>}
        {session.result && <p style={{ ...note, whiteSpace: 'pre-wrap' }}>{session.result}</p>}
        {session.diff && (
          <details open key={session.id}>
            <summary className="cursor-pointer text-sm font-medium mb-2">Checkout changes after this fix</summary>
            <ChangesView diff={session.diff} />
          </details>
        )}
        {sandbox && ((!checkoutEnded(sandbox) && session.status === 'succeeded' && session.diff) || session.pull_request) &&
          <DraftPullRequestPanel key={`pr-${session.id}`} sandbox={sandbox} codeSession={session} evaluationId={evaluation.id} />}
        <FixVerification key={`eval-${session.id}`} session={session} evaluationId={evaluation.id} sandboxId={checkoutReady(sandbox) ? sandbox.session_id : null}
          onRetry={canRetry && canStart ? () => implement(session) : undefined} />
      </>}
      {checkoutReady(sandbox) && context?.browser_modes?.length > 0 &&
        <BrowserPanel key={sandbox.session_id} sandbox={sandbox} modes={context.browser_modes} watchOnOpen handBackLabel="Hand back to agent" onChange={refresh} />}
      {sandbox?.runtime_server_key && checkoutReady(sandbox) && !active && (
        rerun?.sandboxId === sandbox.session_id
          ? <a href={dashboardPath(`/evaluations/${evaluation.id}/runs/${rerun.id}`)}>Open reevaluation run</a>
          : <Button size="sm" onClick={reevaluate} disabled={busy || !item.scenario_keys?.length}>Reevaluate current checkout</Button>
      )}
      {error && <p role="alert" style={{ ...note, color: 'var(--color-error-text)' }}>{error}</p>}
    </FlowDialog>}
  </>;
}
