import React, { useEffect, useRef, useState } from 'react';
import { Button, Chip, MONO, TONE, toneFor } from '../primitives';
import { dashboardPath } from '../../../utils/dashboardPath';
import { markdownPartUrl, reportExports } from '../../../utils/reportExport.mjs';
import { evaluationLinkPath } from '../../../utils/evaluationLinks.mjs';
import { fixPromptMarkdown } from '../../../utils/fixPrompt.mjs';
import CopyFixPromptButton, { dashboardUrl } from './CopyFixPromptButton';
import { ScenarioDetail } from '../EvaluationRunPanels';
import ImplementFixButton from './ImplementFixButton';
import RunTimeline from './RunTimeline';
import { fmtMs } from '../../../utils/format';
import { fmtPasses, fmtScore, fmtSpend } from '../../../utils/evalFormat.mjs';
import { PASS_THRESHOLD, fmtDuration, plural, runElapsedMs } from '../../../utils/evaluationRuns.mjs';
import {
  answerStats, averageAnswerCost, findings as findingsFor, overviewHeadline, overviewLede, passNeeds, verdictPill,
} from '../../../utils/runOverview.mjs';
import CopyMarkdownButton from './CopyMarkdownButton';
import CopyLinkButton from './CopyLinkButton';

const TEXT = 'var(--font-text, inherit)';
const MUTED = 'var(--color-text-muted)';
const SECONDARY = 'var(--color-text-secondary)';
const PRIMARY = 'var(--color-text-primary)';
const BODY = 'var(--color-text-cell)';

const hrefFor = (path) => (typeof window === 'undefined' ? path : dashboardPath(path));

const h2 = { margin: 0, fontSize: 17, fontWeight: 650, letterSpacing: '-0.01em', color: PRIMARY };
const prose = { margin: 0, fontSize: 14, lineHeight: '22px', color: BODY, textWrap: 'pretty' };
const small = { fontSize: 13, lineHeight: '19px', color: SECONDARY, textWrap: 'pretty' };
const code = { fontFamily: MONO, fontSize: '0.88em', padding: '1px 5px', borderRadius: 4, background: 'var(--color-muted)', color: PRIMARY, overflowWrap: 'anywhere' };
const th = { textAlign: 'left', padding: '8px 12px', fontSize: 12, fontWeight: 600, color: SECONDARY, whiteSpace: 'nowrap', verticalAlign: 'bottom' };

function Pill({ pill, testId }) {
  const tone = TONE[pill.tone] || TONE.muted;
  return (
    <span
      data-testid={testId}
      title={pill.title}
      style={{ display: 'inline-block', padding: '2px 9px', borderRadius: 999, fontSize: 12, fontWeight: 600, whiteSpace: 'nowrap', background: tone.soft, color: tone.text }}
    >
      {pill.text}
    </span>
  );
}

function Section({ title, aside, children, testId }) {
  return (
    <section data-testid={testId} style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
      <div style={{ display: 'flex', alignItems: 'baseline', gap: 10, flexWrap: 'wrap' }}>
        <h2 style={h2}>{title}</h2>
        {aside && <span style={small}>{aside}</span>}
      </div>
      {children}
    </section>
  );
}

function Needs({ scenario }) {
  return (
    <span>
      {passNeeds(scenario).map((part, index) => (
        part.code != null ? <code key={index} style={code}>{part.code}</code> : <React.Fragment key={index}>{part.text}</React.Fragment>
      ))}
    </span>
  );
}

