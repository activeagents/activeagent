import React, { useCallback, useEffect, useRef, useState } from 'react';
import { telemetryColors } from './TelemetryObject';
import { Badge } from './primitives';
import { dashboardPath } from '../../utils/dashboardPath';
import { evaluationLinkPath } from '../../utils/evaluationLinks.mjs';
import {
  OUTCOME_LABELS,
  PERMISSION_SENTENCE,
  STATE_LABELS,
  answerSentence,
  criterionPreview,
  inputLine,
  outcomeTone,
  refusalSentence,
  resultAction,
  scoreText,
  shortVersion,
  withCriteria,
} from '../../utils/traceEvaluations.mjs';

const POLL_MS = 3000;
const HEADERS = { 'Content-Type': 'application/json', Accept: 'application/json' };
const SOURCES = { manual: 'graded by hand', auto: 'graded automatically' };

// Every request answers with its status and JSON body; a body that is not
// JSON reads as empty.
async function request(path, init) {
  const response = await fetch(path, { headers: HEADERS, ...init });
  const body = await response.json().catch(() => ({}));
  return { ok: response.ok, status: response.status, body: body || {} };
}

// Grading one saved trace with an evaluation: what the trace captured, which
// of its agent's evaluations can grade it and what each criterion would do,
// and every result the trace already has. Closed until opened, so a trace
// nobody is grading loads nothing.
//
// The panel belongs to one trace. Keying it on the trace's id makes a new
// trace mount a fresh panel: the old one closes, drops what it loaded, and its
// poll timer is cleared by its effect's cleanup, as on any unmount.
export default function TraceEvaluations({ trace, darkMode }) {
  return <TraceEvaluationsPanel key={trace.id} trace={trace} darkMode={darkMode} />;
}

