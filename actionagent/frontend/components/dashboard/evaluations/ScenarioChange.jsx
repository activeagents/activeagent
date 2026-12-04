import React from 'react';
import { dashboardPath } from '../../../utils/dashboardPath';
import { evaluationLinkPath } from '../../../utils/evaluationLinks.mjs';
import { TONE } from '../primitives';

const trendTone = (delta) => delta > 0 ? TONE.success : delta < 0 ? TONE.error : TONE.muted;
const points = (value) => Math.abs(value) < 0.1 && value !== 0 ? '<0.1' : String(Number(Math.abs(value).toFixed(1)));

const percent = (passed, total) => `${Math.round(100 * passed / total)}%`;

// The runs the matched replays are measured against. A targeted rerun
// leaves the scenarios it skipped with an older baseline, so a full run
// after it compares against more than one run, and says which.
export function baselineText(baselines) {
  if (!baselines?.length) return 'its previous run';
  if (baselines.length === 1) return `run #${baselines[0].number}`;
  return `each scenario’s last completed run: ${baselines.map(({ number, replays }) => `#${number} (${replays} ${replays === 1 ? 'replay' : 'replays'})`).join(', ')}`;
}

export function RunChangeSummary({ summary }) {
  if (!summary) return <span>Loading the run comparison…</span>;
  if (!summary.total) return <span>No scenario replays to compare.</span>;
  if (!summary.matched) return <span>No comparable earlier results for these replays.</span>;
  const { total, matched, previous_passed, current_passed, improved, regressed } = summary;
  const delta = 100 * (current_passed - previous_passed) / matched;
  const tone = trendTone(delta);
  return (
    <div style={{ display: 'grid', gap: 5 }}>
      <strong style={{ justifySelf: 'start', color: tone.text, background: tone.soft, padding: '3px 8px', borderRadius: 5 }}>
        {delta === 0 ? 'Pass rate unchanged' : `${delta > 0 ? '↑ Improved' : '↓ Regressed'} ${points(delta)} percentage points`}
      </strong>
      <span>{percent(previous_passed, matched)} → {percent(current_passed, matched)} passed among matched replays · {improved} newly passing · {regressed} newly failing</span>
      <span>{matched} of {total} replays matched to the same scenario, model and trial in {baselineText(summary.baselines)}.</span>
    </div>
  );
}

const explanations = {
  first_seen: 'No earlier completed run for this scenario',
  no_matching_replay: 'Model or trial absent from the previous run',
  ambiguous_replay: 'Multiple replays share this trial number',
  checks_changed: 'Scenario or judging criteria changed',
  checks_unrecorded: 'Scenario definition not recorded, so no change is measured',
  unscored: 'One or both replays had no pass/fail result',
  improved: 'Newly passing',
  regressed: 'Newly failing',
};

export function ScenarioChange({ comparison, evaluationId }) {
  if (!comparison) return null;
  const { kind, current_status, baseline_run_id, baseline_number, baseline_result_id, score_change } = comparison;
  const tone = trendTone(kind === 'improved' ? 1 : kind === 'regressed' ? -1 : 0);
  const label = kind === 'unchanged' ? (current_status === 'passed' ? 'Still passing' : 'Still failing') : explanations[kind];
  const path = baseline_run_id && evaluationLinkPath({ evaluationId, runId: baseline_run_id, resultId: baseline_result_id });
  return (
    <span style={{ fontSize: 13, color: tone.text }}>
      {kind === 'improved' ? '↑ ' : kind === 'regressed' ? '↓ ' : ''}{label}
      {score_change != null && score_change !== 0 && ` · score ${score_change > 0 ? '+' : '−'}${Math.abs(score_change)}`}
      {path && <> · <a href={typeof window === 'undefined' ? path : dashboardPath(path)}>Run #{baseline_number}</a></>}
    </span>
  );
}
