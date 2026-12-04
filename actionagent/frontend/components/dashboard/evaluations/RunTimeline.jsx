import React, { useId, useRef, useState } from 'react';
import { MONO, TONE } from '../primitives';
import { RunChangeSummary } from './ScenarioChange';

const secondary = 'var(--color-text-secondary)';
const surface = 'var(--color-card)';
const border = '1px solid var(--color-border)';
const muted = { color: secondary, fontSize: 12 };
const dateFormat = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', year: 'numeric' });

function dateLabel(run) {
  const date = new Date(run.created_at);
  return Number.isFinite(date.getTime()) ? dateFormat.format(date) : 'Date unavailable';
}

function releaseLabel(run) {
  const version = run.agent_version;
  if (!version) return 'Release unrecorded';
  const revision = version.revision || version.release_digest;
  const ref = /^[a-f0-9]{8,}$/i.test(revision || '') ? revision.slice(0, 8) : revision;
  return [version.release ? 'Release' : 'Agent', 'v' + version.number, ref && '· ' + ref].filter(Boolean).join(' ');
}

function RunPoint({ run, number, previous, latest, onOpen, label }) {
  const score = run.status === 'complete' && run.samples_evaluated > 0;
  return (
    <div style={{ minWidth: 0, display: 'grid', gap: 4 }}>
      <span style={muted}>{label || (previous ? 'Previous run' : latest ? 'Latest run' : 'Selected run')}</span>
      <div style={{ display: 'flex', alignItems: 'baseline', flexWrap: 'wrap', gap: 8 }}>
        {previous ? <button type="button" onClick={() => onOpen(run)} aria-label={`Open previous run #${number}`}
          style={{ background: 'none', border: 0, padding: 0, color: 'var(--color-info)', fontSize: 18, fontWeight: 650, cursor: 'pointer' }}>#{number}</button>
          : <strong style={{ fontSize: 18 }}>#{number ?? '?'}</strong>}
        <time dateTime={run.created_at} style={muted}>{dateLabel(run)}</time>
      </div>
      <span title={run.agent_version?.revision || run.agent_version?.release_digest} style={{ ...muted, fontFamily: MONO, overflowWrap: 'anywhere' }}>{releaseLabel(run)}</span>
      {score ? (
        <div style={{ marginTop: 2, maxWidth: 260 }}>
          <div style={{ display: 'flex', alignItems: 'baseline', gap: 8, flexWrap: 'wrap' }}>
            <strong style={{ fontSize: 19, fontVariantNumeric: 'tabular-nums' }}>{Math.round(100 * run.samples_passed / run.samples_evaluated)}%</strong>
            <span style={muted}>{run.samples_passed}/{run.samples_evaluated} passed</span>
          </div>
          <div aria-hidden="true" style={{ height: 4, background: 'var(--color-muted)', borderRadius: 8, marginTop: 4, overflow: 'hidden' }}>
            <div style={{ width: `${100 * run.samples_passed / run.samples_evaluated}%`, height: '100%', background: secondary }} />
          </div>
        </div>
      ) : <span>{run.status === 'complete' ? 'No scored samples' : run.status}</span>}
    </div>
  );
}

function RunHistory({ rows, selected, onOpen, id, trigger }) {
  return (
    <ul id={id} aria-label="Run history" style={{ listStyle: 'none', margin: 0, padding: 0, maxHeight: 248, overflowY: 'auto', border, borderRadius: 8 }}>
      {rows.map(({ run, number }) => (
        <li key={run.id}>
          <button type="button" aria-current={run.id === selected ? 'true' : undefined}
            onClick={() => { onOpen(run); trigger.current?.focus(); }}
            style={{ width: '100%', padding: '8px 12px', border: 0, borderBottom: border, background: run.id === selected ? 'var(--color-muted)' : surface, color: 'var(--color-text-primary)', textAlign: 'left', display: 'flex', alignItems: 'baseline', flexWrap: 'wrap', gap: 8, cursor: 'pointer' }}>
            <strong>#{number}</strong>
            <time dateTime={run.created_at} style={muted}>{dateLabel(run)}</time>
            <span style={muted}>{releaseLabel(run)}</span>
            <span style={{ marginLeft: 'auto', fontSize: 13 }}>{run.status === 'complete' ? `${run.samples_passed}/${run.samples_evaluated} passed` : run.status}</span>
          </button>
        </li>
      ))}
    </ul>
  );
}

export default function RunTimeline({ run, number, rows, onOpen, latest }) {
  const [expanded, setExpanded] = useState(false);
  const historyId = useId();
  const trigger = useRef(null);
  // The change below is measured per scenario, against the last completed
  // run that included it. Show the run it was measured against beside this
  // one: the single baseline when there is one, and no single run when a
  // targeted rerun left scenarios with different baselines. Only a run with
  // nothing to compare falls back to the run before it, for orientation.
  const baselines = run.comparison?.summary?.baselines || [];
  const baseline = baselines.length === 1 ? rows.find(row => row.run.id === baselines[0].run_id) : null;
  const previous = baselines.length > 1 ? null : baseline || (baselines.length ? null : rows.find(row => row.number === number - 1));
  return (
    <section aria-label="Run comparison" style={{ padding: '14px 16px', border, borderRadius: 10, background: surface, display: 'grid', gap: 12 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 12, justifyContent: 'space-between', flexWrap: 'wrap' }}>
        <strong>Run comparison</strong>
        {rows.length > 1 && (
          <button type="button" ref={trigger} aria-expanded={expanded} aria-controls={expanded ? historyId : undefined} onClick={() => setExpanded(!expanded)}
            style={{ padding: '4px 9px', fontSize: 13, color: secondary, background: surface, border, borderRadius: 6, cursor: 'pointer' }}>
            Run history <span aria-hidden="true">{expanded ? '▴' : '▾'}</span>
          </button>
        )}
      </div>
      {expanded && <RunHistory id={historyId} rows={rows} selected={run.id} trigger={trigger} onOpen={candidate => {
        setExpanded(false);
        onOpen(candidate);
      }} />}
      <div style={{ display: 'grid', gridTemplateColumns: previous ? 'minmax(0, 1fr) auto minmax(0, 1fr)' : 'minmax(0, 1fr)', gap: 8, alignItems: 'start' }}>
        {previous && <><RunPoint run={previous.run} number={previous.number} previous onOpen={onOpen} label={baseline ? 'Compared with' : undefined}/><span aria-hidden="true" style={{ color: secondary, alignSelf: 'center' }}>→</span></>}
        <RunPoint run={run} number={number} latest={latest}/>
      </div>
      <div style={{ fontSize: 13, color: TONE.muted.text, borderTop: border, paddingTop: 8 }}>
        {number === 1 ? 'First run in this evaluation' : <RunChangeSummary summary={run.comparison?.summary} />}
      </div>
    </section>
  );
}
