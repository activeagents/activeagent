import React, { useState } from 'react';
import { Button, Chip, MONO, TONE, toneFor } from '../primitives';
import { dashboardPath, navigateTo } from '../../../utils/dashboardPath';
import { timeAgo } from '../../../utils/format';
import { fmtScore, fmtSpend } from '../../../utils/evalFormat.mjs';
import { PASS_THRESHOLD, fmtDuration, plural, runElapsedMs } from '../../../utils/evaluationRuns.mjs';
import {
  calledTools, explainResult, findings as findingsFor, overviewHeadline, overviewLede, passNeeds, verdictPill,
} from '../../../utils/runOverview.mjs';
import CopyMarkdownButton from './CopyMarkdownButton';
import CopyLinkButton from './CopyLinkButton';

// A scenario run read as a short report rather than as a build console:
// one sentence for the result, a paragraph for what ran, what was found
// (each with its fix), a bar per model, then every scenario as what was
// asked, what a pass needs and how each model did — with the reason and the
// answer one click away. The run's shareable report and its exports sit in
// the header as ordinary buttons.
//
// Everything is a prop the suite panel already derives for its Details
// view; nothing here fetches. `onShowDetails(key)` switches to Details,
// opening that scenario's row when a key is given.

const TEXT = 'var(--font-text, inherit)';
const MUTED = 'var(--color-text-muted)';
const SECONDARY = 'var(--color-text-secondary)';
const PRIMARY = 'var(--color-text-primary)';
const BODY = 'var(--color-text-cell)';

const hrefFor = (path) => (typeof window === 'undefined' ? '#' : dashboardPath(path));

const h2 = { margin: 0, fontSize: 17, fontWeight: 650, letterSpacing: '-0.01em', color: PRIMARY };
const prose = { margin: 0, fontSize: 14, lineHeight: '22px', color: BODY, textWrap: 'pretty' };
const small = { fontSize: 13, lineHeight: '19px', color: SECONDARY, textWrap: 'pretty' };
const code = { fontFamily: MONO, fontSize: '0.88em', padding: '1px 5px', borderRadius: 4, background: 'var(--color-muted)', color: PRIMARY, overflowWrap: 'anywhere' };
const th = { textAlign: 'left', padding: '8px 12px', fontSize: 12, fontWeight: 600, color: SECONDARY, whiteSpace: 'nowrap', verticalAlign: 'bottom' };
const td = { padding: '12px', verticalAlign: 'top' };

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

// One model's result for the open scenario: the verdict, why, what it
// called and what it answered.
function Explanation({ label, short, result, running }) {
  const pill = verdictPill(result, { running });
  const { happened, fix, suggestion } = explainResult(result);
  const tools = calledTools(result);
  const settled = result && result.status !== 'pending';
  return (
    <div data-testid="overview-explanation" style={{ display: 'flex', flexDirection: 'column', gap: 8, minWidth: 0 }}>
      <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
        <span style={{ fontFamily: MONO, fontSize: 13, fontWeight: 600, color: PRIMARY }} title={label}>{short}</span>
        <Pill pill={pill} />
      </div>
      {happened && <p style={{ ...prose, fontSize: 13, lineHeight: '20px' }}>{happened}</p>}
      {fix && <p style={{ ...prose, fontSize: 13, lineHeight: '20px' }}><strong style={{ color: PRIMARY }}>Fix: </strong>{fix}</p>}
      {suggestion && <p style={{ ...prose, fontSize: 13, lineHeight: '20px', fontStyle: 'italic' }}>{`Suggested instruction: “${suggestion}”`}</p>}
      {settled && (
        <div style={small}>
          {tools.length ? 'Called ' : 'Called no tools.'}
          {tools.map((tool, index) => (
            <React.Fragment key={tool.name}>
              {index > 0 && ', '}
              <code style={{ ...code, color: tool.errored ? 'var(--color-error-text)' : PRIMARY }}>{tool.name}</code>
              {tool.count > 1 && ` ×${tool.count}`}
              {tool.errored && ' (returned an error)'}
            </React.Fragment>
          ))}
        </div>
      )}
      {settled && result.output && (
        <blockquote style={{ margin: 0, padding: '8px 12px', borderLeft: '3px solid var(--color-border-strong)', background: 'var(--color-card)', borderRadius: '0 8px 8px 0', fontSize: 13, lineHeight: '20px', color: BODY, whiteSpace: 'pre-wrap', maxHeight: 220, overflow: 'auto' }}>
          {result.output}
        </blockquote>
      )}
    </div>
  );
}

