import React, { useEffect, useRef, useState } from 'react';
import { useTheme } from '../../../contexts/ThemeContext';
import InteractionStream from '../InteractionStream';
import { Button } from '../primitives';

const sources = {
  conversation: 'Captured conversation',
  trace: 'Captured trace',
  scenario: 'Scenario prompt and recorded replay evidence',
};
const muted = { color: 'var(--color-text-secondary)', fontSize: 12 };
const control = {
  color: 'var(--color-text-primary)', background: 'var(--color-card)',
  border: '1px solid var(--color-border-strong)', borderRadius: 6, padding: '5px 8px', fontFamily: 'inherit', maxWidth: '100%',
};

function AnnotationForm({ url, messages, onSave, onCancel }) {
  const [purpose, setPurpose] = useState('judging');
  const [messageKey, setMessageKey] = useState('');
  const [body, setBody] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const request = useRef(null);

  async function submit(event) {
    event.preventDefault();
    if (!body.trim() || saving) return;
    setSaving(true);
    setError('');
    const draft = JSON.stringify([purpose, messageKey, body.trim()]);
    // A lost response can be retried safely, even after the first write succeeded.
    if (request.current?.draft !== draft) {
      const key = Array.from(crypto.getRandomValues(new Uint32Array(4)), n => n.toString(16).padStart(8, '0')).join('');
      request.current = { draft, key };
    }
    try {
      const response = await fetch(`${url}/annotations`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ annotation: { purpose, message_key: messageKey, body: body.trim(), request_key: request.current.key } }),
      });
      const data = await response.json();
      if (!response.ok) throw new Error(data.error || 'Could not save your annotation.');
      onSave(data.annotation);
    } catch (e) {
      setError(e.message);
    } finally {
      setSaving(false);
    }
  }

  return (
    <form onSubmit={submit} style={{ display: 'grid', gap: 8 }}>
      <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap' }}>
        <label>Note about{' '}
          <select style={control} value={purpose} onChange={e => setPurpose(e.target.value)} disabled={saving}>
            <option value="judging">Judging</option><option value="training">Training</option>
          </select>
        </label>
        <label>Attach to{' '}
          <select style={control} value={messageKey} onChange={e => setMessageKey(e.target.value)} disabled={saving}>
            <option value="">Entire replay</option>
            {messages.map((message, index) => (
              <option key={message.id} value={String(message.id)}>Turn {index + 1} · {message.tool_name || message.role}</option>
            ))}
          </select>
        </label>
      </div>
      <label>Annotation
        <textarea style={{ ...control, width: '100%', boxSizing: 'border-box', display: 'block', resize: 'vertical' }}
          rows={3} maxLength={5000} required value={body} onChange={e => setBody(e.target.value)} disabled={saving} />
      </label>
      <span style={muted}>Notes stay with this replay and appear in the run’s downloaded report. They are for reviewers: the judge does not read them, and no training set is built from them.</span>
      {error && <span role="alert">{error}</span>}
      <div style={{ display: 'flex', gap: 6 }}>
        <Button size="sm" type="submit" disabled={saving || !body.trim()}>{saving ? 'Saving…' : 'Save annotation'}</Button>
        <Button size="sm" variant="ghost" onClick={onCancel} disabled={saving}>Cancel</Button>
      </div>
    </form>
  );
}

function TranscriptContent({ url }) {
  const { darkMode } = useTheme();
  const [data, setData] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [removing, setRemoving] = useState(null);
  async function remove(note) {
    if (removing) return;
    setRemoving(note.id);
    try {
      const response = await fetch(`${url}/annotations/${note.id}`, { method: 'DELETE' });
      if (!response.ok && response.status !== 404) throw new Error('Could not delete the annotation.');
      setData(current => ({ ...current, annotations: current.annotations.filter(item => item.id !== note.id) }));
    } catch (e) {
      setError(e.message);
    } finally {
      setRemoving(null);
    }
  }

  useEffect(() => {
    const controller = new AbortController();
    setError('');
    async function load() {
      try {
        const response = await fetch(`${url}/transcript`, { signal: controller.signal });
        if (!response.ok) throw new Error('Could not load the transcript.');
        const payload = await response.json();
        if (!controller.signal.aborted) setData(payload);
      } catch (e) {
        if (!controller.signal.aborted) setError(e.message);
      }
    }
    load();
    return () => controller.abort();
  }, [url, attempt]);

  if (error) return <p role="alert">{error} <Button size="sm" onClick={() => { setError(''); setAttempt(n => n + 1); }}>Retry</Button></p>;
  if (!data) return <p role="status">Loading transcript…</p>;
  return (
    <div style={{ display: 'grid', gap: 10, marginTop: 10 }}>
      <div style={muted}>{sources[data.source]}</div>
      {data.messages.length > 0
        ? <InteractionStream messages={data.messages} darkMode={darkMode} />
        : <div style={muted}>No messages were captured for this replay.</div>}
      {data.annotations.map(note => (
        <div key={note.id} style={{ borderLeft: '2px solid var(--color-border-strong)', paddingLeft: 10 }}>
          <div style={{ ...muted, display: 'flex', gap: 8, alignItems: 'baseline', flexWrap: 'wrap' }}>
            <span>{note.purpose === 'training' ? 'Training note' : 'Judging note'} · {note.message_label || 'Entire replay'}</span>
            <button type="button" onClick={() => remove(note)} disabled={removing === note.id} aria-label={`Delete this ${note.purpose} note`}
              style={{ background: 'none', border: 0, padding: 0, color: 'var(--color-info)', fontSize: 12, cursor: 'pointer' }}>
              {removing === note.id ? 'Deleting…' : 'Delete'}
            </button>
          </div>
          <div style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{note.body}</div>
        </div>
      ))}
      {editing
        ? <AnnotationForm url={url} messages={data.messages} onCancel={() => setEditing(false)} onSave={note => {
            setData(current => ({ ...current, annotations: [...current.annotations.filter(item => item.id !== note.id), note] }));
            setEditing(false);
          }} />
        : <div><Button size="sm" onClick={() => setEditing(true)}>Add annotation</Button></div>}
    </div>
  );
}

export default function ScenarioTranscript({ evaluationId, runId, result }) {
  const [opened, setOpened] = useState(false);
  const url = `/api/evaluations/${evaluationId}/runs/${runId}/results/${result.id}`;
  return (
    <details className="aa-scenario-transcript" onToggle={event => { if (event.currentTarget.open) setOpened(true); }}
      style={{ fontSize: 13, color: 'var(--color-text-cell)', borderTop: '1px solid var(--color-border)', paddingTop: 8 }}>
      <summary style={{ cursor: 'pointer', fontWeight: 600 }}>Transcript and annotations</summary>
      {opened && <TranscriptContent key={url} url={url} />}
    </details>
  );
}
