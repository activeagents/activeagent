import React, { useState } from 'react';
import { Button } from '../primitives';
import ModelPicker from '../ModelPicker';
import ReplayRunnerPicker, { localRunnerName } from './ReplayRunnerPicker';
import { saveJudgeModel } from './JudgeChip';

export default function SuiteJudgeSettings({ evaluation, runners, models, onChanged }) {
  const pinned = evaluation.judge_model || '';
  const pinnedRunner = runners.find(runner => pinned === runner.id + '/local');
  const [runnerId, setRunnerId] = useState(pinnedRunner?.id || '');
  const [apiModel, setApiModel] = useState(pinnedRunner ? '' : pinned);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState(null);
  const candidate = runnerId ? runnerId + '/local' : apiModel.trim();
  const unavailable = runnerId && !runners.some(runner => runner.id === runnerId && runner.available);
  const save = async event => {
    event.preventDefault();
    if (candidate === pinned || unavailable || saving) return;
    setSaving(true);
    setError(null);
    try {
      await saveJudgeModel(evaluation.id, candidate);
      await onChanged?.();
    } catch (e) {
      setError(e.message);
    } finally {
      setSaving(false);
    }
  };
  return <details className="aa-suite-judge">
    <summary>Judge for next run · {pinnedRunner ? localRunnerName(pinnedRunner.id) : pinned || 'Suite default'}</summary>
    <form onSubmit={save}>
      <ReplayRunnerPicker purpose="judge" runners={runners} value={runnerId} onChange={setRunnerId} onRefresh={onChanged}>
        <ModelPicker value={apiModel} onChange={setApiModel} models={models} aria-label="Judge model for next run" placeholder="Default judge, or type a model" />
      </ReplayRunnerPicker>
      <Button size="sm" type="submit" disabled={candidate === pinned || unavailable || saving}>{saving ? 'Saving…' : 'Save judge'}</Button>
      {error && <p role="alert">{error}</p>}
    </form>
  </details>;
}