export default function RunOverview({
  run, runNumber = null, runs = [], agentName = 'agent', columns = [], bars = [], totals = { passed: 0, total: 0 },
  settledCount = 0, expectedResults = 0, running = false, loading = false, scenarios = [], resultsByKey = {}, results = [],
  fixItems = [], judgedBy = 'rules', delta = null, spend = null, sandboxLabel = null, reportPath = null, markdownUrl = null,
  rerun = { keys: [], dropped: [] }, evaluationId = null, labelFor = (result) => result?.model,
  onOpenRun, onRerunFailed, onRunAgain, onShowDetails,
}) {
  const [openKey, setOpenKey] = useState(null);
  const [failedOnly, setFailedOnly] = useState(false);
  if (!run) return null;

  const complete = run.status === 'complete';
  const failed = run.status === 'failed';
  const elapsed = runElapsedMs(run);
  const lede = overviewLede({
    run, runNumber, agentName, scenarioCount: scenarios.length, modelCount: columns.length, judgedBy,
    duration: elapsed ? fmtDuration(elapsed) : null,
    cost: spend?.total != null ? fmtSpend(spend.total, { estimated: spend.totalEstimated }) : null,
    delta, sandbox: sandboxLabel,
  });
  const found = loading ? [] : findingsFor(fixItems, results, columns, labelFor);
  const cell = (scenario, label) => resultsByKey[scenario.key]?.[label] || null;
  const failedOn = (scenario) => columns.some((label) => {
    const result = cell(scenario, label);
    return result && result.status !== 'pending' && result.status !== 'passed';
  });
  const failedCount = scenarios.filter(failedOn).length;
  const rows = failedOnly ? scenarios.filter(failedOn) : scenarios;
  const shortOf = (label) => bars.find((bar) => bar.label === label)?.short || String(label).split('/').pop();
  // Best first; models level on passes keep the run's own order.
  const ranked = bars.map((bar, at) => ({ bar, at })).sort((a, b) => ((b.bar.passed ?? -1) - (a.bar.passed ?? -1)) || (a.at - b.at)).map((entry) => entry.bar);
  const when = running ? `started ${timeAgo(run.created_at)}` : timeAgo(run.completed_at || run.created_at);
  const jumpTo = (keys) => {
    const key = (keys || [])[0];
    if (!key) return;
    setFailedOnly(false);
    setOpenKey(key);
    if (typeof document !== 'undefined') {
      requestAnimationFrame(() => document.getElementById(`overview-scenario-${key}`)?.scrollIntoView({ behavior: 'smooth', block: 'center' }));
    }
  };

  return (
    <article data-testid="run-overview" style={{ display: 'flex', flexDirection: 'column', gap: 32, maxWidth: 940, fontFamily: TEXT, padding: '8px 4px 4px' }}>
      {/* The run in one sentence, then a paragraph. */}
      <header style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
          <span style={{ fontSize: 13, fontWeight: 600, color: SECONDARY }}>{`Run #${runNumber ?? '?'} · ${when}`}</span>
          {runs.length > 1 && (
            <span style={{ display: 'inline-flex', gap: 4, alignItems: 'center', flexWrap: 'wrap', marginLeft: 4 }} data-testid="overview-run-switcher">
              {runs.map((row) => (
                <Chip
                  key={row.run.id}
                  square
                  mono
                  selected={row.run.id === run.id}
                  onClick={() => onOpenRun?.(row.run)}
                  title={`${row.run.status} · ${timeAgo(row.run.completed_at || row.run.created_at)}`}
                >
                  {`#${row.number}`}
                </Chip>
              ))}
            </span>
          )}
        </div>
        <h1 data-testid="overview-headline" style={{ margin: 0, fontSize: 28, lineHeight: '34px', fontWeight: 700, letterSpacing: '-0.02em', color: PRIMARY, textWrap: 'balance' }}>
          {overviewHeadline({ run, bars, totals, settled: settledCount, expected: expectedResults })}
        </h1>
        <p data-testid="overview-lede" style={{ ...prose, fontSize: 15, lineHeight: '24px', maxWidth: 720 }}>{lede}</p>
        {failed && (
          <p data-testid="overview-error" style={{ ...prose, color: 'var(--color-error-text)', background: 'var(--color-error-soft)', borderRadius: 8, padding: '8px 12px' }}>
            {run.error_message || 'The run did not record why it failed.'}
          </p>
        )}
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap', marginTop: 4 }}>
          {reportPath && (
            <a
              href={hrefFor(reportPath)}
              onClick={(event) => { event.preventDefault(); navigateTo(reportPath); }}
              data-testid="overview-report"
              title="The full report for this run: one page you can share, download or print"
              style={{ padding: '6px 12px', borderRadius: 8, fontSize: 13, fontWeight: 500, textDecoration: 'none', background: 'var(--color-card)', border: '1px solid var(--color-border-strong)', color: PRIMARY }}
            >
              Open full report
            </a>
          )}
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

      {/* What the run found: one card per fault, each with its fix. */}
      {complete && !loading && (
        <Section
          title="What we found"
          aside={found.length ? null : 'Nothing to fix — every replay passed.'}
          testId="overview-findings"
        >
          {found.length > 0 && (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(280px, 100%), 1fr))', gap: 12 }}>
              {found.map((finding) => (
                <div key={finding.id} data-testid="overview-finding" style={{ border: '1px solid var(--color-border)', borderRadius: 12, padding: '14px 16px', display: 'flex', flexDirection: 'column', gap: 8, background: 'var(--color-card)', minWidth: 0 }}>
                  <h3 style={{ margin: 0, fontSize: 15, lineHeight: '21px', fontWeight: 650, color: PRIMARY, textWrap: 'balance' }}>{finding.title}</h3>
                  {finding.happened && <p style={{ ...prose, fontSize: 13, lineHeight: '20px' }}>{finding.happened}</p>}
                  {finding.fix && <p style={{ ...prose, fontSize: 13, lineHeight: '20px' }}><strong style={{ color: PRIMARY }}>Fix: </strong>{finding.fix}</p>}
                  <button
                    type="button"
                    onClick={() => jumpTo(finding.scenarioKeys)}
                    title={`Show ${finding.scenarioKeys.join(', ')}`}
                    style={{ ...small, marginTop: 'auto', background: 'none', border: 0, padding: '4px 0 0', textAlign: 'left', cursor: 'pointer', color: 'var(--color-info)' }}
                  >
                    {`${finding.scope} →`}
                  </button>
                </div>
              ))}
            </div>
          )}
          {found.length > 0 && (
            <div style={small}>
              <button type="button" onClick={() => onShowDetails?.()} style={{ background: 'none', border: 0, padding: 0, cursor: 'pointer', font: 'inherit', color: 'var(--color-info)' }} data-testid="overview-open-fixes">
                Open Details
              </button>
              {' to copy a fix prompt, open the tools involved or re-run one fix’s scenarios.'}
            </div>
          )}
        </Section>
      )}

      {/* How each model did. */}
      {!failed && bars.length > 0 && (
        <Section title="Results" aside={`Scenarios passed, out of ${scenarios.length}`} testId="overview-results">
          <div style={{ display: 'flex', flexDirection: 'column', gap: 10, maxWidth: 720 }}>
            {ranked.map((bar) => {
              const counted = bar.passed != null && bar.total;
              const ratio = counted ? bar.passed / bar.total : 0;
              const tone = TONE[toneFor(ratio)];
              return (
                <div key={bar.label || 'all'} data-testid="overview-bar" style={{ display: 'grid', gridTemplateColumns: 'minmax(110px, 200px) minmax(80px, 1fr) 56px', alignItems: 'center', gap: 12 }}>
                  <span style={{ fontFamily: MONO, fontSize: 13, color: PRIMARY, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }} title={bar.label || undefined}>{bar.short || 'all'}</span>
                  <span style={{ height: 12, borderRadius: 999, background: 'var(--color-muted)', overflow: 'hidden' }}>
                    <span style={{ display: 'block', height: '100%', width: `${Math.round(ratio * 100)}%`, borderRadius: 999, background: tone.strong }} />
                  </span>
                  <span style={{ fontSize: 14, fontWeight: 650, color: PRIMARY, textAlign: 'right', fontVariantNumeric: 'tabular-nums' }}>{counted ? `${bar.passed}/${bar.total}` : '—'}</span>
                </div>
              );
            })}
          </div>
        </Section>
      )}

      {/* Every scenario: what was asked, what a pass needs, how each model did. */}
      {!failed && scenarios.length > 0 && (
        <Section
          title="Scenario by scenario"
          aside="Select a scenario to read why it passed or failed."
          testId="overview-scenarios"
        >
          {failedCount > 0 && failedCount < scenarios.length && (
            <div style={{ display: 'flex', gap: 6 }}>
              <Chip selected={!failedOnly} onClick={() => setFailedOnly(false)}>{`All ${scenarios.length}`}</Chip>
              <Chip selected={failedOnly} onClick={() => setFailedOnly(true)} testId="overview-failed-only">{`Failed ${failedCount}`}</Chip>
            </div>
          )}
          <div style={{ border: '1px solid var(--color-border)', borderRadius: 12, overflowX: 'auto', background: 'var(--color-card)' }}>
            <table style={{ width: '100%', borderCollapse: 'collapse', fontSize: 14 }}>
              <thead>
                <tr style={{ borderBottom: '1px solid var(--color-border)' }}>
                  <th style={{ ...th, width: '38%' }}>The user asks</th>
                  <th style={{ ...th, minWidth: 170 }}>A pass needs</th>
                  {columns.map((label) => <th key={label} style={{ ...th, fontFamily: MONO, fontWeight: 600, color: PRIMARY }} title={label}>{shortOf(label)}</th>)}
                </tr>
              </thead>
              <tbody>
                {rows.map((scenario, index) => {
                  const open = openKey === scenario.key;
                  const toggle = () => setOpenKey(open ? null : scenario.key);
                  return (
                    <React.Fragment key={scenario.key}>
                      <tr
                        id={`overview-scenario-${scenario.key}`}
                        data-testid="overview-scenario"
                        data-open={open ? 'true' : undefined}
                        onClick={toggle}
                        style={{ borderTop: index ? '1px solid var(--color-border-light)' : undefined, cursor: 'pointer', background: open ? 'var(--color-background)' : undefined }}
                      >
                        <td style={td}>
                          <button
                            type="button"
                            aria-expanded={open}
                            onClick={(event) => { event.stopPropagation(); toggle(); }}
                            style={{ display: 'block', width: '100%', background: 'none', border: 0, padding: 0, textAlign: 'left', cursor: 'pointer', font: 'inherit', fontSize: 14, lineHeight: '21px', color: PRIMARY, textWrap: 'pretty' }}
                          >
                            {scenario.prompt || scenario.key}
                          </button>
                          <div style={{ fontFamily: MONO, fontSize: 11, color: MUTED, marginTop: 3 }}>
                            {scenario.key}{scenario.group ? ` · ${scenario.group}` : ''}
                          </div>
                        </td>
                        <td style={{ ...td, fontSize: 13, lineHeight: '20px', color: BODY }}><Needs scenario={scenario} /></td>
                        {columns.map((label) => (
                          <td key={label} style={td}><Pill pill={verdictPill(cell(scenario, label), { running: running || loading })} testId="overview-verdict" /></td>
                        ))}
                      </tr>
                      {open && (
                        <tr data-testid="overview-scenario-detail" style={{ background: 'var(--color-background)' }}>
                          <td colSpan={2 + columns.length} style={{ padding: '4px 12px 16px' }}>
                            {scenario.notes && <p style={{ ...small, fontStyle: 'italic', margin: '0 0 12px' }}>{scenario.notes}</p>}
                            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(300px, 100%), 1fr))', gap: 20 }}>
                              {columns.map((label) => (
                                <Explanation key={label} label={label} short={shortOf(label)} result={cell(scenario, label)} running={running} />
                              ))}
                            </div>
                            <div style={{ ...small, marginTop: 12 }}>
                              <button
                                type="button"
                                onClick={() => onShowDetails?.(scenario.key)}
                                data-testid="overview-open-scenario"
                                style={{ background: 'none', border: 0, padding: 0, cursor: 'pointer', font: 'inherit', color: 'var(--color-info)' }}
                              >
                                Open in Details
                              </button>
                              {' for timing, tokens, cost and the recorded replay.'}
                            </div>
                          </td>
                        </tr>
                      )}
                    </React.Fragment>
                  );
                })}
                {loading && (
                  <tr><td colSpan={2 + columns.length} style={{ ...td, ...small }}>Loading this run’s results…</td></tr>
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
          {columns.length > 1 ? `, once per model (${plural(scenarios.length * columns.length, 'replay')})` : ''}
          {`. A replay passes when its own checks hold and it scores ${fmtScore(PASS_THRESHOLD)} or more; `}
          {judgedBy === 'rules' ? 'scores come from rules, with no judge model.' : `scores come from ${judgedBy}.`}
          {spend?.totalEstimated ? ' Costs marked ~ are estimated from tokens × model rates.' : ''}
        </p>
      )}
    </article>
  );
}