function TraceEvaluationsPanel({ trace, darkMode }) {
  const colors = telemetryColors(darkMode);
  const [open, setOpen] = useState(false);
  // idle | loading | loaded | unavailable | failed
  const [phase, setPhase] = useState('idle');
  const [data, setData] = useState(null);
  const [results, setResults] = useState([]);
  const [selected, setSelected] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState(null);
  const [cardNotices, setCardNotices] = useState({});
  // Results whose retry is in flight: their button is disabled until the
  // answer arrives, so a double click sends one request.
  const [retrying, setRetrying] = useState({});
  const retryingRef = useRef(new Set());
  // An answer that arrives after the panel unmounted is dropped.
  const alive = useRef(true);
  useEffect(() => {
    alive.current = true;
    return () => { alive.current = false; };
  }, []);

  // Answers about a result can arrive out of order. Each one is stamped with a
  // rising number: a read when it is sent, a write when its answer arrives,
  // since the server has saved the write by then. Retry and an Evaluate that
  // creates a result (answered 202) are writes. An Evaluate answered 200 found
  // a result the trace already has and wrote nothing, so it is stamped when
  // it is sent, like a read: its answer is the result as the server read it,
  // which a poll answered in between may have overtaken. A shown result
  // remembers the stamp of the answer it came from, and an answer stamped
  // earlier is dropped, so a read sent before a retry was answered cannot put
  // back the result as it was before the retry. Criteria asked
  // for still fill in a summary of the same grade, whichever answered first
  // (withCriteria), so a panel reopened while Show criteria was in flight
  // keeps them.
  const stamps = useRef({ last: 0, shown: new Map() });
  const stamp = useCallback(() => {
    stamps.current.last += 1;
    return stamps.current.last;
  }, []);
  const accept = useCallback((id, at) => {
    if (at <= (stamps.current.shown.get(String(id)) || 0)) return false;
    stamps.current.shown.set(String(id), at);
    return true;
  }, []);

  const merge = useCallback((result, at) => {
    if (!result) return;
    if (!accept(result.id, at)) {
      setResults((list) => list.map((row) => (row.id === result.id ? withCriteria(row, result) : row)));
      return;
    }
    setResults((list) => (list.some((row) => row.id === result.id)
      ? list.map((row) => (row.id === result.id ? result : row))
      : [result, ...list]));
  }, [accept]);

  const load = useCallback(() => {
    setPhase('loading');
    const at = stamp();
    request(`/api/traces/${encodeURIComponent(trace.id)}/evaluations`)
      .then(({ ok, body }) => {
        if (!alive.current) return;
        if (!ok) { setPhase('failed'); return; }
        if (body.available === false) { setPhase('unavailable'); return; }
        setData(body);
        // A result answered after this list was asked for keeps that answer,
        // in the list's own order. One the list does not hold yet (made by
        // Evaluate) goes first; one that answered 404 stays out.
        const kept = new Set();
        stamps.current.shown.forEach((shownAt, id) => { if (shownAt > at) kept.add(id); });
        (body.results || []).forEach((row) => { if (!kept.has(String(row.id))) accept(row.id, at); });
        setResults((list) => {
          const shown = new Map(list.map((row) => [String(row.id), row]));
          const listed = new Set((body.results || []).map((row) => String(row.id)));
          return [
            ...list.filter((row) => kept.has(String(row.id)) && !listed.has(String(row.id))),
            ...(body.results || []).flatMap((row) => {
              const id = String(row.id);
              if (!kept.has(id)) return [shown.has(id) ? withCriteria(row, shown.get(id)) : row];
              return shown.has(id) ? [shown.get(id)] : [];
            }),
          ];
        });
        // Keep the earlier choice only while it is still offered.
        const offered = (body.evaluations || []).map((evaluation) => String(evaluation.id));
        setSelected((current) => (offered.includes(current) ? current : (offered[0] ?? '')));
        setPhase('loaded');
      })
      .catch(() => { if (alive.current) setPhase('failed'); });
  }, [trace.id, stamp, accept]);

  // A result that answers 404 is gone (its trace or evaluation was deleted):
  // it leaves the list, so it is not polled again.
  const refresh = useCallback((id) => {
    const at = stamp();
    request(`/api/trace_evaluations/${encodeURIComponent(id)}`)
      .then(({ ok, status, body }) => {
        if (!alive.current) return;
        if (ok) merge(body.result, at);
        else if (status === 404 && accept(id, at)) setResults((list) => list.filter((row) => String(row.id) !== String(id)));
      })
      .catch(() => {});
  }, [merge, stamp, accept]);

  // A shown result that is not complete is read again every few seconds.
  const pending = results.filter((row) => row.status !== 'complete').map((row) => row.id).join(',');
  useEffect(() => {
    if (!open || !pending) return undefined;
    const timer = setInterval(() => pending.split(',').forEach(refresh), POLL_MS);
    return () => clearInterval(timer);
  }, [open, pending, refresh]);

  const toggle = (event) => {
    event.stopPropagation();
    if (!open) load();
    setOpen(!open);
  };

  // The evaluation the select shows: the earlier choice while it is offered,
  // otherwise the first one. Evaluate grades exactly this one.
  const evaluations = data?.evaluations || [];
  const chosen = evaluations.find((evaluation) => String(evaluation.id) === selected) || evaluations[0];

  const evaluate = (event) => {
    event.stopPropagation();
    if (!chosen) return;
    setBusy(true);
    setNotice(null);
    const at = stamp();
    request(`/api/traces/${encodeURIComponent(trace.id)}/evaluations`, {
      method: 'POST',
      body: JSON.stringify({ evaluation_id: chosen.id }),
    })
      .then(({ ok, status, body }) => {
        if (!alive.current) return;
        if (ok && body.result) merge(body.result, status === 202 ? stamp() : at);
        else setNotice(answerSentence(status, body));
      })
      .catch(() => { if (alive.current) setNotice('Could not reach the dashboard.'); })
      .finally(() => { if (alive.current) setBusy(false); });
  };

  const retry = (result) => {
    if (retryingRef.current.has(result.id)) return;
    retryingRef.current.add(result.id);
    setRetrying((ids) => ({ ...ids, [result.id]: true }));
    setCardNotices((notices) => ({ ...notices, [result.id]: null }));
    request(`/api/trace_evaluations/${encodeURIComponent(result.id)}/retry`, { method: 'POST' })
      .then(({ ok, status, body }) => {
        if (!alive.current) return;
        if (ok && body.result) merge(body.result, stamp());
        else setCardNotices((notices) => ({ ...notices, [result.id]: answerSentence(status, body) }));
      })
      .catch(() => {
        if (alive.current) setCardNotices((notices) => ({ ...notices, [result.id]: 'Could not reach the dashboard.' }));
      })
      .finally(() => {
        retryingRef.current.delete(result.id);
        if (alive.current) setRetrying((ids) => ({ ...ids, [result.id]: false }));
      });
  };

  const muted = { color: colors.textMuted };
  const heading = { color: colors.textPrimary, fontWeight: 600 };
  const control = { color: colors.textPrimary, background: colors.controlBg, borderColor: colors.cardBorder };

  const renderLoaded = () => {
    const incompatible = data.incompatible || [];
    const items = data.inputs?.items || [];
    const canEvaluate = data.permissions?.evaluate_trace !== false;
    const refusal = !canEvaluate
      ? PERMISSION_SENTENCE
      : data.trace?.manual_refusal ? refusalSentence(data.trace.manual_refusal) : null;
    const related = data.related || {};
    const scenarioResults = related.scenario_results || [];
    const disagreements = related.calibration_disagreements || [];

    return (
      <div className="mt-3 space-y-4">
        <div data-testid="trace-evaluation-inputs">
          <div style={heading}>Captured</div>
          <ul className="mt-1 space-y-0.5">
            {items.map((item) => (
              <li key={item.key} style={{ color: colors.textBody }}>
                {inputLine(item)}
                {item.preview && <span style={muted}> · Dashboard runs store a preview of these</span>}
              </li>
            ))}
          </ul>
        </div>

        <div>
          <div style={heading}>Evaluate with</div>
          {evaluations.length === 0 ? (
            <p className="mt-1">
              No evaluation of this agent can grade one trace.{' '}
              <a href={dashboardPath('/evaluations')} style={{ color: colors.link }} className="hover:underline">Evaluations</a>
            </p>
          ) : (
            <>
              <div className="mt-1 flex items-center flex-wrap gap-2">
                <select
                  aria-label="Evaluation"
                  value={chosen ? String(chosen.id) : ''}
                  onChange={(event) => { setSelected(event.target.value); setNotice(null); }}
                  className="px-2 py-1 rounded-md border"
                  style={{ ...control, background: colors.cardBg }}
                >
                  {evaluations.map((evaluation) => (
                    <option key={evaluation.id} value={String(evaluation.id)}>{evaluation.name}</option>
                  ))}
                </select>
                <button
                  type="button"
                  disabled={busy || Boolean(refusal) || !chosen}
                  onClick={evaluate}
                  className="text-sm px-3 py-1 rounded-md border"
                  style={control}
                >
                  Evaluate
                </button>
                {refusal && <span data-testid="trace-evaluation-refusal" style={muted}>{refusal}</span>}
                {notice && <span role="alert" style={{ color: colors.bad }}>{notice}</span>}
              </div>
              {chosen && (
                <ul className="mt-2 space-y-0.5" data-testid="trace-evaluation-criteria">
                  {(chosen.criteria || []).map((criterion, index) => (
                    <li key={`${criterion.key}-${index}`} style={{ color: colors.textBody }}>
                      <code>{criterion.key}</code> · {criterionPreview(criterion)}
                    </li>
                  ))}
                  {chosen.judge_calls > 0 && (
                    <li style={muted}>
                      Asks {[chosen.judge?.provider, chosen.judge?.model].filter(Boolean).join(' ') || 'the judge'}{' '}
                      {chosen.judge_calls} {chosen.judge_calls === 1 ? 'time' : 'times'}
                    </li>
                  )}
                </ul>
              )}
            </>
          )}
        </div>

        {incompatible.length > 0 && (
          <div data-testid="trace-evaluation-incompatible">
            <div style={heading}>Not offered</div>
            <ul className="mt-1 space-y-0.5">
              {incompatible.map((evaluation) => (
                <li key={evaluation.id} style={{ color: colors.textBody }}>
                  {evaluation.name}: {refusalSentence(evaluation.refusal)}
                </li>
              ))}
            </ul>
          </div>
        )}

        {results.length > 0 && (
          <div>
            <div style={heading}>Results</div>
            <ul className="mt-1 space-y-3">
              {results.map((result) => (
                <ResultCard
                  key={result.id}
                  result={result}
                  colors={colors}
                  canEvaluate={canEvaluate}
                  notice={cardNotices[result.id]}
                  retrying={Boolean(retrying[result.id])}
                  onRetry={() => retry(result)}
                  onDetails={() => refresh(result.id)}
                />
              ))}
            </ul>
          </div>
        )}

        {(scenarioResults.length > 0 || disagreements.length > 0) && (
          <div>
            <div style={heading}>Also evaluated by</div>
            <ul className="mt-1 space-y-0.5">
              {scenarioResults.map((row) => (
                <li key={`scenario-${row.id}`}>
                  <a
                    href={dashboardPath(evaluationLinkPath({ evaluationId: row.evaluation_id, runId: row.run_id, resultId: row.id }) || '/evaluations')}
                    style={{ color: colors.link }}
                    className="hover:underline"
                  >
                    {row.evaluation_name} · scenario {row.scenario_key} · {row.status}
                  </a>
                </li>
              ))}
              {disagreements.map((row) => (
                <li key={`calibration-${row.evaluation_id}`}>
                  <a
                    href={dashboardPath(evaluationLinkPath({ evaluationId: row.evaluation_id }) || '/evaluations')}
                    style={{ color: colors.link }}
                    className="hover:underline"
                  >
                    {row.evaluation_name} · judge check disagreed with people here
                  </a>
                </li>
              ))}
            </ul>
          </div>
        )}
      </div>
    );
  };

  return (
    <section
      aria-label="Trace evaluations"
      data-testid="trace-evaluations"
      className="mt-4 pt-4 border-t text-sm"
      style={{ borderColor: colors.cardBorder, color: colors.textSecondary }}
    >
      <button
        type="button"
        aria-expanded={open}
        onClick={toggle}
        className="text-sm px-3 py-1 rounded-md border"
        style={control}
      >
        Evaluations
      </button>

      {open && phase === 'loading' && <p role="status" className="mt-3" style={muted}>Loading evaluations…</p>}
      {open && phase === 'unavailable' && <p className="mt-3">Trace evaluation is not set up on this dashboard yet.</p>}
      {open && phase === 'failed' && (
        <div className="mt-3 flex items-center gap-2">
          <span role="alert" style={{ color: colors.bad }}>Could not load this trace's evaluations.</span>
          <button type="button" onClick={(event) => { event.stopPropagation(); load(); }} className="underline">
            Try again
          </button>
        </div>
      )}
      {open && phase === 'loaded' && data && renderLoaded()}
    </section>
  );
}

