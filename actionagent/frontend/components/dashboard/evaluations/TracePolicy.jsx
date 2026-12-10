import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Badge, Button, Glyph, MONO } from '../primitives';
import {
  POLICY_PERMISSION_SENTENCE,
  POLICY_STATE_LABELS,
  enableRefusal,
  exhaustedSentence,
  judgeCallsLine,
  pauseReasonSentence,
  policyAnswerSentence,
  policyChanges,
  policyForm,
  policyMoves,
  policyRefusalSentence,
  policyWarnings,
  resetLine,
  shortVersion,
} from '../../../utils/traceEvaluations.mjs';

const HEADERS = { 'Content-Type': 'application/json', Accept: 'application/json' };
const STATE_TONES = { active: 'success', paused: 'warning', disabled: 'muted' };

// Every request answers with its status and JSON body; a body that is not
// JSON reads as empty.
async function request(path, init) {
  const response = await fetch(path, { headers: HEADERS, ...init });
  const body = await response.json().catch(() => ({}));
  return { ok: response.ok, status: response.status, body: body || {} };
}

// Whether, and how much of, an evaluation's agent's incoming traces are
// graded automatically: the state with the moves it allows, the sample
// percent, the caps on judge calls, cost and results per period, and the
// action the policy is limited to. Closed until opened, so an evaluation
// nobody is configuring loads nothing.
export default function TracePolicy({ evaluation }) {
  return <TracePolicyPanel key={evaluation.id} evaluation={evaluation} />;
}

