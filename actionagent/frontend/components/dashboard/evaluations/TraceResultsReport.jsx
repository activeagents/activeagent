import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Badge, Button, Glyph, MonoLink, MONO } from '../primitives';
import { dashboardPath } from '../../../utils/dashboardPath';
import {
  OUTCOME_LABELS,
  SOURCE_LABELS,
  STATE_LABELS,
  agentActionSuffix,
  coverageText,
  defaultRange,
  excludedLine,
  fractionText,
  historyLine,
  judgeLine,
  notIncludedLine,
  outcomeTone,
  plural,
  rangeBeforeHistory,
  reasonSentence,
  refusalSentence,
  reportQuery,
  scoreText,
  shortVersion,
  tracePath,
  utcMinute,
} from '../../../utils/traceEvaluations.mjs';

const HEADERS = { Accept: 'application/json' };
const SOURCES = ['manual', 'auto', 'scenario_replay'];
const COUNTS = ['total', 'passed', 'failed', 'unscorable', 'error', 'pending'];
const CRITERION_COUNTS = [
  ['passed', 'Passed'], ['failed', 'Failed'], ['unscorable', 'Unscorable'], ['judge_error', 'Judge error'], ['not_applicable', 'Not applicable'],
];
const POLICY_STATES = { active: 'active', paused: 'paused', disabled: 'disabled' };

// Every request answers with its status and JSON body; a body that is not
// JSON reads as empty.
async function request(path) {
  const response = await fetch(path, { headers: HEADERS });
  const body = await response.json().catch(() => ({}));
  return { ok: response.ok, status: response.status, body: body || {} };
}

const capitalize = (text) => (text ? text.charAt(0).toUpperCase() + text.slice(1) : text);