// One result: its outcome (or that it is still being graded), the version of
// the evaluation it was graded against, and a row per criterion once known.
function ResultCard({ result, colors, canEvaluate, notice, retrying, onRetry, onDetails }) {
  const complete = result.status === 'complete';
  const criteria = result.criteria;
  const changed = Boolean(result.trace?.changed);
  const action = resultAction(result, { canEvaluate });
  const cell = { padding: '4px 8px', borderTop: `1px solid ${colors.cardBorder}`, verticalAlign: 'top' };

  return (
    <li
      data-testid="trace-evaluation-result"
      className="rounded-md border p-3"
      style={{ borderColor: colors.cardBorder, background: colors.cardBg }}
    >
      <div className="flex items-center flex-wrap gap-2">
        <span style={{ color: colors.textPrimary }}>{result.evaluation?.name || 'Evaluation'}</span>
        {/* Stays mounted while the status inside it changes, so a grade that
            arrives later is announced. */}
        <span aria-live="polite" aria-atomic="true">
          {complete ? (
            <Badge tone={outcomeTone(result.outcome)} testId="trace-evaluation-outcome">
              {OUTCOME_LABELS[result.outcome] || result.outcome}
            </Badge>
          ) : (
            <span style={{ color: colors.textMuted }}>
              {result.policy_state === 'paused' ? 'Waiting: the policy is paused' : 'Grading…'}
            </span>
          )}
        </span>
        {complete && result.score != null && <span>score {scoreText(result.score)}</span>}
        {result.evaluation?.version && (
          <span>
            version <code>{shortVersion(result.evaluation.version)}</code>
            {result.evaluation.current === false && <span style={{ color: colors.textMuted }}> (older version)</span>}
          </span>
        )}
        <span>{SOURCES[result.source] || result.source}</span>
      </div>

      {changed && <p className="mt-2" style={{ color: colors.textBody }}>The trace changed after this result.</p>}
      {/* A result of an older version cannot be graded again; Evaluate grades the current one. */}
      {canEvaluate && complete && result.evaluation?.current === false && (result.retryable || changed) && (
        <p className="mt-2" data-testid="trace-evaluation-older-version-help" style={{ color: colors.textMuted }}>
          To grade this trace again, press Evaluate: it grades the current version.
        </p>
      )}

      {complete && Array.isArray(criteria) && (
        <table className="mt-2 w-full text-left" style={{ borderCollapse: 'collapse' }}>
          <thead>
            <tr style={{ color: colors.textMuted }}>
              {['Criterion', 'State', 'Score', 'Detail'].map((label) => (
                <th key={label} style={{ padding: '4px 8px', fontWeight: 500 }}>{label}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {criteria.map((criterion) => {
              const judgeError = criterion.state === 'judge_error';
              return (
                <tr key={criterion.position} data-testid="trace-evaluation-criterion" data-state={criterion.state}>
                  <td style={cell}><code style={{ color: colors.textPrimary }}>{criterion.key}</code></td>
                  <td style={{ ...cell, color: judgeError || criterion.state === 'failed' ? colors.bad : criterion.state === 'passed' ? colors.good : colors.textBody }}>
                    {judgeError && '[!] '}
                    {STATE_LABELS[criterion.state] || criterion.state}
                  </td>
                  <td style={cell}>{scoreText(criterion.score)}</td>
                  <td style={{ ...cell, color: colors.textBody }}>{criterion.detail}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      )}

      <div className="mt-2 flex items-center flex-wrap gap-2">
        {complete && !Array.isArray(criteria) && (
          <button type="button" onClick={(event) => { event.stopPropagation(); onDetails(); }} className="underline">
            Show criteria
          </button>
        )}
        {action && (
          <button
            type="button"
            disabled={retrying}
            onClick={(event) => { event.stopPropagation(); onRetry(); }}
            className="text-sm px-3 py-1 rounded-md border"
            style={{ color: colors.textPrimary, background: colors.controlBg, borderColor: colors.cardBorder }}
          >
            {action === 'grade_again' ? 'Grade again' : 'Retry'}
          </button>
        )}
        {notice && <span role="alert" style={{ color: colors.bad }}>{notice}</span>}
      </div>
    </li>
  );
}
