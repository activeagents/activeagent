import React, { useCallback, useEffect, useState } from 'react';
import { Button, Card, MicroLabel } from './primitives';
import GithubIntegrationCard from './GithubIntegrationCard';
import ClaudeCodeIntegrationCard from './ClaudeCodeIntegrationCard';
import CodexIntegrationCard from './CodexIntegrationCard';
import McpServerConfigsPanel from './McpServerConfigsPanel';
import ProviderKeysCard, { useProviderKeyEditor } from './ProviderKeysCard';
import { providerKeysPath } from '../../utils/providerKeys.mjs';
import { dashboardPath } from '../../utils/dashboardPath';
import EvaluationForm from './evaluations/EvaluationForm';

function ProviderSetup({ onChange }) {
  const scope = window.ACTIVE_AGENT_DASHBOARD?.meta?.personalProviderKeys ? 'personal' : undefined;
  const [keys, setKeys] = useState(null);
  const [error, setError] = useState(null);
  const load = useCallback(async () => {
    try {
      const res = await fetch(providerKeysPath('/api/provider_keys', scope));
      if (!res.ok) throw new Error();
      setKeys((await res.json()).provider_keys || []);
    } catch {
      setError('Could not load provider keys.');
    }
  }, [scope]);
  useEffect(() => { load(); }, [load]);
  const editor = useProviderKeyEditor({
    scope, onError: setError, onKeysChanged: async () => { await load(); onChange(); },
  });
  return <>
    {error && <p role="alert">{error}</p>}
    {keys && <ProviderKeysCard scope={scope} providerKeys={keys} editor={editor} />}
  </>;
}

// Only these local components are addressable. No model-provided props, HTML,
// links or form values. Opening a panel is a user action, even on a replay.
const panels = new Map([
  ['provider_keys', ['Provider keys', ProviderSetup]],
  ['mcp', ['MCP servers', McpServerConfigsPanel]],
  ['github', ['GitHub', GithubIntegrationCard]],
  ['codex', ['Codex', CodexIntegrationCard]],
  ['claude_code', ['Claude Code', ClaudeCodeIntegrationCard]],
]);

export function SetupPanels({ choices = [...panels.keys()], onChange }) {
  const [active, setActive] = useState(null);
  const Panel = panels.get(active)?.[1];
  const options = choices.filter(id => panels.has(id));
  if (!options.length) return null;
  return <div style={{ display: 'grid', gap: 12 }}>
    <div style={{ display: 'flex', gap: 6, alignItems: 'center', flexWrap: 'wrap' }}>
      <MicroLabel>Set up</MicroLabel>
      {options.map(id => <Button key={id} size="sm" variant={id === active ? 'primary' : 'secondary'}
        onClick={() => setActive(active === id ? null : id)}>{panels.get(id)[0]}</Button>)}
    </div>
    {Panel && <Card padding={18} style={{ minWidth: 0 }}>
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, marginBottom: 14 }}>
        <span style={{ color: 'var(--color-text-secondary)', fontSize: 13 }}>Enter credentials here. Form values stay out of the conversation.</span>
        <Button size="sm" onClick={() => setActive(null)}>Close</Button>
      </div>
      <Panel onChange={onChange} onChanged={onChange} />
    </Card>}
  </div>;
}

export function EvaluationProposal({ draft, agents, onSaved }) {
  const [open, setOpen] = useState(false);
  const agent = agents.find(a => a.id === draft.agent_id);
  if (draft.saved) return <a href={dashboardPath('/evaluations')}>Saved {draft.saved.name} · View evaluations →</a>;
  return <Card padding={16} style={{ display: 'grid', gap: 12, minWidth: 0 }}>
    <MicroLabel>Evaluation draft · {draft.scenarios.length} cases</MicroLabel>
    <strong>{draft.name}</strong>
    <div style={{ display: 'grid', gap: 4, fontSize: 13, color: 'var(--color-text-secondary)' }}>
      {agent ? 'Suggested agent · ' + agent.name : 'Choose an existing agent or save the proposed agent first.'}
      <div>Save now and run later from Evaluations.</div>
    </div>
    {!open && draft.scenarios.map((item, index) =>
      <div key={index} style={{ paddingTop: 10, borderTop: '1px solid var(--color-border)', overflowWrap: 'anywhere', fontSize: 13 }}>
        <div>{item.prompt}</div>
        {[['contains', 'Expect'], ['not_contains', 'Exclude'], ['tools', 'Tools']].map(([field, label]) =>
          item[field]?.length > 0 && <div key={field} style={{ color: 'var(--color-text-secondary)' }}>{label} · {item[field].join(', ')}</div>)}
      </div>)}
    {open
      ? <EvaluationForm agents={agents} proposal={draft} onCreated={onSaved} onCancel={() => setOpen(false)} />
      : <Button style={{ justifySelf: 'start' }} onClick={() => setOpen(true)}>Review evaluation →</Button>}
  </Card>;
}