// What grading saved traces found over a range of days: results by source
// and outcome, coverage of each automatic policy with what it counted, the
// criterion breakdown, the judge's spend, and the results themselves, each
// opening to its criteria and its trace. Closed until opened; every change
// of range, filter or page is one request. Coverage, criteria and versions
// entries are named by their own evaluation_name when the report sends one,
// otherwise by +evaluationNames+ (id to name, from the page's own list), then
// by the rows on this page, then by the evaluation's id.
export default function TraceResultsReport({ agentId = null, evaluationNames = null }) {
  const [open, setOpen] = useState(false);
  const [range, setRange] = useState(null);
  const [source, setSource] = useState('');
  const [outcome, setOutcome] = useState('');
  const [page, setPage] = useState(1);
  // A failed load is fetched again by bumping this.
  const [attempt, setAttempt] = useState(0);
  // idle | loading | loaded | unavailable | failed | invalid
  const [phase, setPhase] = useState('idle');
  const [report, setReport] = useState(null);
  const [problem, setProblem] = useState(null);
  // Row details by result id: { phase: loading | loaded | failed, result }.
  const [details, setDetails] = useState({});
  const [shown, setShown] = useState({});
  const detailsInFlight = useRef(new Set());
  // Bumped each time a report body arrives, so details fetched for an older
  // body are neither kept nor applied when they answer late.
  const detailsGeneration = useRef(0);
  const alive = useRef(true);
  useEffect(() => {
    alive.current = true;
    return () => { alive.current = false; };
  }, []);

  const query = range
    ? reportQuery({ from: range.from, to: range.to, agentId, source, outcome, page: page > 1 ? page : null })
    : null;

  // One request per query. An answer to a query that has since changed, or
  // that arrives after the report closed or unmounted, is dropped.
  useEffect(() => {
    if (!open || !query) return undefined;
    let current = true;
    setPhase('loading');
    request(query)
      .then(({ ok, status, body }) => {
        if (!current || !alive.current) return;
        // The API names what is wrong with the range; its sentence is shown.
        if (status === 400) { setProblem(body?.error || refusalSentence(body?.code || 'invalid_range')); setPhase('invalid'); return; }
        if (!ok) { setPhase('failed'); return; }
        if (body.available === false) { setPhase('unavailable'); return; }
        // A new body may carry a row whose status has moved on since its
        // details were fetched: forget them so the next press fetches again.
        detailsGeneration.current += 1;
        detailsInFlight.current = new Set();
        setDetails({});
        setShown({});
        setReport(body);
        setPhase('loaded');
      })
      .catch(() => { if (current && alive.current) setPhase('failed'); });
    return () => { current = false; };
  }, [open, query, attempt]);

  const toggle = (event) => {
    event.stopPropagation();
    if (!open && !range) setRange(defaultRange());
    setOpen(!open);
  };

  const changeRange = (key) => (event) => {
    const { value } = event.target;
    setRange((current) => ({ ...current, [key]: value }));
    setPage(1);
  };

  const changeFilter = (set) => (event) => {
    set(event.target.value);
    setPage(1);
  };

  // Details fetch a result once per report body; pressing again hides or
  // shows what came. A failed fetch is tried again by the next press.
  const detailsRef = useRef(details);
  detailsRef.current = details;
  const openDetails = useCallback((id) => {
    const known = detailsRef.current[id];
    const retry = known?.phase === 'failed';
    setShown((current) => ({ ...current, [id]: retry ? true : !current[id] }));
    if (detailsInFlight.current.has(id) || known?.phase === 'loaded') return;
    const generation = detailsGeneration.current;
    const inFlight = detailsInFlight.current;
    const current = () => alive.current && generation === detailsGeneration.current;
    inFlight.add(id);
    setDetails((now) => ({ ...now, [id]: { phase: 'loading' } }));
    request(`/api/trace_evaluations/${encodeURIComponent(id)}`)
      .then(({ ok, body }) => {
        if (!current()) return;
        setDetails((now) => ({ ...now, [id]: ok && body.result ? { phase: 'loaded', result: body.result } : { phase: 'failed' } }));
      })
      .catch(() => { if (current()) setDetails((now) => ({ ...now, [id]: { phase: 'failed' } })); })
      .finally(() => { inFlight.delete(id); });
  }, []);

  const muted = { fontFamily: MONO, fontSize: 11, color: 'var(--color-text-muted)' };
  const cell = { fontSize: 13, color: 'var(--color-text-cell)' };
  const th = { ...muted, textAlign: 'left', fontWeight: 400, padding: '0 12px 4px 0' };
  const td = { ...cell, padding: '3px 12px 3px 0', verticalAlign: 'top' };
  const num = { ...td, fontFamily: MONO, fontSize: 12 };
  const inputStyle = {
    padding: '4px 8px', borderRadius: 6, fontSize: 13, fontFamily: 'inherit',
    background: 'var(--color-card)', border: '1px solid var(--color-border-strong)', color: 'var(--color-text-primary)',
  };

  const rangeControls = range && (
    <div style={{ display: 'flex', alignItems: 'flex-end', gap: 12, flexWrap: 'wrap' }}>
      <label style={{ display: 'flex', flexDirection: 'column', gap: 4, ...muted }}>
        From
        <input type="date" aria-label="From" value={range.from} onChange={changeRange('from')} style={inputStyle} />
      </label>
      <label style={{ display: 'flex', flexDirection: 'column', gap: 4, ...muted }}>
        To
        <input type="date" aria-label="To" value={range.to} onChange={changeRange('to')} style={inputStyle} />
      </label>
      <span style={muted}>UTC days, inclusive</span>
    </div>
  );

  const renderLoaded = () => {
    const sources = report.sources || {};
    const rows = report.rows || [];
    const criteria = report.criteria || [];
    const coverage = report.coverage || [];
    const versions = report.versions || [];
    const totals = SOURCES.reduce((sum, key) => sum + Number(sources[key]?.total || 0), 0);
    const listedTotal = Number(sources.manual?.total || 0) + Number(sources.auto?.total || 0);
    const names = {};
    rows.forEach((row) => { if (row.evaluation?.id != null && row.evaluation.name) names[row.evaluation.id] = row.evaluation.name; });
    const evaluationName = (entry) => {
      const id = entry?.evaluation_id;
      return entry?.evaluation_name || evaluationNames?.[id] || names[id] || `Evaluation ${id}`;
    };
    const pages = Math.max(1, Math.ceil(Number(report.total_rows || 0) / Number(report.per_page || 50)));

    const notices = (
      <>
        {rangeBeforeHistory(report.from || range.from, report.history_starts_at) && (
          <p style={{ margin: 0, ...cell, color: 'var(--color-warning-text)' }} data-testid="trace-report-history">
            {historyLine(report.history_starts_at)}
          </p>
        )}
        {report.open_ingest && (
          <p style={{ margin: 0, ...cell, color: 'var(--color-warning-text)' }}>
            This dashboard's ingest endpoint takes traces without a key, so automatic results may grade traces anyone sent.
          </p>
        )}
      </>
    );
    const notIncluded = <span style={muted} data-testid="trace-report-not-included">{notIncludedLine(report.not_included)}</span>;
    const coverageList = coverage.length > 0 && (
      <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
        <span style={muted}>Coverage of automatic grading</span>
        <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'flex', flexDirection: 'column', gap: 6 }}>
          {coverage.map((row) => (
            <li key={row.policy_id} data-testid="trace-report-coverage" style={{ ...cell, display: 'flex', flexDirection: 'column', gap: 2 }}>
              <span>
                <strong>{evaluationName(row)}</strong>
                {' '}({POLICY_STATES[row.state] || row.state}, grading {fractionText(row.grade_fraction)}):{' '}
                {row.skipped ? 'not computed' : coverageText(row)}
              </span>
              {row.denominator && <span style={{ color: 'var(--color-text-secondary)' }}>{row.denominator}</span>}
              {!row.skipped && row.excluded && <span style={muted}>Excluded: {excludedLine(row.excluded)}</span>}
            </li>
          ))}
        </ul>
      </div>
    );

    // Nothing graded in the range: the sentence takes the place of the
    // source table and the rows, but a policy's coverage and the runs left
    // out still show, since they say why nothing was graded. A later page
    // keeps the full view, so its Previous button can lead back.
    if (totals === 0 && rows.length === 0 && !source && !outcome && page <= 1) {
      const leftOut = Number(report.not_included?.generation_sampling_runs || 0) + Number(report.not_included?.imported_runs || 0);
      return (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          {notices}
          <p style={{ margin: 0, ...cell }} data-testid="trace-report-empty">No trace was graded in this range.</p>
          {leftOut > 0 && notIncluded}
          {coverageList}
        </div>
      );
    }

    return (
      <div style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
        {notices}

        <table style={{ borderCollapse: 'collapse', alignSelf: 'flex-start' }} data-testid="trace-report-sources">
          <thead>
            <tr>
              <th scope="col" style={th}>Source</th>
              {COUNTS.map((key) => <th key={key} scope="col" style={th}>{capitalize(key)}</th>)}
            </tr>
          </thead>
          <tbody>
            {SOURCES.map((key) => (
              <tr key={key} data-source={key}>
                <td style={td}>{SOURCE_LABELS[key]}</td>
                {COUNTS.map((column) => <td key={column} style={num}>{Number(sources[key]?.[column] || 0).toLocaleString('en-US')}</td>)}
              </tr>
            ))}
          </tbody>
        </table>
        {notIncluded}

        <span style={cell} data-testid="trace-report-judge">{judgeLine(report.judge)}</span>

        {coverageList}

        {criteria.length > 0 && (
          <table style={{ borderCollapse: 'collapse', alignSelf: 'flex-start' }} data-testid="trace-report-criteria">
            <thead>
              <tr>
                {['Evaluation', 'Criterion', 'Source', ...CRITERION_COUNTS.map(([, heading]) => heading), 'Reasons'].map((heading) => (
                  <th key={heading} scope="col" style={th}>{heading}</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {criteria.map((row) => (
                <tr key={`${row.evaluation_id}-${row.key}-${row.type}-${row.source}`} data-testid="trace-report-criterion">
                  <td style={td}>{evaluationName(row)}</td>
                  <td style={{ ...td, fontFamily: MONO, fontSize: 12 }}>
                    {row.key}
                    {row.type && <span style={muted}> · {row.type}</span>}
                  </td>
                  <td style={td}>{SOURCE_LABELS[row.source] || row.source}</td>
                  {CRITERION_COUNTS.map(([key]) => <td key={key} style={num}>{Number(row[key] || 0).toLocaleString('en-US')}</td>)}
                  <td style={{ ...td, color: 'var(--color-text-secondary)' }}>
                    {Object.entries(row.reasons || {}).map(([code, total]) => `${reasonSentence(code)}: ${Number(total).toLocaleString('en-US')}`).join('; ') || '—'}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}

        {versions.length > 0 && (
          <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'flex', flexDirection: 'column', gap: 2 }}>
            {versions.map((row) => (
              <li key={`${row.evaluation_id}-${row.version}`} style={muted}>
                {evaluationName(row)} · version {shortVersion(row.version)}{row.current ? ' (current)' : ' (older)'}
                {' '}· {plural(row.results, 'result')}
                {(row.judge_models || []).length > 0 && ` · judged by ${row.judge_models.join(', ')}`}
              </li>
            ))}
          </ul>
        )}

        <div style={{ display: 'flex', alignItems: 'flex-end', gap: 12, flexWrap: 'wrap' }}>
          <label style={{ display: 'flex', flexDirection: 'column', gap: 4, ...muted }}>
            Source
            <select aria-label="Source" value={source} onChange={changeFilter(setSource)} style={inputStyle}>
              <option value="">All sources</option>
              <option value="manual">Manual</option>
              <option value="auto">Automatic</option>
            </select>
          </label>
          <label style={{ display: 'flex', flexDirection: 'column', gap: 4, ...muted }}>
            Outcome
            <select aria-label="Outcome" value={outcome} onChange={changeFilter(setOutcome)} style={inputStyle}>
              <option value="">All outcomes</option>
              {Object.entries(OUTCOME_LABELS).map(([key, text]) => <option key={key} value={key}>{text}</option>)}
            </select>
          </label>
        </div>

        {/* Scenario replays are counted above but never listed as rows; a
            later page, or a range with saved traces graded but no row here,
            is past its last page, whatever the filters. */}
        {rows.length === 0 ? (
          <p style={{ margin: 0, ...cell }} data-testid="trace-report-no-rows">
            {page > 1
              ? 'No result on this page.'
              : source || outcome
                ? 'No result matches these filters.'
                : listedTotal > 0
                  ? 'No result on this page.'
                  : 'No saved trace was graded in this range; scenario replays are counted above but not listed.'}
          </p>
        ) : (
          <table style={{ borderCollapse: 'collapse', width: '100%' }} data-testid="trace-report-rows">
            <thead>
              <tr>
                {['Received', 'Evaluation', 'Agent', 'Source', 'Outcome', 'Score', 'Version', ''].map((heading, index) => (
                  <th key={heading || `actions-${index}`} scope="col" style={th}>{heading}</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {rows.map((row) => {
                const detail = details[row.id];
                const complete = row.status === 'complete';
                const label = complete ? row.outcome : 'pending';
                return (
                  <React.Fragment key={row.id}>
                    <tr data-testid="trace-report-row" data-result-id={row.id}>
                      <td style={{ ...td, ...muted }}>{utcMinute(row.trace?.received_at)}</td>
                      <td style={td}>{row.evaluation?.name || evaluationName({ evaluation_id: row.evaluation?.id })}</td>
                      <td style={td}>
                        {row.agent?.name || '—'}
                        {agentActionSuffix(row.agent?.name, row.trace?.agent_action) && <span style={muted}> · {row.trace.agent_action}</span>}
                      </td>
                      <td style={td}>{SOURCE_LABELS[row.source] || row.source}</td>
                      <td style={td}><Badge tone={outcomeTone(label)}>{OUTCOME_LABELS[label] || label}</Badge></td>
                      <td style={num}>{complete ? scoreText(row.score) : '—'}</td>
                      <td style={{ ...td, fontFamily: MONO, fontSize: 12 }}>
                        {shortVersion(row.evaluation?.version)}
                        {row.evaluation?.current === false && <span style={muted}> older</span>}
                      </td>
                      <td style={{ ...td, whiteSpace: 'nowrap' }}>
                        <span style={{ display: 'inline-flex', gap: 10, alignItems: 'center' }}>
                          <Button
                            variant="ghost"
                            size="sm"
                            onClick={(event) => { event.stopPropagation(); openDetails(row.id); }}
                            style={{ padding: '0 4px' }}
                          >
                            Details
                          </Button>
                          {row.trace?.trace_id && <MonoLink href={dashboardPath(tracePath(row.trace.trace_id))}>Open trace</MonoLink>}
                        </span>
                      </td>
                    </tr>
                    {shown[row.id] && detail && (
                      <tr data-testid="trace-report-detail">
                        <td colSpan={8} style={{ padding: '4px 0 10px 16px' }}>
                          {detail.phase === 'loading' && <span style={muted}>Loading criteria…</span>}
                          {detail.phase === 'failed' && <span role="alert" style={{ fontSize: 13, color: 'var(--color-error)' }}>Could not load this result.</span>}
                          {detail.phase === 'loaded' && <ResultCriteria result={detail.result} td={td} th={th} />}
                        </td>
                      </tr>
                    )}
                  </React.Fragment>
                );
              })}
            </tbody>
          </table>
        )}

        {/* A page past the last one keeps Previous, so it can be left. */}
        {(pages > 1 || page > 1) && (
          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <Button size="sm" disabled={page <= 1} onClick={(event) => { event.stopPropagation(); setPage(page - 1); }}>Previous</Button>
            <span style={muted}>{page > pages ? `Page ${page}; the last page is ${pages}` : `Page ${page} of ${pages}`}</span>
            <Button size="sm" disabled={page >= pages} onClick={(event) => { event.stopPropagation(); setPage(page + 1); }}>Next</Button>
          </div>
        )}
      </div>
    );
  };

  return (
    <section
      aria-label="Trace grading report"
      data-testid="trace-results-report"
      style={{ display: 'flex', flexDirection: 'column', gap: 10, padding: '12px 16px', border: '1px solid var(--color-border)', borderRadius: 12, background: 'var(--color-card)' }}
    >
      <button
        type="button"
        aria-expanded={open}
        onClick={toggle}
        style={{ display: 'flex', alignItems: 'center', gap: 6, background: 'transparent', border: 'none', padding: 0, cursor: 'pointer', ...muted }}
      >
        <Glyph kind="chevron" open={open} />
        Saved traces graded
      </button>

      {open && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
          {rangeControls}
          {phase === 'loading' && <p style={{ margin: 0, ...cell }}>Loading the trace grading report…</p>}
          {phase === 'unavailable' && <p style={{ margin: 0, ...cell }}>Trace evaluation is not set up on this dashboard yet.</p>}
          {phase === 'invalid' && <p role="alert" style={{ margin: 0, fontSize: 13, color: 'var(--color-error)' }}>{problem}</p>}
          {phase === 'failed' && (
            <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <span role="alert" style={{ fontSize: 13, color: 'var(--color-error)' }}>Could not load the trace grading report.</span>
              <Button size="sm" onClick={(event) => { event.stopPropagation(); setAttempt((value) => value + 1); }}>Try again</Button>
            </div>
          )}
          {(phase === 'loaded' || phase === 'loading') && report && renderLoaded()}
        </div>
      )}
    </section>
  );
}

// One result's criteria, shown under its row.
function ResultCriteria({ result, td, th }) {
  const criteria = result.criteria || [];
  if (criteria.length === 0) return <span style={{ ...td }}>No criterion was graded yet.</span>;
  return (
    <table style={{ borderCollapse: 'collapse' }} data-testid="trace-report-detail-criteria">
      <thead>
        <tr>{['Criterion', 'State', 'Score', 'Detail'].map((heading) => <th key={heading} scope="col" style={th}>{heading}</th>)}</tr>
      </thead>
      <tbody>
        {criteria.map((criterion) => (
          <tr key={criterion.position} data-state={criterion.state}>
            <td style={{ ...td, fontFamily: MONO, fontSize: 12 }}>{criterion.key}</td>
            <td style={{ ...td, color: criterion.state === 'failed' || criterion.state === 'judge_error' ? 'var(--color-error)' : criterion.state === 'passed' ? 'var(--color-success)' : td.color }}>
              {criterion.state === 'judge_error' && '[!] '}
              {STATE_LABELS[criterion.state] || criterion.state}
            </td>
            <td style={{ ...td, fontFamily: MONO, fontSize: 12 }}>{scoreText(criterion.score)}</td>
            <td style={{ ...td, color: 'var(--color-text-secondary)' }}>{criterion.detail}</td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}