function TracePolicyPanel({ evaluation }) {
  const [open, setOpen] = useState(false);
  // idle | loading | loaded | unavailable | failed
  const [phase, setPhase] = useState('idle');
  const [data, setData] = useState(null);
  // Fields the operator changed and has not saved, by form field.
  const [draft, setDraft] = useState({});
  const [providerAck, setProviderAck] = useState(false);
  const [ingestAck, setIngestAck] = useState(false);
  // The answer to the last write, shown beside the button that sent it.
  const [notice, setNotice] = useState(null);
  const [busy, setBusy] = useState(false);
  // One write at a time: a second press while one is in flight sends nothing.
  const inFlight = useRef(false);
  // An answer that arrives after the panel unmounted is dropped.
  const alive = useRef(true);
  useEffect(() => {
    alive.current = true;
    return () => { alive.current = false; };
  }, []);

  const path = `/api/evaluations/${encodeURIComponent(evaluation.id)}/trace_policy`;

  const load = useCallback(() => {
    setPhase('loading');
    request(path)
      .then(({ ok, body }) => {
        if (!alive.current) return;
        if (!ok) { setPhase('failed'); return; }
        if (body.available === false) { setPhase('unavailable'); return; }
        setData(body);
        setPhase('loaded');
      })
      .catch(() => { if (alive.current) setPhase('failed'); });
  }, [path]);

  const toggle = (event) => {
    event.stopPropagation();
    if (!open) load();
    setOpen(!open);
  };

  const policy = data?.policy || null;
  const saved = policy ? policyForm(policy) : null;
  const form = { ...policyForm(policy), ...draft };
  const readiness = data?.readiness || {};
  const judge = readiness.judge || {};
  const state = policy?.state || 'disabled';
  const allowed = data?.permissions?.manage_evaluation_policies !== false;
  const changes = policyChanges(form, saved);
  const changed = Object.keys(changes).length > 0;
  const askProviderAck = Boolean(judge.needed) && !policy?.provider_ack_at;
  const askIngestAck = Boolean(readiness.open_ingest) && !policy?.open_ingest_ack_at;

  const edit = (field) => (event) => {
    const { value } = event.target;
    setDraft((current) => ({ ...current, [field]: value }));
    setNotice(null);
  };

  // Sends one PUT. +target+ names the button that sent it, so a refusal is
  // shown beside that button. A saved answer is the whole GET body.
  const send = (target, params, { clearDraft }) => {
    if (inFlight.current) return;
    inFlight.current = true;
    setBusy(true);
    setNotice(null);
    request(path, { method: 'PUT', body: JSON.stringify({ policy: params }) })
      .then(({ ok, status, body }) => {
        if (!alive.current) return;
        if (ok && body.available !== false) {
          setData(body);
          const next = policyForm(body.policy);
          // A save clears every edit; a state change keeps the edits that
          // still differ from what is now saved.
          setDraft((current) => (clearDraft ? {} : Object.fromEntries(
            Object.entries(current).filter(([field, value]) => value !== next[field]),
          )));
          setProviderAck(false);
          setIngestAck(false);
        } else {
          setNotice({ target, text: policyAnswerSentence(status, body) });
        }
      })
      .catch(() => { if (alive.current) setNotice({ target, text: 'Could not reach the dashboard.' }); })
      .finally(() => {
        inFlight.current = false;
        if (alive.current) setBusy(false);
      });
  };

  // A state button sends the state alone; moving to active carries the
  // boxes the operator ticked. Before the first save the form's values go
  // with it, so the policy created is the one shown.
  const move = (next) => (event) => {
    event.stopPropagation();
    const params = policy ? {} : policyChanges(form, null);
    params.state = next;
    if (next === 'active') {
      if (providerAck) params.acknowledge_provider_processing = true;
      if (ingestAck) params.acknowledge_open_ingest = true;
    }
    send(`state:${next}`, params, { clearDraft: !policy });
  };

  const save = (event) => {
    event.preventDefault();
    event.stopPropagation();
    send('save', policy ? changes : policyChanges(form, null), { clearDraft: true });
  };

  const muted = { fontFamily: MONO, fontSize: 11, color: 'var(--color-text-muted)' };
  const cell = { fontSize: 13, color: 'var(--color-text-cell)' };
  const inputStyle = {
    padding: '4px 8px', borderRadius: 6, fontSize: 13, fontFamily: 'inherit', boxSizing: 'border-box',
    background: 'var(--color-card)', border: '1px solid var(--color-border-strong)', color: 'var(--color-text-primary)',
  };
  const label = { display: 'flex', flexDirection: 'column', gap: 4, ...muted };
  const alert = (target) => notice?.target === target && (
    <span role="alert" data-testid="trace-policy-notice" style={{ fontSize: 13, color: 'var(--color-error)' }}>{notice.text}</span>
  );

  const renderLoaded = () => {
    const warnings = policyWarnings(readiness, { multiTenant: Boolean(window.ACTIVE_AGENT_DASHBOARD?.meta?.multiTenant) });
    const actions = [...new Set([...(readiness.actions || []), ...(form.agentAction ? [form.agentAction] : [])])];
    const period = policy?.period;
    const reset = resetLine(policy);
    // Any refusal activating would meet, named before the operator presses
    // Enable (or Resume).
    const refusal = enableRefusal(readiness, { state, policy, judgeCallCap: form.judgeCallCap });
    // A rules-only evaluation never asks the judge, so its judge caps and
    // cost do not apply.
    const judgeNeeded = judge.needed !== false;

    return (
      <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
        <span style={{ ...cell, color: 'var(--color-text-secondary)', textWrap: 'pretty' }}>
          Grades a sample of this agent's incoming traces against this evaluation as they arrive, within the caps below.
          {data.version && (
            <> Grades against version <code style={{ fontFamily: MONO }} data-testid="trace-policy-version">{shortVersion(data.version)}</code>.</>
          )}
          {data.project?.name && <> Project: {data.project.name}.</>}
        </span>

        {!allowed && <p data-testid="trace-policy-permission" style={{ margin: 0, ...cell }}>{POLICY_PERMISSION_SENTENCE}</p>}

        {policy?.state === 'paused' && policy.pause_reason && (
          <p role="status" data-testid="trace-policy-pause-reason" style={{ margin: 0, ...cell, color: 'var(--color-warning-text)' }}>
            {pauseReasonSentence(policy.pause_reason)}
          </p>
        )}

        {warnings.length > 0 && (
          <ul data-testid="trace-policy-warnings" style={{ listStyle: 'none', margin: 0, padding: 0, display: 'flex', flexDirection: 'column', gap: 4 }}>
            {warnings.map((warning) => (
              <li key={warning.key} data-warning={warning.key} style={{ ...cell, display: 'flex', gap: 6 }}>
                <Glyph kind="fault" color="var(--color-warning)" />
                <span>{warning.text}</span>
              </li>
            ))}
          </ul>
        )}

        <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }} data-testid="trace-policy-state">
          <span style={muted}>State</span>
          <Badge tone={STATE_TONES[state]} testId="trace-policy-state-badge">{POLICY_STATE_LABELS[state] || state}</Badge>
          {policyMoves(state).map((choice) => (
            <span key={choice.state} style={{ display: 'inline-flex', alignItems: 'center', gap: 6, flexWrap: 'wrap' }}>
              <Button
                variant={choice.state === 'active' ? 'primary' : 'secondary'}
                size="sm"
                disabled={busy || !allowed}
                onClick={move(choice.state)}
              >
                {choice.label}
              </Button>
              {alert(`state:${choice.state}`)}
            </span>
          ))}
          {policy?.pending_results > 0 && <span style={muted}>{policy.pending_results} waiting to finish</span>}
        </div>
        {state === 'active' && (
          <span style={muted} data-testid="trace-policy-pause-help">Traces already queued for grading are dropped, not graded later.</span>
        )}
        {refusal && (
          <span style={{ ...cell, color: 'var(--color-text-secondary)' }}>
            {state === 'paused' ? 'Resuming' : 'Enabling'} now would be refused: {policyRefusalSentence(refusal, refusal === 'judge_unavailable' ? judge.reason : null)}
          </span>
        )}

        {(askProviderAck || askIngestAck) && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
            {askProviderAck && (
              <label style={{ ...cell, display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                <input
                  type="checkbox"
                  aria-label="Send captured answers to the judge"
                  checked={providerAck}
                  disabled={!allowed}
                  onChange={(event) => setProviderAck(event.target.checked)}
                  style={{ accentColor: 'var(--color-accent-ui)' }}
                />
                <span>Send the captured answers of sampled traces to {judge.provider || 'the judge\'s provider'}{judge.model ? ` (${judge.model})` : ''}</span>
              </label>
            )}
            {askIngestAck && (
              <label style={{ ...cell, display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                <input
                  type="checkbox"
                  aria-label="Enable with an open ingest endpoint"
                  checked={ingestAck}
                  disabled={!allowed}
                  onChange={(event) => setIngestAck(event.target.checked)}
                  style={{ accentColor: 'var(--color-accent-ui)' }}
                />
                <span>
                  Anyone who can reach this dashboard's ingest endpoint can add traces, spend this budget and choose the text sent to the judge. Enable anyway
                </span>
              </label>
            )}
          </div>
        )}

        {policy && period && (
          <div data-testid="trace-policy-period" style={{ display: 'flex', flexDirection: 'column', gap: 2, ...cell }}>
            {(judgeNeeded || reset) && (
              <span>
                {[judgeNeeded && judgeCallsLine(policy), reset].filter(Boolean).join(' · ')}
              </span>
            )}
            <span style={muted}>
              {Number(period.results || 0).toLocaleString('en-US')} of {Number(policy.result_cap || 0).toLocaleString('en-US')} results
              {judgeNeeded && period.cost_usd != null && ` · $${Number(period.cost_usd).toFixed(4)} spent`}
              {judgeNeeded && policy.cost_cap_usd != null && ` of $${Number(policy.cost_cap_usd).toFixed(4)}`}
              {judgeNeeded && period.unpriced_calls > 0 && ` · ${period.unpriced_calls} unpriced`}
            </span>
            {period.exhausted && (
              <span role="status" data-testid="trace-policy-exhausted" style={{ color: 'var(--color-error)' }}>{exhaustedSentence(period.exhausted)}</span>
            )}
          </div>
        )}

        <form onSubmit={save} style={{ display: 'flex', flexWrap: 'wrap', alignItems: 'flex-end', gap: 12 }}>
          <label style={label}>
            Grade (% of traces)
            <input
              type="number" min="0" max="100" step="any"
              aria-label="Grade percent"
              value={form.percent}
              disabled={!allowed}
              onChange={edit('percent')}
              style={{ ...inputStyle, width: 90, fontFamily: MONO }}
            />
          </label>
          <span style={{ ...label, flexDirection: 'column' }}>
            Judge calls per
            <span style={{ display: 'flex', gap: 6 }}>
              <input
                type="number" min="0" step="1"
                aria-label="Judge calls per period"
                value={form.judgeCallCap}
                disabled={!allowed}
                onChange={edit('judgeCallCap')}
                style={{ ...inputStyle, width: 100, fontFamily: MONO }}
              />
              <select aria-label="Period" value={form.capPeriod} disabled={!allowed} onChange={edit('capPeriod')} style={inputStyle}>
                <option value="day">day</option>
                <option value="month">month</option>
              </select>
            </span>
          </span>
          <label style={label}>
            Cost cap (USD, optional)
            <input
              type="number" min="0" step="any"
              aria-label="Cost cap (USD)"
              value={form.costCap}
              disabled={!allowed}
              onChange={edit('costCap')}
              placeholder="none"
              style={{ ...inputStyle, width: 110, fontFamily: MONO }}
            />
          </label>
          <label style={label}>
            Results per period
            <input
              type="number" min="1" step="1"
              aria-label="Results per period"
              value={form.resultCap}
              disabled={!allowed}
              onChange={edit('resultCap')}
              style={{ ...inputStyle, width: 110, fontFamily: MONO }}
            />
          </label>
          <label style={label}>
            Action
            <select aria-label="Action" value={form.agentAction} disabled={!allowed} onChange={edit('agentAction')} style={inputStyle}>
              <option value="">Every action</option>
              {actions.map((action) => <option key={action} value={action}>{action}</option>)}
            </select>
          </label>
          <span style={{ display: 'inline-flex', alignItems: 'center', gap: 6, flexWrap: 'wrap' }}>
            <Button type="submit" size="sm" disabled={busy || !allowed || !(changed || !policy || readiness.match_stale)}>
              {busy ? 'Saving…' : 'Save'}
            </Button>
            {alert('save')}
          </span>
        </form>
      </div>
    );
  };

  return (
    <section
      aria-label="Trace grading policy"
      data-testid="trace-policy"
      style={{ display: 'flex', flexDirection: 'column', gap: 10, paddingTop: 12, borderTop: '1px solid var(--color-border-light)' }}
    >
      <button
        type="button"
        aria-expanded={open}
        onClick={toggle}
        style={{ display: 'flex', alignItems: 'center', gap: 6, background: 'transparent', border: 'none', padding: 0, cursor: 'pointer', ...muted }}
      >
        <Glyph kind="chevron" open={open} />
        Grade incoming traces
        {phase === 'loaded' && policy && <span style={{ color: 'var(--color-text-cell)' }}>· {(POLICY_STATE_LABELS[state] || state).toLowerCase()}</span>}
      </button>

      {open && phase === 'loading' && <p style={{ margin: 0, ...cell }}>Loading the trace grading policy…</p>}
      {open && phase === 'unavailable' && <p style={{ margin: 0, ...cell }}>Trace evaluation is not set up on this dashboard yet.</p>}
      {open && phase === 'failed' && (
        <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
          <span role="alert" style={{ fontSize: 13, color: 'var(--color-error)' }}>Could not load the trace grading policy.</span>
          <Button size="sm" onClick={(event) => { event.stopPropagation(); load(); }}>Try again</Button>
        </div>
      )}
      {open && phase === 'loaded' && data && renderLoaded()}
    </section>
  );
}
