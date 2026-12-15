import React, { useState, useEffect, useCallback } from 'react';
import { useTheme } from '../../contexts/ThemeContext';
import SandboxClaudeLogin from './SandboxClaudeLogin';
import { dashboardPath } from '../../utils/dashboardPath';
import {
  CLAUDE_CODE_API_KEY_PLACEHOLDER,
  CLAUDE_CODE_POLICY_URL,
  CLAUDE_CONSOLE_URL,
  claudeCodeAuth,
  claudeCodeCardState,
} from '../../utils/codeSessions.mjs';
import { requestConfirm } from '../../utils/confirm.mjs';

const PROVIDER = 'claude_code';

// Settings -> Integrations: how Claude Code sessions authenticate.
//
// Usually with the owner's Anthropic API key, stored like a provider key
// (write-only, masked hint) and handed to checkout sandboxes so the booted
// app can run Claude Code sessions. When the install runs them on this
// machine's own Claude Code login instead (claude_code_auth "local_login"),
// there is no key to store: the card shows whether that login is there.
// Claude subscription tokens are never asked for (see CLAUDE_CODE_POLICY_URL).
// onChange fires after a save or a disconnect, so the sandbox card can
// unlock or lock its session panel.
export default function ClaudeCodeIntegrationCard({ onChange }) {
  const { darkMode } = useTheme();
  const [state, setState] = useState(null); // { configured, hint, updated_at, needs_replacing }
  const [auth, setAuth] = useState(null); // claudeCodeAuth of the sandbox listing
  const [editing, setEditing] = useState(false);
  const [input, setInput] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState(null);
  const [sandboxes, setSandboxes] = useState([]);
  const [sandboxId, setSandboxId] = useState('');

  const load = useCallback(async () => {
    try {
      const [keys, listing] = await Promise.all([fetch('/api/provider_keys'), fetch('/api/sandboxes?sandbox_type=app_runtime')]);
      if (!keys.ok || !listing.ok) throw new Error('load failed');
      const [keyData, listingData] = await Promise.all([keys.json(), listing.json()]);
      setState((keyData.provider_keys || []).find((row) => row.provider === PROVIDER) || { configured: false });
      setAuth(claudeCodeAuth(listingData));
      const ready = (listingData.sandboxes || []).filter((sandbox) => sandbox.status === 'ready');
      setSandboxes(ready);
      setSandboxId((current) => ready.some((sandbox) => sandbox.session_id === current) ? current : ready[0]?.session_id || '');
    } catch (e) {
      setError('Could not load the Claude Code connection. Are you signed in?');
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const save = async () => {
    if (!input.trim() || saving) return;
    setSaving(true);
    setError(null);
    try {
      const res = await fetch('/api/provider_keys', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ provider: PROVIDER, credential: input.trim() }),
      });
      if (!res.ok) {
        const data = await res.json().catch(() => ({}));
        throw new Error(Array.isArray(data.error) ? data.error.join(', ') : 'Could not save the API key.');
      }
      setEditing(false);
      setInput('');
      await load();
      onChange?.();
    } catch (e) {
      setError(e.message);
    } finally {
      setSaving(false);
    }
  };

  const remove = async () => {
    if (!(await requestConfirm({
      title: 'Remove the Claude Code API key?',
      message: 'Sessions using a sandbox subscription keep their login.',
      confirmLabel: 'Remove key',
      danger: true,
    }))) return;
    try {
      const res = await fetch(`/api/provider_keys/${PROVIDER}`, { method: 'DELETE' });
      if (!res.ok) throw new Error('delete failed');
      await load();
      onChange?.();
    } catch (e) {
      setError('Could not disconnect Claude Code.');
    }
  };

  const muted = darkMode ? 'text-gray-400' : 'text-gray-500';
  const card = claudeCodeCardState(auth, state);
  const configured = card.keyForm && state?.configured;
  const toneClass = {
    success: darkMode ? 'text-green-400' : 'text-green-600',
    error: darkMode ? 'text-amber-300' : 'text-amber-700',
    neutral: muted,
  }[card.tone];
  const link = `underline ${darkMode ? 'text-gray-300' : 'text-gray-700'}`;

  return (
    <div className="space-y-3">
      <div className="flex items-center justify-between">
        <div className="flex items-center space-x-3">
          <span className="font-mono text-sm" aria-hidden="true">&gt;_</span>
          <div>
            <p className={`font-medium ${darkMode ? 'text-white' : 'text-gray-900'}`}>Claude Code</p>
            <p className={`text-sm ${toneClass}`}>{card.status}</p>
          </div>
        </div>
        {card.keyForm && (
          <div className="flex items-center space-x-2">
            {configured && !editing && (
              <button onClick={remove} className={`px-3 py-1 text-sm rounded ${darkMode ? 'text-red-300 hover:bg-red-900/40' : 'text-red-600 hover:bg-red-50'}`}>
                {card.view === 'sandbox_login' ? 'Remove API key' : 'Disconnect'}
              </button>
            )}
            <button
              onClick={() => { setEditing(!editing); setInput(''); setError(null); }}
              className={`px-3 py-1 text-sm rounded ${darkMode ? 'bg-gray-700 text-gray-300 hover:bg-gray-600' : 'bg-gray-200 text-gray-700 hover:bg-gray-300'}`}
            >
              {editing ? 'Cancel' : card.view === 'sandbox_login' ? configured ? 'Update API key' : 'Add API key' : card.needsReplacing ? 'Replace' : configured ? 'Update' : 'Connect'}
            </button>
          </div>
        )}
        {card.view === 'local_login' && (
          <button
            onClick={() => { setError(null); load(); onChange?.(); }}
            className={`px-3 py-1 text-sm rounded ${darkMode ? 'bg-gray-700 text-gray-300 hover:bg-gray-600' : 'bg-gray-200 text-gray-700 hover:bg-gray-300'}`}
          >
            Check again
          </button>
        )}
      </div>

      {card.view === 'local_login' && (
        <p className={`text-xs ${muted}`}>
          Sessions run <code className="font-mono">claude</code> on this machine with its own login, which the dashboard
          never reads or stores.{' '}
          {card.loginHint && (
            <>
              Run <code className="font-mono">{card.loginHint}</code> on this machine, as the user the dashboard runs as,
              then check again.
            </>
          )}
        </p>
      )}

      {card.needsReplacing && !editing && (
        <p className={`text-xs ${darkMode ? 'text-amber-300' : 'text-amber-700'}`}>
          The Claude subscription token stored here is no longer used: Anthropic does not allow third-party apps to hold
          Claude.ai credentials. Replace it with an Anthropic API key to run Claude Code sessions.
        </p>
      )}

      {card.keyForm && editing && (
        <>
          <div className="flex items-center space-x-2">
            <input
              type="password"
              data-aa-secret=""
              value={input}
              onChange={(e) => setInput(e.target.value)}
              onKeyDown={(e) => e.key === 'Enter' && save()}
              placeholder={CLAUDE_CODE_API_KEY_PLACEHOLDER}
              aria-label="Anthropic API key"
              autoFocus
              className={`flex-1 px-3 py-2 border rounded-lg text-sm font-mono ${
                darkMode ? 'bg-gray-800 border-gray-700 text-white placeholder-gray-500' : 'bg-white border-gray-300 text-gray-900'
              }`}
            />
            <button
              onClick={save}
              disabled={!input.trim() || saving}
              className="px-4 py-2 bg-red-500 text-white rounded-lg hover:bg-red-600 disabled:opacity-50 text-sm"
            >
              {saving ? 'Saving…' : 'Save'}
            </button>
          </div>
          <p className={`text-xs ${muted}`}>
            Paste an Anthropic API key (<code className="font-mono">sk-ant-api…</code>) from the{' '}
            <a href={CLAUDE_CONSOLE_URL} target="_blank" rel="noreferrer" className={link}>Claude Console</a>.
            We encrypt the key at rest and pass it to checkout sandboxes to run Claude Code.{' '}
            <code className="font-mono">claude setup-token</code> creates a subscription token{' '}
            (<code className="font-mono">sk-ant-oat…</code>).{' '}
            This field <a href={CLAUDE_CODE_POLICY_URL} target="_blank" rel="noreferrer" className={link}>cannot store subscription tokens</a>.
            {card.view === 'sandbox_login' && ' To use your subscription, sign in to a sandbox below.'}
          </p>
        </>
      )}

      {card.view === 'sandbox_login' && <div className="space-y-3">
        {sandboxes.length > 0 ? <>
          <label className={`block text-xs ${muted}`}>Sandbox
            <select aria-label="Claude subscription sandbox" value={sandboxId} onChange={(event) => setSandboxId(event.target.value)} className="w-full mt-2 p-2 border rounded" style={{ background: 'var(--color-background)', color: 'var(--color-text-primary)', borderColor: 'var(--color-border)' }}>
              {sandboxes.map((sandbox) => <option key={sandbox.session_id} value={sandbox.session_id}>{sandbox.repository} · {sandbox.session_id.slice(0, 8)}</option>)}
            </select>
          </label>
          {sandboxes.find((sandbox) => sandbox.session_id === sandboxId) && <SandboxClaudeLogin key={sandboxId} sandbox={sandboxes.find((sandbox) => sandbox.session_id === sandboxId)} onChange={() => { load(); onChange?.(); }} />}
        </> : <p className={`text-sm ${muted}`}>Start a checkout sandbox in <a className="underline" href={dashboardPath('/projects')}>Projects</a> to connect your Claude subscription.</p>}
        <p className={`text-xs ${muted}`}>Each member uses their own sandbox login. Sessions without a personal login use the account’s Anthropic API key when one is connected.</p>
      </div>}

      {error && (
        <div className={`p-3 rounded-lg text-sm border ${darkMode ? 'bg-red-900/20 border-red-800 text-red-300' : 'bg-red-50 border-red-200 text-red-700'}`}>
          {error}
        </div>
      )}
    </div>
  );
}
