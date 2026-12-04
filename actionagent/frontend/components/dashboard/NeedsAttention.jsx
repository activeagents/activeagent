import React, { useEffect, useState } from 'react';
import { dashboardPath } from '../../utils/dashboardPath';
import { telemetryColors } from './TelemetryObject';

const WINDOWS = [
  { minutes: 60 * 24, label: 'Last 24 hours' },
  { minutes: 60 * 24 * 7, label: 'Last 7 days' },
  { minutes: 60 * 24 * 30, label: 'Last 30 days' },
];

const groupLine = (rows, key) => rows.map((row) => `${row[key]} (${row.traces})`).join(', ');

// The traces that most need a person to look at them, worst first: those
// with negative feedback or a failure, with the end users and sessions they
// belong to. Closed until opened; the count in its heading is loaded with the
// page.
export default function NeedsAttention({ agentId = null, darkMode }) {
  const colors = telemetryColors(darkMode);
  const [open, setOpen] = useState(false);
  const [minutes, setMinutes] = useState(WINDOWS[1].minutes);
  const [report, setReport] = useState(null);
  const [error, setError] = useState(null);

  useEffect(() => {
    const controller = new AbortController();
    const params = new URLSearchParams({ minutes: String(minutes) });
    if (agentId != null && agentId !== '') params.set('agent_id', String(agentId));
    setReport(null);
    setError(null);
    fetch(`/api/feedback/attention?${params}`, { signal: controller.signal })
      .then((response) => (response.ok ? response.json() : Promise.reject(new Error('Could not load traces needing attention.'))))
      .then(setReport)
      .catch((err) => { if (err.name !== 'AbortError') setError(err.message); });
    return () => controller.abort();
  }, [agentId, minutes]);

  const count = report ? `${report.total}${report.truncated ? '+' : ''}` : '…';

  return (
    <section
      aria-label="Needs attention"
      className="rounded-lg border p-4 text-sm"
      style={{ background: colors.cardBg, borderColor: colors.cardBorder, color: colors.textSecondary }}
    >
      <div className="flex items-center justify-between flex-wrap gap-2">
        <button
          type="button"
          aria-expanded={open}
          onClick={() => setOpen((value) => !value)}
          className="font-semibold"
          style={{ color: colors.textPrimary }}
        >
          {open ? '▾' : '▸'} Needs attention · {count} {report?.total === 1 ? 'trace' : 'traces'}
        </button>
        <select
          aria-label="Attention window"
          value={minutes}
          onChange={(event) => setMinutes(Number(event.target.value))}
          style={{ color: colors.textPrimary, background: colors.cardBg }}
        >
          {WINDOWS.map((option) => <option key={option.minutes} value={option.minutes}>{option.label}</option>)}
        </select>
      </div>
      {error && <p role="alert" className="mt-2" style={{ color: colors.bad }}>{error}</p>}
      {open && report && (
        <div className="mt-3">
          {report.total === 0 && <p>No negative feedback or failed traces in this window.</p>}
          {report.users.length > 0 && <p>Users: {groupLine(report.users, 'user_reference')}</p>}
          {report.sessions.length > 0 && <p>Sessions: {groupLine(report.sessions, 'session_id')}</p>}
          <ul className="mt-2">
            {report.traces.map((trace) => (
              <li key={trace.id} className="py-2" style={{ borderTop: `1px solid ${colors.cardBorder}` }}>
                <a className="underline" style={{ color: colors.link }} href={dashboardPath(`/traces?trace=${encodeURIComponent(trace.trace_id)}`)}>
                  {trace.display_name || trace.agent || trace.short_id}
                </a>
                <span> · {trace.attention.reasons.join(', ')}</span>
                {trace.attention.signals.length > 0 && <span> · <code>{trace.attention.signals.join(', ')}</code></span>}
                {trace.attention.user_reference && <span> · {trace.attention.user_reference}</span>}
                <span> · {new Date(trace.timestamp).toLocaleString()}</span>
                {trace.attention.comment && (
                  <p style={{ color: colors.textBody, whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{trace.attention.comment}</p>
                )}
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  );
}