export default function RunOverview({
  run, evaluation, runNumber = null, runCount = null, runs = [], agentName = 'agent', columns = [], bars = [], totals = { passed: 0, total: 0 },
  settledCount = 0, expectedResults = 0, running = false, loading = false, scenarios = [], resultsByKey = {}, results = [],
  fixItems = [], judgedBy = 'rules', spend = null, sandboxLabel = null, reportPath = null, markdownUrl = null,
  rerun = { keys: [], dropped: [] }, evaluationId = null, labelFor = (result) => result?.model,
  onOpenRun, onRerunFailed, onRunAgain, group = null, onGroupChange, linkedResultId = null,
  onSelectResult, onBackToRun, onRerunKeys, onToggleEnabled, runnableFor, linked = false,
}) {
  // A link to one run, opened on a phone, lands on that run's report: the
  // page's totals, the list of suites and the run controls sit above it and
  // would otherwise fill the first two screens.
  const headline = useRef(null);
  useEffect(() => {
    if (!linked || loading || typeof window === 'undefined' || !window.matchMedia?.('(max-width: 640px)').matches) return undefined;
    // Once the results are in, and again after the totals above have
    // settled: they load on their own and would push the report down.
    const land = () => headline.current?.scrollIntoView({ block: 'start' });
    land();
    const settled = setTimeout(land, 600);
    return () => clearTimeout(settled);
  }, [linked, loading]);
  const [openKey, setOpenKey] = useState(null);
  const scenarioFilters = useRef(null);
  const [filter, setFilter] = useState('all');
  const [allFindings, setAllFindings] = useState(false);
  if (!run) return null;

  const complete = run.status === 'complete';
  const failed = run.status === 'failed';
  const elapsed = runElapsedMs(run);
  const judge = spend?.judge;
  // The engine meter covers the whole run even when the cost of an individual call is unknown.
  const missingJudgePrice = judge && (judge.cost == null || (judge.source && judge.source !== 'meter' && (
    (judge.run && judge.run.cost == null) || results.some((r) => r.judge_usage && r.judge_usage.cost == null)
  )));
  const knownCostsOnly = missingJudgePrice || (spend?.agent && spend.agent.priced !== spend.agent.count);
  const lede = overviewLede({
    run, runNumber, agentName, scenarioCount: scenarios.length, modelCount: columns.length, judgedBy,
    duration: elapsed ? fmtDuration(elapsed) : null,
    cost: spend?.total != null && !knownCostsOnly ? fmtSpend(spend.total, { estimated: spend.totalEstimated }) : null,
    sandbox: sandboxLabel,
  });
  const found = loading ? [] : findingsFor(fixItems, results, columns, labelFor);
  const byScenario = new Map();
  for (const result of results) {
    if (!byScenario.has(result.scenario_key)) byScenario.set(result.scenario_key, []);
    byScenario.get(result.scenario_key).push(result);
  }
  const replaysFor = (scenario) => byScenario.get(scenario.key) || [];
  const overall = answerStats(results);
  const families = new Map();
  for (const scenario of scenarios) {
    const replays = replaysFor(scenario);
    if (!scenario.group || !replays.length) continue;
    if (!families.has(scenario.group)) families.set(scenario.group, []);
    families.get(scenario.group).push(...replays);
  }
  const inspectGroup = (value) => {
    onGroupChange(value);
    setFilter('all');
    scenarioFilters.current?.scrollIntoView({ block: 'start' });
    scenarioFilters.current?.focus({ preventScroll: true });
  };
  const changed = (result) => run.comparison?.results?.[result.id]?.kind;
  // How many of a finding's scenarios passed in their last completed run:
  // a regression to act on, apart from a failure that was already there.
  const newlyFailing = (finding) => new Set(results
    .filter((r) => r && finding.scenarioKeys.includes(r.scenario_key) && (finding.item.kind === 'instruction' || r.fault === finding.item.fault) && changed(r) === 'regressed')
    .map((r) => r.scenario_key)).size;
  const filters = {
    all: () => true,
    failed: (s) => replaysFor(s).some((r) => ['failed', 'errored'].includes(r.status)),
    regressed: (s) => replaysFor(s).some((r) => changed(r) === 'regressed'),
    improved: (s) => replaysFor(s).some((r) => changed(r) === 'improved'),
  };
  const scope = scenarios.filter((s) => !group || s.group === group);
  const rows = scope.filter(filters[filter]);
  const select = (scenario) => {
    const id = replaysFor(scenario)[0]?.id;
    if (id && onSelectResult) onSelectResult(id);
    else setOpenKey(openKey === scenario.key ? null : scenario.key);
  };
  const renderScenario = (scenario) => (
    <ScenarioDetail scenario={scenario} run={run} columns={columns} running={running}
      resultsByKey={resultsByKey} onRerun={(s) => onRerunKeys?.([s.key])} onToggleEnabled={onToggleEnabled}
      canMutate={!!scenario.id && !scenario.orphan} markdownUrl={markdownUrl} evaluationId={evaluationId} linkedResultId={linkedResultId} />
  );
  if (linkedResultId) {
    const target = results.find((r) => r.id === linkedResultId);
    const scenario = target && scenarios.find((s) => s.key === target.scenario_key);
    return (
      <article className="aa-scenario-report" data-testid="scenario-report" style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 1fr)', gap: 12, fontFamily: TEXT }}>
        <div><Button size="sm" onClick={onBackToRun}>← Run #{runNumber} report</Button></div>
        {scenario ? <>
          <span style={small}>{[scenario.group, scenario.key].filter(Boolean).join(' · ')}</span>
          <h1 style={{ ...h2, fontSize: 24 }}>{scenario.prompt || scenario.key}</h1>
          <p style={prose}><strong>To pass</strong> <Needs scenario={scenario} /></p>
          {renderScenario(scenario)}
        </> : <p role="status">{loading ? 'Loading scenario…' : 'This result is unavailable.'}</p>}
      </article>
    );
  }
  const downloads = reportExports(reportPath);
  const durations = results.filter((r) => r.status !== 'pending' && Number.isFinite(r.duration_ms))
    .map((r) => r.duration_ms).sort((a, b) => a - b);
  const p95 = durations[Math.ceil(durations.length * 0.95) - 1];
  const errors = results.filter((r) => r.status === 'errored').length;
  const shortOf = (label) => bars.find((bar) => bar.label === label)?.short || String(label).split('/').pop();
  // Best first; models level on passes keep the run's own order.
  const ranked = bars.map((bar, at) => ({ bar, at })).sort((a, b) => ((b.bar.passed ?? -1) - (a.bar.passed ?? -1)) || (a.at - b.at)).map((entry) => entry.bar);

  return (
    <article className="aa-run-report" data-testid="run-overview" style={{ display: 'flex', flexDirection: 'column', gap: 32, maxWidth: 940, fontFamily: TEXT, padding: '8px 4px 4px' }}>
      {/* The run in one sentence, then a paragraph. */}
      <header style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
        <h1 ref={headline} data-testid="overview-headline" style={{ scrollMarginTop: 12, margin: 0, fontSize: 28, lineHeight: '34px', fontWeight: 700, letterSpacing: '-0.02em', color: PRIMARY, textWrap: 'balance' }}>
          {overviewHeadline({ run, bars, totals, settled: settledCount, expected: expectedResults })}
        </h1>
        <p data-testid="overview-lede" style={{ ...prose, fontSize: 15, lineHeight: '24px', maxWidth: 720 }}>{lede}</p>
        {!loading && overall.total > 0 && <p style={{ ...prose, margin: 0 }}>
          <strong>Average answer cost</strong> {averageAnswerCost(overall)}
          {spend?.total != null && knownCostsOnly && <span style={small}>{` · Known run cost ${fmtSpend(spend.total, { estimated: spend.totalEstimated })}`}</span>}
          {judge && <span style={small}>{` · ${missingJudgePrice && judge.cost != null ? 'Known judge cost' : 'Judge total'} ${judge.cost == null ? 'unpriced' : fmtSpend(judge.cost, { estimated: judge.estimated })}`}</span>}
        </p>}
        {!loading && results.length > 0 && <p style={{ ...small, margin: 0 }}>
          {plural(errors, 'execution error')}{p95 != null && ` · P95 replay latency ${fmtMs(p95)} (${durations.length} timed)`}
        </p>}
        <RunTimeline run={run} number={runNumber} rows={runs} onOpen={onOpenRun} latest={runNumber != null && runNumber === runCount} />
        {failed && (
          <p data-testid="overview-error" style={{ ...prose, color: 'var(--color-error-text)', background: 'var(--color-error-soft)', borderRadius: 8, padding: '8px 12px' }}>
            {run.error_message || 'The run did not record why it failed.'}
          </p>
        )}
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap', marginTop: 4 }}>
          {downloads && <details style={{ position: 'relative' }}>
            <summary style={{ cursor: 'pointer', fontSize: 13, padding: '6px 9px' }}>Download report</summary>
            <div style={{ display: 'flex', gap: 12, padding: 8 }}>
              {[['html', 'HTML'], ['md', 'Markdown'], ['json', 'JSON']].map(([key, label]) => (
                <a key={key} href={hrefFor(downloads[key])} download data-testid={`overview-export-${key}`}>{label}</a>
              ))}
            </div>
          </details>}
          {complete && !loading && rerun.keys.length > 0 && (
            <Button size="sm" onClick={() => onRerunFailed?.()} testId="overview-rerun-failed" title="Replay every scenario that failed on any model">
              {`Re-run ${plural(rerun.keys.length, 'failed scenario')}`}
            </Button>
          )}
          {failed && <Button size="sm" onClick={() => onRunAgain?.()} testId="overview-run-again">Run again</Button>}
          <CopyMarkdownButton url={markdownUrl} label="Copy as Markdown" testId="overview-copy-markdown" title="Copy the whole report as Markdown, for a pull request or an issue" />
          <CopyLinkButton evaluationId={evaluationId} runId={run.id} label="Copy link" testId="overview-copy-link" title="Copy a link that opens this run, for a teammate in your organization" />
        </div>
      </header>

      {!loading && families.size > 0 && <details className="aa-report-families">
        <summary>Results by question family ({families.size})</summary>
        <table>
          <thead><tr><th scope="col">Question family</th><th scope="col">Passed</th><th scope="col">Avg. answer cost</th></tr></thead>
          <tbody>{Array.from(families, ([name, replays]) => {
            const stats = answerStats(replays);
            return <tr key={name}><th scope="row">{onGroupChange
              ? <button type="button" onClick={() => inspectGroup(name)}>{name}</button>
              : name}</th><td>{fmtPasses(stats.passed, stats.total)}</td><td>{averageAnswerCost(stats)}</td></tr>;
          })}</tbody>
        </table>
      </details>}

      {/* What the run found: one card per fault, each with its fix. */}
      {complete && !loading && (
        <Section
          title="What we found"
          aside={found.length ? null : totals.total > 0 && totals.total === totals.passed ? 'Every replay passed.' : 'No suggested fixes recorded.'}
          testId="overview-findings"
        >
          {found.length > 0 && (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(280px, 100%), 1fr))', gap: 12 }}>
              {(allFindings ? found : found.slice(0, 2)).map((finding) => (
                <div key={finding.id} data-testid="overview-finding" style={{ border: '1px solid var(--color-border)', borderRadius: 12, padding: '14px 16px', display: 'flex', flexDirection: 'column', gap: 8, background: 'var(--color-card)', minWidth: 0 }}>
                  <h3 style={{ margin: 0, fontSize: 15, lineHeight: '21px', fontWeight: 650, color: PRIMARY, textWrap: 'balance' }}>{finding.title}</h3>
                  {finding.happened && <p style={{ ...prose, fontSize: 13, lineHeight: '20px' }}>{finding.happened}</p>}
                  {evaluation ? <ImplementFixButton key={`${run.id}-${finding.id}`} item={finding.item} evaluation={evaluation} run={run} />
                    : finding.fix && <p style={prose}>{finding.fix}</p>}
                  <button
                    type="button"
                    onClick={() => { const scenario = scenarios.find((s) => finding.scenarioKeys.includes(s.key)); if (scenario) select(scenario); }}
                    title={`Show ${finding.scenarioKeys.join(', ')}`}
                    style={{ ...small, marginTop: 'auto', background: 'none', border: 0, padding: '4px 0 0', textAlign: 'left', cursor: 'pointer', color: 'var(--color-info)' }}
                  >
                    {`${finding.scope}${newlyFailing(finding) ? ` · ${newlyFailing(finding)} newly failing` : ''} →`}
                  </button>
                  <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                    <CopyFixPromptButton build={() => fixPromptMarkdown({ item: finding.item, evaluation, run, runNumber, results, scenarios, agentName, labelFor, dashboardUrl: dashboardUrl() })} />
                    <CopyMarkdownButton text={finding.item.markdown} testId="copy-fix-markdown" />
                    {runnableFor?.(finding.scenarioKeys).keys.length > 0 && (
                      <Button size="sm" onClick={() => onRerunKeys(runnableFor(finding.scenarioKeys).keys)}>Re-run affected scenarios</Button>
                    )}
                    {finding.item.action?.path && <a href={hrefFor(finding.item.action.path)}>{finding.item.action.label || 'View tool'}</a>}
                  </div>
                </div>
              ))}
            </div>
          )}
          {found.length > 2 && <div><Button size="sm" onClick={() => setAllFindings(!allFindings)}>
            {allFindings ? 'Show top two findings' : `Show all ${found.length} findings`}
          </Button></div>}
          {found.length > 0 && <CopyMarkdownButton url={markdownPartUrl(markdownUrl, { part: 'fix_items' })} label="Copy findings as Markdown" testId="copy-fixes-markdown" />}
        </Section>
      )}

      {/* How each model did. */}
      {!failed && bars.length > 0 && (
        <Section title="Results" aside="Replays passed per model" testId="overview-results">
          <div style={{ display: 'flex', flexDirection: 'column', gap: 10, maxWidth: 720 }}>
            {ranked.map((bar) => {
              const stats = answerStats(bar.label ? results.filter((r) => labelFor(r) === bar.label) : results);
              const counted = bar.passed != null && bar.total;
              const ratio = counted ? bar.passed / bar.total : 0;
              const tone = TONE[toneFor(ratio)];
              return (
                <div key={bar.label || 'all'} data-testid="overview-bar" style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 200px) minmax(40px, 1fr) max-content', alignItems: 'center', gap: 12 }}>
                  <span style={{ fontFamily: MONO, fontSize: 13, color: PRIMARY, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={bar.label || undefined}>{bar.short || 'all'}</span>
                  <span style={{ height: 12, borderRadius: 999, background: 'var(--color-muted)', overflow: 'hidden' }}>
                    <span style={{ display: 'block', height: '100%', width: `${Math.round(ratio * 100)}%`, borderRadius: 999, background: tone.strong }} />
                  </span>
                  <span style={{ fontSize: 14, fontWeight: 650, color: PRIMARY, textAlign: 'right', fontVariantNumeric: 'tabular-nums' }}>{counted ? `${bar.passed}/${bar.total}` : '—'}</span>
                  {!loading && stats.total > 0 && <span style={{ ...small, gridColumn: '1 / -1' }}>Average answer cost {averageAnswerCost(stats)}</span>}
                </div>
              );
            })}
          </div>
        </Section>
      )}

      {/* Every scenario: what was asked, what a pass needs, how each model did. */}
      {!running && (!failed || results.length > 0) && (scenarios.length > 0 || loading) && (
        <Section
          title="Scenario by scenario"
          aside="Open a scenario to review its verdict and transcript."
          testId="overview-scenarios"
        >
          <div ref={scenarioFilters} tabIndex={-1} style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {group && onGroupChange && <Button size="sm" onClick={() => inspectGroup(null)} title="Show all question families">{group} ×</Button>}
            {Object.entries({ all: 'All', failed: 'Failed', regressed: 'Newly failing', improved: 'Newly passing' }).map(([value, label]) => {
              const count = scope.filter(filters[value]).length;
              if (!count && value !== 'all' && value !== filter) return null;
              return <Chip key={value} selected={filter === value} onClick={() => setFilter(value)}>{label} {count}</Chip>;
            })}
          </div>
          <div style={{ border: '1px solid var(--color-border)', borderRadius: 12, overflowX: 'auto', background: 'var(--color-card)' }}>
            <table className="aa-report-scenarios" role="table" style={{ width: '100%', borderCollapse: 'collapse', fontSize: 14 }}>
              <thead role="rowgroup">
                <tr role="row" style={{ borderBottom: '1px solid var(--color-border)' }}>
                  <th role="columnheader" scope="col" style={{ ...th, width: '38%' }}>The user asks</th>
                  <th role="columnheader" scope="col" style={{ ...th, minWidth: 170 }}>A pass needs</th>
                  {columns.map((label) => <th key={label} role="columnheader" scope="col" style={{ ...th, fontFamily: MONO, fontWeight: 600, color: PRIMARY }} title={label}>{shortOf(label)}</th>)}
                </tr>
              </thead>
              <tbody role="rowgroup">
                {rows.map((scenario, index) => {
                  const open = openKey === scenario.key;
                  const toggle = () => select(scenario);
                  const id = replaysFor(scenario)[0]?.id;
                  const path = id && evaluationLinkPath({ evaluationId, runId: run.id, resultId: id });
                  return (
                    <React.Fragment key={scenario.key}>
                      <tr role="row"
                        id={`overview-scenario-${scenario.key}`}
                        data-testid="overview-scenario"
                        data-open={open ? 'true' : undefined}
                        onClick={toggle}
                        style={{ borderTop: index ? '1px solid var(--color-border-light)' : undefined, cursor: 'pointer', background: open ? 'var(--color-background)' : undefined }}
                      >
                        <td role="cell">
                          {path ? <a href={hrefFor(path)} onClick={(event) => {
                            event.stopPropagation();
                            if (!onSelectResult || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
                            event.preventDefault();
                            onSelectResult(id);
                          }}
                            style={{ color: PRIMARY, fontSize: 14, lineHeight: '21px', fontWeight: 550 }}>{scenario.prompt || scenario.key}</a>
                            : <button type="button" aria-expanded={open} onClick={(event) => { event.stopPropagation(); toggle(); }}>{scenario.prompt || scenario.key}</button>}
                          <div style={{ fontFamily: MONO, fontSize: 11, color: MUTED, marginTop: 3 }}>
                            {scenario.key}{scenario.group ? ` · ${scenario.group}` : ''}
                          </div>
                        </td>
                        <td role="cell" style={{ fontSize: 13, lineHeight: '20px', color: BODY }}>
                          <span className="aa-report-cell-label" aria-hidden="true">To pass</span>
                          <Needs scenario={scenario} />
                        </td>
                        {columns.map((label) => {
                          const matches = replaysFor(scenario).filter((r) => labelFor(r) === label);
                          const single = matches[0] || resultsByKey[scenario.key]?.[label];
                          const stats = answerStats(matches.length ? matches : (single ? [single] : []));
                          const movements = new Set(matches.map(changed));
                          return <td key={label} role="cell">
                            <span className="aa-report-cell-label" aria-hidden="true" title={label}>{shortOf(label)}</span>
                            {matches.length > 1 && stats.total ? <span>{stats.passed}/{stats.total} passed</span>
                              : <Pill pill={verdictPill(single, { running: loading })} testId="overview-verdict" />}
                            {stats.total > 0 && <div style={small}>{stats.total > 1 ? 'Avg. answer cost' : 'Answer cost'} {averageAnswerCost(stats)}</div>}
                            {movements.has('regressed') && <div style={{ ...small, color: TONE.error.text }}>↓ Newly failing</div>}
                            {movements.has('improved') && <div style={{ ...small, color: TONE.success.text }}>↑ Newly passing</div>}
                          </td>;
                        })}
                      </tr>
                      {open && (
                        <tr role="row" data-testid="overview-scenario-detail" style={{ background: 'var(--color-background)' }}>
                          <td role="cell" colSpan={2 + columns.length} style={{ padding: '4px 12px 16px' }}>
                            {renderScenario(scenario)}
                          </td>
                        </tr>
                      )}
                    </React.Fragment>
                  );
                })}
                {loading && (
                  <tr role="row"><td role="cell" colSpan={2 + columns.length} style={small}>Loading this run’s results…</td></tr>
                )}
              </tbody>
            </table>
          </div>
        </Section>
      )}

      {/* How to read the numbers. */}
      {!failed && (
        <p data-testid="overview-method" style={{ ...small, maxWidth: 720, margin: 0 }}>
          <strong style={{ color: BODY }}>Method. </strong>
          {`Each scenario is one user message replayed through @${agentName} in a fresh conversation`}
          {columns.length > 1 ? ' for each selected model' : ''}
          {`. A replay passes when its own checks hold and it scores ${fmtScore(PASS_THRESHOLD)} or more; `}
          {judgedBy === 'rules' ? 'scores come from rules, with no judge model.' : `scores come from ${judgedBy}.`}
          {' Average answer cost uses priced, completed attempts, including failures. Judge fees are tracked separately.'}
          {spend?.totalEstimated ? ' Costs marked ~ are estimated from tokens × model rates.' : ''}
        </p>
      )}
    </article>
  );
}
