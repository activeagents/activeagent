import React, { useCallback, useEffect, useState } from 'react';
import { telemetryColors } from './TelemetryObject';

export const FEEDBACK_SOURCES = {
  end_user: 'End user',
  implicit: 'Implicit signal',
  reviewer: 'Reviewer',
};

const ratingLabel = (rating) => (rating === 'positive' ? '👍 Good' : '👎 Bad');

// The feedback one trace holds, and the signed-in user's own good/bad mark on
// it. A mark made here is what later tells an evaluation's judge which of its
// verdicts people disagree with.
export default function TraceFeedback({ trace, darkMode }) {
  const colors = telemetryColors(darkMode);
  const [rows, setRows] = useState(null);
  const [error, setError] = useState(null);
  const [note, setNote] = useState('');
  const [saving, setSaving] = useState(false);

  const load = useCallback((signal) => {
    fetch(`/api/feedback?trace=${encodeURIComponent(trace.id)}`, { signal })
      .then((response) => (response.ok ? response.json() : Promise.reject(new Error('Could not load feedback.'))))
      .then((data) => {
        setRows(data.feedback);
        setNote(data.feedback.find((row) => row.mine)?.comment || '');
        setError(null);
      })
      .catch((err) => { if (err.name !== 'AbortError') setError(err.message); });
  }, [trace.id]);

  useEffect(() => {
    const controller = new AbortController();
    setRows(null);
    load(controller.signal);
    return () => controller.abort();
  }, [load]);

  const mine = (rows || []).find((row) => row.mine);

  const send = (method, body) => {
    setSaving(true);
    fetch(`/api/traces/${encodeURIComponent(trace.id)}/review`, {
      method,
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: body ? JSON.stringify(body) : undefined,
    })
      .then((response) => (response.ok ? load() : Promise.reject(new Error('Could not save your review.'))))
      .catch((err) => setError(err.message))
      .finally(() => setSaving(false));
  };

  const markButton = (rating) => {
    const active = mine?.rating === rating;
    const tone = rating === 'positive' ? colors.good : colors.bad;
    return (
      <button
        type="button"
        disabled={saving}
        aria-pressed={active}
        onClick={() => send('PUT', { rating, comment: note })}
        className="text-sm px-3 py-1 rounded-md border"
        style={{
          color: active ? '#ffffff' : colors.textPrimary,
          background: active ? tone : colors.controlBg,
          borderColor: active ? tone : colors.cardBorder,
        }}
      >
        {ratingLabel(rating)}
      </button>
    );
  };

  return (
    <section
      aria-label="Trace feedback"
      className="mt-4 pt-4 border-t text-sm"
      style={{ borderColor: colors.cardBorder, color: colors.textSecondary }}
    >
      <div className="flex items-center flex-wrap gap-2">
        <span style={{ color: colors.textPrimary }}>Your review</span>
        {markButton('positive')}
        {markButton('negative')}
        <input
          type="text"
          value={note}
          maxLength={5000}
          onChange={(event) => setNote(event.target.value)}
          placeholder="What was good or bad about it? (optional)"
          aria-label="Review note"
          className="flex-1 min-w-48 px-2 py-1 rounded-md border"
          style={{ color: colors.textPrimary, background: colors.cardBg, borderColor: colors.cardBorder }}
        />
        {mine && (
          <button type="button" disabled={saving} onClick={() => send('DELETE')} className="underline">
            Clear
          </button>
        )}
      </div>
      {error && <p role="alert" className="mt-2" style={{ color: colors.bad }}>{error}</p>}
      {rows && rows.length > 0 && (
        <ul className="mt-3 space-y-2">
          {rows.map((row) => (
            <li key={row.id}>
              <strong style={{ color: row.rating === 'positive' ? colors.good : colors.bad }}>{ratingLabel(row.rating)}</strong>
              <span> · {row.mine ? 'You' : FEEDBACK_SOURCES[row.source] || row.source}</span>
              {row.signal && <span> · <code>{row.signal}</code></span>}
              {row.user_reference && <span> · {row.user_reference}</span>}
              <span> · {new Date(row.created_at).toLocaleString()}</span>
              {row.comment && (
                <p style={{ color: colors.textBody, whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{row.comment}</p>
              )}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
