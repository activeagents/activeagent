import React, { useId } from 'react';
import { dashboardPath } from '../../../utils/dashboardPath';

const names = { codex: 'OpenAI via Codex', claude_code: 'Claude Code' };
export const localRunnerName = id => names[id] || id;
export const savedLocalRunner = models => models?.length === 1
  ? Object.keys(names).find(id => models[0] === id + '/local' || models[0] === names[id]) || ''
  : '';

export default function ReplayRunnerPicker({ runners, value, onChange, onRefresh, purpose = 'replay', children }) {
  const id = useId();
  if (!runners?.length) return children;
  const runner = runners.find((entry) => entry.id === value);
  return (
    <div className="aa-replay-runner" data-purpose={purpose}>
      <label htmlFor={id}>{purpose === 'judge' ? 'Judge with' : 'Replay with'}</label>
      <select id={id} value={value} onChange={event => onChange(event.target.value)}
        aria-describedby={runner ? id + '-status' : undefined}>
        <option value="">{purpose === 'judge' ? 'Configured judge' : 'Configured models'}</option>
        {runners.map(entry => <option key={entry.id} value={entry.id}>
          {localRunnerName(entry.id)} · {entry.available ? 'signed in' : 'setup required'}
        </option>)}
      </select>
      {!runner && children}
      {runner && <div id={id + '-status'} className="aa-replay-runner-help" role="status">
        {runner.available
          ? (purpose === 'judge' ? 'Scores answers using this CLI login. Judge usage is tracked separately.' : 'Uses the CLI login on this development machine. The suite’s judge is configured separately.')
          : <>{runner.reason || 'Connect the CLI on this development machine.'}{' '}
            <a href={dashboardPath('/settings?tab=integrations')}>Integration settings</a>
            {onRefresh && <button type="button" onClick={onRefresh}>Check again</button>}</>}
      </div>}
    </div>
  );
}
