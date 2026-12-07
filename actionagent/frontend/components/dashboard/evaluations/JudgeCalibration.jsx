import React, { useCallback, useEffect, useState } from 'react';
import { Badge, Button, Glyph, MonoLink, MONO } from '../primitives';
import { dashboardPath } from '../../../utils/dashboardPath';

const POLL_MS = 3000;
const UNDER_WAY = ['pending', 'running'];
const KINDS = {
  lenient: { label: 'lenient', tone: 'error', title: 'The judge passed an answer a person rated bad' },
  strict: { label: 'strict', tone: 'warning', title: 'The judge failed an answer a person rated good' },
};

const percent = (rate) => (rate == null ? '—' : `${Math.round(rate * 100)}%`);

async function request(evaluationId, path = '', init) {
  const response = await fetch(`/api/evaluations/${evaluationId}/calibration${path}`, {
    headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
    ...init,
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(data.errors?.[0] || 'The judge check could not be reached.');
  return data;
}

// An evaluation's judge checked against the people who rated its agent's
// traces: how often they agree, the traces where they part, and a reworded
// criterion for each one that sided with the judge. Closed until opened, so
// an evaluation nobody is tuning loads nothing.
export default function JudgeCalibration({ evaluation, onChanged }) {
  const [open, setOpen] = useState(false);
  const [report, setReport] = useState(null);
  const [error, setError] = useState(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => (
    request(evaluation.id).then((data) => { setReport(data.calibration); setError(null); }).catch((err) => setError(err.message))
  ), [evaluation.id]);

  useEffect(() => { if (open) load(); }, [open, load]);

  const underWay = UNDER_WAY.includes(report?.status) && !report.retryable;
  useEffect(() => {
    if (!open || !underWay) return undefined;
    const timer = setInterval(load, POLL_MS);
    return () => clearInterval(timer);
  }, [open, underWay, load]);

  const act = (path, body, after) => {
    setBusy(true);
    request(evaluation.id, path, { method: 'POST', body: JSON.stringify(body || {}) })
      .then((data) => { setReport(data.calibration); setError(null); after?.(); })
      .catch((err) => setError(err.message))
      .finally(() => setBusy(false));
  };

  const muted = { fontFamily: MONO, fontSize: 11, color: 'var(--color-text-muted)' };
  const cell = { fontSize: 13, color: 'var(--color-text-cell)' };
  const complete = report?.status === 'complete';
  const suggestions = (complete && report.suggestions) || [];

  return (
    <section
      aria-label="Judge check against people"
      data-testid="judge-calibration"
      style={{ display: 'flex', flexDirection: 'column', gap: 10, paddingTop: 12, borderTop: '1px solid var(--color-border-light)' }}
    >
      <button
        type="button"
        aria-expanded={open}
        onClick={(event) => { event.stopPropagation(); setOpen(!open); }}
        style={{ display: 'flex', alignItems: 'center', gap: 6, background: 'transparent', border: 'none', padding: 0, cursor: 'pointer', ...muted }}
      >
        <Glyph kind="chevron" open={open} />
        Judge vs. people
        {complete && report.agreement != null && <span style={{ color: 'var(--color-text-cell)' }}>· agreed on {percent(report.agreement)}</span>}
      </button>

      {open && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
            <span style={{ ...cell, color: 'var(--color-text-secondary)', textWrap: 'pretty', minWidth: 0, flex: 1 }}>
              Scores this agent's traces that a reviewer or an end user rated, and compares the judge's verdict with theirs.
              It spends provider credits on judge calls.
            </span>
            <Button
              variant="secondary"
              size="sm"
              disabled={busy || underWay || report == null}
              onClick={(event) => { event.stopPropagation(); act(''); }}
              testId="judge-calibration-run"
            >
              {underWay ? 'Checking…' : report?.retryable ? 'Restart check' : complete || report?.status === 'failed' ? 'Check again' : 'Check the judge'}
            </Button>
          </div>

          {error && <p role="alert" style={{ margin: 0, fontSize: 13, color: 'var(--color-error)' }}>{error}</p>}
          {report?.status === 'failed' && (
            <p role="alert" style={{ margin: 0, fontSize: 13, color: 'var(--color-error)' }}>The last check failed: {report.error}</p>
          )}

          {complete && report.examples === 0 && (
            <p style={{ margin: 0, ...cell }}>
              No rated trace with a captured prompt and answer in the last {report.window_days} days
              ({report.labelled || 0} rated, {report.without_content || 0} without captured content).
              Mark traces good or bad on the Traces page, and capture content, to give the judge something to be checked against.
            </p>
          )}

          {complete && report.examples > 0 && (
            <>
              <p style={{ margin: 0, ...cell }} data-testid="judge-calibration-summary">
                <strong>{report.judge}</strong> agreed with people on <strong>{percent(report.agreement)}</strong> of {report.scored} rated
                traces ({report.ratings?.positive || 0} good, {report.ratings?.negative || 0} bad): {report.matrix?.lenient || 0} too
                lenient, {report.matrix?.strict || 0} too strict.
                {report.without_content > 0 && ` ${report.without_content} rated traces had no captured content.`}
              </p>

              <table style={{ borderCollapse: 'collapse', fontSize: 13, alignSelf: 'flex-start' }}>
                <thead>
                  <tr>
                    {['Criterion', 'Agrees with people', 'Scored'].map((heading) => (
                      <th key={heading} scope="col" style={{ ...muted, textAlign: 'left', fontWeight: 400, padding: '0 16px 4px 0' }}>{heading}</th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {(report.criteria || []).map((criterion) => (
                    <tr key={criterion.key}>
                      <td style={{ ...cell, fontFamily: MONO, fontSize: 12, padding: '2px 16px 2px 0' }} title={criterion.prompt || undefined}>{criterion.key}</td>
                      <td style={{ ...cell, padding: '2px 16px 2px 0' }}>{percent(criterion.agreement)}</td>
                      <td style={{ ...cell, padding: '2px 0' }}>{criterion.scored}</td>
                    </tr>
                  ))}
                </tbody>
              </table>

              {(report.disagreements || []).length > 0 && (
                <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'flex', flexDirection: 'column', gap: 8 }} data-testid="judge-calibration-disagreements">
                  {report.disagreements.map((row) => (
                    <li key={row.id} style={{ ...cell, display: 'flex', flexDirection: 'column', gap: 2 }}>
                      <span style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                        <Badge tone={KINDS[row.kind]?.tone} title={KINDS[row.kind]?.title}>{KINDS[row.kind]?.label || row.kind}</Badge>
                        <span>judge {row.score} · person rated it {row.rating === 'positive' ? 'good' : 'bad'}</span>
                        {row.trace_missing
                          ? <span style={muted}>trace no longer stored</span>
                          : <MonoLink href={dashboardPath(`/traces?trace=${encodeURIComponent(row.trace_id)}`)}>open trace</MonoLink>}
                      </span>
                      {row.comment && <span style={{ color: 'var(--color-text-secondary)', overflowWrap: 'anywhere' }}>“{row.comment}”</span>}
                      {row.preview?.input && <span style={{ ...muted, overflowWrap: 'anywhere' }}>asked: {row.preview.input}</span>}
                      {row.preview?.output && <span style={{ ...muted, overflowWrap: 'anywhere' }}>answered: {row.preview.output}</span>}
                    </li>
                  ))}
                </ul>
              )}

              {suggestions.map((suggestion) => (
                <div
                  key={suggestion.key}
                  data-testid="judge-calibration-suggestion"
                  style={{ display: 'flex', flexDirection: 'column', gap: 6, padding: 12, border: '1px solid var(--color-border)', borderRadius: 8 }}
                >
                  <span style={muted}>
                    {suggestion.new ? 'Suggested new criterion' : 'Suggested rewording of'} <strong>{suggestion.key}</strong>
                    {' '}· from {suggestion.disagreements} disagreement{suggestion.disagreements === 1 ? '' : 's'}
                  </span>
                  {suggestion.current && <span style={{ ...cell, color: 'var(--color-text-secondary)', overflowWrap: 'anywhere' }}>Now: {suggestion.current}</span>}
                  <span style={{ ...cell, overflowWrap: 'anywhere' }}>Proposed: {suggestion.prompt}</span>
                  {suggestion.rationale && <span style={{ ...cell, color: 'var(--color-text-secondary)', overflowWrap: 'anywhere' }}>Why: {suggestion.rationale}</span>}
                  {suggestion.missing_evidence && (
                    <span style={{ ...cell, color: 'var(--color-text-secondary)', overflowWrap: 'anywhere' }}>
                      The judge is not shown: {suggestion.missing_evidence}
                    </span>
                  )}
                  <span>
                    {suggestion.applied_at ? (
                      <span style={muted}>Applied {new Date(suggestion.applied_at).toLocaleString()}</span>
                    ) : (
                      <Button
                        variant="secondary"
                        size="sm"
                        disabled={busy}
                        onClick={(event) => { event.stopPropagation(); act('/apply', { key: suggestion.key }, onChanged); }}
                        title="Write this wording into the evaluation's criteria. Runs from now on are judged by it."
                      >
                        {suggestion.new ? 'Add criterion' : 'Use this wording'}
                      </Button>
                    )}
                  </span>
                </div>
              ))}
            </>
          )}
        </div>
      )}
    </section>
  );
}
