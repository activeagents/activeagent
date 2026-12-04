import React, { useState, useEffect, useCallback, useRef } from 'react';
import { dashboardPath, dashboardRelativePath, pushDashboardPath } from '../../utils/dashboardPath';
import { evaluationLink, includeLinkedEvaluation } from '../../utils/evaluationHistory.mjs';
import { evaluationLinkFromPath, evaluationLinkPath } from '../../utils/evaluationLinks.mjs';
import { useTheme } from '../../contexts/ThemeContext';
import ScenarioSuitePanel from './ScenarioSuitePanel';
import EvaluationForm from './evaluations/EvaluationForm';
import EvaluationRunDetail from './evaluations/EvaluationRunDetail';
import CriteriaFooter from './evaluations/CriteriaFooter';
import JudgeCalibration from './evaluations/JudgeCalibration';
import CopyMarkdownButton from './evaluations/CopyMarkdownButton';
import CopyLinkButton from './evaluations/CopyLinkButton';
import ModelLeaderboard from './evaluations/ModelLeaderboard';
import RunsList, { RunBadge, runsSummary } from './evaluations/RunsList';
import { fmtRate } from './evaluations/SpendStrip';
import { Badge, Button, Card, Glyph, StatCard, MONO, TONE, toneFor } from './primitives';
import { splitModelLabel, timeAgo } from '../../utils/format';
import { COST_LEGEND, fmtPasses, fmtPercent, fmtSpend } from '../../utils/evalFormat.mjs';
import {
  criterionGroup, evaluationStanding, headlineRun, headlineSummary, modelCount, modelLeaderboard, notCountedText, plural, runLabel, runSpend,
  samplingFixItems,
} from '../../utils/evaluationRuns.mjs';
import { requestConfirm } from '../../utils/confirm.mjs';
import { reportExports } from '../../utils/reportExport.mjs';

// Evaluations, each with every run it has had. An evaluation is a named set
// of criteria against one agent — scored over its recorded generations, or,
// as a scenario suite, replayed through it — and its runs are the record of
// whether the agent is getting better. The page lists evaluations with their
// run history; a run opens to a scorecard per model cohort, the judge's
// verdict, the criteria × models matrix (or, for a suite, the scenario
// matrix) and what the run asks to fix. Every figure on screen is a field
// the app recorded, including what each run cost: the agent's side, which
// is what operating it costs, apart from the judge's, which is the
// evaluation's own.

// Mean-score tone: a score is not a pass ratio, so it keeps the thresholds
// the sampling evaluations have always used.
const scoreTone = (value) => (value >= 0.85 ? 'success' : value >= 0.7 ? 'warning' : 'error');

// Routes under /evaluations: the report page of one run …
const reportRefFromPath = () => {
  const match = dashboardRelativePath().match(/^\/evaluations\/(\d+)\/runs\/(\d+)\/report/);
  if (match) return { evaluationId: match[1], runId: match[2] };
  const query = evaluationLink(window.location.search);
  return query?.runId ? query : null;
};

// … or one evaluation, open, optionally one of its runs, and optionally one
// scenario result of that run (see utils/evaluationLinks.mjs).
const runRefFromPath = () => evaluationLinkFromPath(dashboardRelativePath());

// Which evaluation the URL names, as a string id: `?evaluation=` (the older
// deep link) or the path. Either may point outside the first index page.
const linkedIdFromLocation = () =>
  evaluationLink(window.location.search)?.evaluationId || (runRefFromPath() ? String(runRefFromPath().evaluationId) : null);

const monoStyle = (size = 11, color = 'var(--color-text-muted)') => ({ fontFamily: MONO, fontSize: size, color });

// How many things an evaluation asks to fix: its headline run's
// recommendations (a suite's from its report, a sampling run's from its own
// scores), plus one when its latest run failed.
const fixCountFor = (evaluation) => {
  const run = headlineRun(evaluation);
  const failed = evaluation.latest_run?.status === 'failed' ? 1 : 0;
  if (!run) return failed;
  if (evaluation.scenario_suite) {
    return (run.scores?._recommendations || []).length + failed;
  }
  return samplingFixItems(evaluation, run).length + failed;
};

// How an evaluation's standing reads on its card: nothing for one that
// counts, a badge for one the tiles leave out and why.
const STANDING_BADGE = {
  stale: { tone: 'warning', text: 'stale', title: 'Its headline run scored an earlier version of the agent, so the tiles leave it out' },
  unrecorded: { tone: 'muted', text: 'version not recorded', title: 'Nothing says which version of the agent its headline run scored; it still counts' },
  archived: { tone: 'muted', text: 'archived', title: 'Archived: kept with its runs, left out of the tiles' },
};

// embedded hides the page title when this renders inside the agent detail
// page's Evals tab, which already carries the heading, and keeps the page
// off the URL. agentId scopes every number on the page to that agent — an
// account-wide average under one agent's name reads as that agent's score,
// which it is not.
export default function EvaluationsView({ embedded = false, agentId = null }) {
  const { darkMode } = useTheme();
  // Which run's report the URL asks for; the agent page's embedded Evals tab
  // has no URL of its own, so it never routes.
  const [reportRef, setReportRef] = useState(() => (embedded ? null : reportRefFromPath()));
  // The report page is one document of unknown length; framing it at a fixed
  // height buried its fix items behind a nested scrollbar. The frame is
  // same-origin, so it can be sized to its own content and the dashboard page
  // scrolls as one.
  const reportFrame = useRef(null);
  // Bumped when the framed document loads, so the sizing effect re-runs
  // against the new document rather than the one it replaced.
  const [reportLoads, setReportLoads] = useState(0);
  const [reportHeight, setReportHeight] = useState(null);

  // Observing lives in an effect rather than the load handler: React discards
  // what a handler returns, so an observer created there is never disconnected
  // and outlives every navigation away from the report.
  useEffect(() => {
    const body = reportFrame.current?.contentDocument?.body;
    if (!body) return undefined;

    // Measure the body, never the documentElement: the <html> box grows to
    // whatever height this effect just gave the frame, so measuring it feeds
    // the resize back into itself and the frame grows on every navigation.
    const measure = () => setReportHeight(body.scrollHeight);
    measure();
    // Same fallback the chart width hook uses: a runtime without
    // ResizeObserver still resizes with the window rather than throwing.
    if (typeof ResizeObserver === 'undefined') {
      window.addEventListener('resize', measure);
      return () => window.removeEventListener('resize', measure);
    }
    const observer = new ResizeObserver(measure);
    observer.observe(body);
    return () => observer.disconnect();
  }, [reportLoads, reportRef]);

  // A new report is framed at the fallback height until its own is measured;
  // keeping the stale one would size the next report to the last one.
  useEffect(() => setReportHeight(null), [reportRef]);

  const [evaluations, setEvaluations] = useState([]);
  const [agents, setAgents] = useState([]);
  // What the model pickers offer, from the list (see EvaluationForm): the
  // provider a judge model runs on, whether reading the credentials that
  // decide it failed, and the providers runs have credentials for.
  const [judgeProvider, setJudgeProvider] = useState(undefined);
  const [judgeProviderError, setJudgeProviderError] = useState(false);
  const [modelProviders, setModelProviders] = useState(undefined);
  const [isLoading, setIsLoading] = useState(true);
  const [loadError, setLoadError] = useState(null);
  // Accordion state per evaluation; the first suite opens by default.
  const [openIds, setOpenIds] = useState(null);
  // The run the URL opens: a sampling evaluation's run page, or the run a
  // suite's panel selects.
  const [openRun, setOpenRun] = useState(() => {
    if (embedded) return null;
    const ref = runRefFromPath();
    return ref?.runId ? ref : null;
  });
  const [linkedEvaluationId, setLinkedEvaluationId] = useState(() => (embedded ? null : linkedIdFromLocation()));
  // Run history per sampling evaluation, loaded when its card opens:
  // { runs (newest first, up to RUNS_PAGE), runCount }.
  const [histories, setHistories] = useState({});
  const [showForm, setShowForm] = useState(false);
  const [runningId, setRunningId] = useState(null);
  const [deletingId, setDeletingId] = useState(null);
  const [archivingId, setArchivingId] = useState(null);
  // Archived evaluations leave the list unless asked for; the API says how
  // many it left out.
  const [showArchived, setShowArchived] = useState(false);
  const [showLeaderboard, setShowLeaderboard] = useState(false);
  const [archivedCount, setArchivedCount] = useState(0);

  // URL → state: browser back/forward, and in-app navigation.
  useEffect(() => {
    if (embedded) return undefined;
    const applyPath = () => {
      setReportRef(reportRefFromPath());
      const ref = runRefFromPath();
      setOpenRun(ref?.runId ? ref : null);
      const linked = linkedIdFromLocation();
      setLinkedEvaluationId(linked);
      if (linked) setOpenIds((current) => new Set([...(current || []), Number(linked)]));
    };
    window.addEventListener('popstate', applyPath);
    window.addEventListener('dashboard:navigate', applyPath);
    return () => {
      window.removeEventListener('popstate', applyPath);
      window.removeEventListener('dashboard:navigate', applyPath);
    };
  }, [embedded]);

  const fetchEvaluations = useCallback(async () => {
    try {
      // Scoped server-side: the endpoint caps at the 50 most recent, so
      // narrowing here rather than after the fetch is what makes an agent's
      // older evaluations reachable at all.
      const query = new URLSearchParams();
      if (agentId) query.set('agent_id', agentId);
      if (showArchived) query.set('archived', '1');
      const search = query.toString();
      const response = await fetch(`/api/evaluations${search ? `?${search}` : ''}`);
      if (!response.ok) throw new Error(`Request failed (${response.status})`);
      const data = await response.json();
      setArchivedCount(Number(data.archived_count) || 0);
      setJudgeProvider(data.judge_provider ?? null);
      setJudgeProviderError(data.judge_provider_error === true);
      setModelProviders(Array.isArray(data.model_providers) ? data.model_providers : null);
      let list = data.evaluations || [];
      let linkError = null;
      try {
        list = await includeLinkedEvaluation(list, linkedEvaluationId, fetch);
      } catch (error) {
        linkError = error.message;
      }
      setEvaluations(list);
      setOpenIds((current) => {
        if (current) return current;
        const first = linkedEvaluationId
          ? list.find((e) => String(e.id) === linkedEvaluationId)
          : (list.find((e) => e.scenario_suite) || list[0]);
        return new Set(first ? [first.id] : []);
      });
      setLoadError(linkError);
    } catch (error) {
      setLoadError(error.message);
      setModelProviders((current) => (current === undefined ? null : current));
    } finally {
      setIsLoading(false);
    }
  }, [agentId, linkedEvaluationId, showArchived]);

  // The run history (up to RUNS_PAGE) is one request per sampling
  // evaluation, made when its card opens rather than for every row in the
  // list. A suite's panel loads its own.
  const loadHistory = useCallback(async (evaluationId) => {
    try {
      const response = await fetch(`/api/evaluations/${evaluationId}`);
      if (!response.ok) throw new Error(`Could not load this evaluation's runs (HTTP ${response.status})`);
      const data = await response.json();
      setHistories((prev) => ({
        ...prev,
        [evaluationId]: { runs: data.evaluation?.runs || [], runCount: data.evaluation?.run_count ?? null },
      }));
    } catch (error) {
      // Recorded so the card renders what the index already knows instead
      // of retrying on every render.
      setHistories((prev) => ({ ...prev, [evaluationId]: { runs: null, runCount: null, error: error.message } }));
      setLoadError(error.message);
    }
  }, []);

  useEffect(() => {
    fetchEvaluations();
    fetch('/api/agents')
      .then((r) => (r.ok ? r.json() : { agents: [] }))
      .then((data) => setAgents(data.agents || []))
      .catch(() => setAgents([]));
  }, [fetchEvaluations]);

  useEffect(() => {
    const wanted = new Set([...(openIds || []), ...(openRun ? [openRun.evaluationId] : [])]);
    wanted.forEach((id) => {
      const evaluation = evaluations.find((e) => e.id === id);
      if (evaluation && !evaluation.scenario_suite && !histories[id]) loadHistory(id);
    });
  }, [openIds, openRun, evaluations, histories, loadHistory]);

  // A link to one evaluation scrolls its card into view once the list has
  // landed; a link to a run's result is scrolled to by the suite's panel,
  // which opens the result's row.
  const scrolledTo = useRef(null);
  useEffect(() => {
    if (embedded || isLoading || !linkedEvaluationId || scrolledTo.current === linkedEvaluationId) return;
    if (runRefFromPath()?.resultId) return;
    const card = typeof document !== 'undefined'
      ? document.querySelector(`[data-evaluation-id="${CSS.escape(String(linkedEvaluationId))}"]`)
      : null;
    if (!card) return;
    scrolledTo.current = linkedEvaluationId;
    card.scrollIntoView({ behavior: 'smooth', block: 'start' });
  }, [embedded, isLoading, linkedEvaluationId, evaluations]);

  const setPath = (path) => {
    if (!embedded && dashboardRelativePath() !== path) pushDashboardPath(path);
  };

  const isOpen = (id) => !!openIds?.has(id);
  const toggleOpen = (evaluation) => {
    const opening = !isOpen(evaluation.id);
    setOpenIds((current) => {
      const next = new Set(current || []);
      if (opening) next.add(evaluation.id);
      else next.delete(evaluation.id);
      return next;
    });
    setPath(opening ? `/evaluations/${evaluation.id}` : '/evaluations');
  };

  const openRunDetail = (evaluation, run) => {
    setOpenIds((current) => new Set([...(current || []), evaluation.id]));
    setOpenRun({ evaluationId: evaluation.id, runId: run.id });
    setPath(evaluationLinkPath({ evaluationId: evaluation.id, runId: run.id }));
  };

  const closeRunDetail = (evaluationId) => {
    setOpenRun(null);
    setPath(evaluationId ? `/evaluations/${evaluationId}` : '/evaluations');
  };

  // Runs a sampling evaluation again. A suite's runs start from its panel,
  // which chooses the scenarios and models.
  const handleRun = async (evaluation) => {
    setRunningId(evaluation.id);
    setLoadError(null);
    try {
      const response = await fetch(`/api/evaluations/${evaluation.id}/run`, {
        method: 'POST',
      });
      const data = await response.json().catch(() => ({}));
      if (!response.ok) {
        setLoadError((data.errors || [data.error]).filter(Boolean).join(', ') || `Run failed (HTTP ${response.status})`);
        return;
      }
      await Promise.all([fetchEvaluations(), loadHistory(evaluation.id)]);
      if (data.run && openRun?.evaluationId === evaluation.id) openRunDetail(evaluation, data.run);
    } finally {
      setRunningId(null);
    }
  };

  // Archives an evaluation, or brings it back: it keeps its runs but leaves
  // the list and the pooled figures until shown again.
  const handleArchive = async (evaluation, archived) => {
    setArchivingId(evaluation.id);
    setLoadError(null);
    try {
      const response = await fetch(`/api/evaluations/${evaluation.id}`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ evaluation: { archived } }),
      });
      const data = await response.json().catch(() => ({}));
      if (!response.ok) {
        setLoadError((data.errors || [data.error]).filter(Boolean).join(', ') || `${archived ? 'Archive' : 'Unarchive'} failed (HTTP ${response.status})`);
        return;
      }
      await fetchEvaluations();
    } finally {
      setArchivingId(null);
    }
  };

  // DELETE /api/evaluations/:id has always existed; nothing in the UI called
  // it, so a mis-created evaluation permanently blocked reuse of its name.
  const handleDelete = async (evaluation) => {
    if (!(await requestConfirm({
      title: `Delete ${evaluation.name}?`,
      message: 'Its runs are deleted with it. This cannot be undone.',
      confirmLabel: 'Delete evaluation',
      danger: true,
      requireText: evaluation.name,
    }))) return;
    setDeletingId(evaluation.id);
    setLoadError(null);
    try {
      const response = await fetch(`/api/evaluations/${evaluation.id}`, {
        method: 'DELETE',
      });
      if (response.ok || response.status === 404) {
        setEvaluations((prev) => prev.filter((e) => e.id !== evaluation.id));
        setOpenIds((current) => {
          const next = new Set(current || []);
          next.delete(evaluation.id);
          return next;
        });
        if (openRun?.evaluationId === evaluation.id) closeRunDetail(null);
      } else {
        setLoadError(`Delete failed (HTTP ${response.status})`);
      }
    } finally {
      setDeletingId(null);
    }
  };

  if (isLoading) {
    return (
      <div className="flex items-center justify-center h-64">
        <div className="animate-spin rounded-full h-8 w-8 border-b-2" style={{ borderBottomColor: 'var(--color-accent-ui)' }} />
      </div>
    );
  }

  // The request is already scoped; this is a belt-and-braces guard so the
  // list, the tiles, and the empty state can never disagree.
  const shownEvaluations = agentId
    ? evaluations.filter((e) => String(e.agent?.id) === String(agentId))
    : evaluations;

  // The runs a sampling card lists: its history once loaded, else the
  // latest run the index carried.
  const runsOf = (evaluation) => {
    const history = histories[evaluation.id];
    if (history?.runs) return { runs: history.runs, runCount: evaluation.run_count ?? history.runCount ?? null, loaded: true };
    return { runs: evaluation.latest_run ? [evaluation.latest_run] : [], runCount: evaluation.run_count ?? null, loaded: false };
  };

  if (reportRef) {
    const reportFiles = reportExports(`/evaluations/${reportRef.evaluationId}/runs/${reportRef.runId}/report`);
    const reportUrl = dashboardPath(reportFiles.report);
    const exportLinkStyle = { padding: '6px 12px', borderRadius: 8, fontSize: 13, fontWeight: 500, color: 'var(--color-text-cell)', border: '1px solid var(--color-border-strong)', textDecoration: 'none', whiteSpace: 'nowrap' };
    const framedUrl = `${reportUrl}?theme=${darkMode ? 'dark' : 'light'}`;
    return (
      <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
            <Button size="sm" onClick={() => { pushDashboardPath('/evaluations'); setReportRef(null); }}>
              <span style={{ fontFamily: MONO }}>{'<-'}</span> Evaluations
            </Button>
            <h1 style={{ margin: 0, fontSize: 24, fontWeight: 700, letterSpacing: '-0.01em', color: 'var(--color-text-primary)' }}>Run report</h1>
            <span style={monoStyle(11)}>{`evaluation ${reportRef.evaluationId} · run ${reportRef.runId}`}</span>
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }} data-testid="run-report-exports">
            <CopyMarkdownButton url={dashboardPath(reportFiles.markdown)} title="Copy the whole report as GitHub-flavored Markdown, for a pull request or an issue" testId="run-report-copy-markdown" />
            {[
              ['html', 'Download HTML', 'The report as one self-contained page'],
              ['json', 'Download JSON', 'The run as the evaluation report envelope — POST it to another install’s /api/evaluation_reports to import it'],
              ['md', 'Download Markdown', 'The report as GitHub-flavored Markdown'],
            ].map(([format, label, hint]) => (
              <a key={format} href={dashboardPath(reportFiles[format])} download title={hint} data-testid={`run-report-download-${format}`} style={exportLinkStyle}>
                {label}
              </a>
            ))}
            <a
              href={reportUrl}
              target="_blank"
              rel="noopener noreferrer"
              title="The report as one self-contained page, outside the dashboard"
              style={exportLinkStyle}
            >
              Open standalone <span style={{ fontFamily: MONO }}>{'->'}</span>
            </a>
          </div>
        </div>
        <iframe
          ref={reportFrame}
          src={framedUrl}
          title="Evaluation run report"
          allow="clipboard-write"
          onLoad={() => setReportLoads((n) => n + 1)}
          scrolling="no"
          style={{
            width: '100%', borderRadius: 12, border: '1px solid var(--color-border)',
            background: 'var(--color-background)', display: 'block',
            height: reportHeight ? `${reportHeight}px` : 'calc(100vh - 180px)',
          }}
        />
      </div>
    );
  }

  // A sampling evaluation's run has a page of its own. A suite's run opens
  // in the suite's panel, where the scenario matrix is, so the list stays.
  if (openRun) {
    const evaluation = shownEvaluations.find((e) => e.id === openRun.evaluationId);
    if (!evaluation || !evaluation.scenario_suite) {
      const { runs, runCount, loaded } = evaluation ? runsOf(evaluation) : { runs: [], runCount: null, loaded: true };
      return (
        <EvaluationRunDetail
          evaluation={evaluation}
          runs={runs}
          runCount={runCount}
          runId={openRun.runId}
          loading={!loaded}
          running={runningId === openRun.evaluationId}
          onSelectRun={(run) => openRunDetail(evaluation, run)}
          onRun={() => handleRun(evaluation)}
          onBack={() => closeRunDetail(null)}
          onOpenEvaluation={() => closeRunDetail(openRun.evaluationId)}
          onDelete={evaluation ? () => handleDelete(evaluation) : undefined}
          deleting={deletingId === openRun.evaluationId}
        />
      );
    }
  }

  // Page tiles, pooled over the headline run of each evaluation that
  // describes the agent as it is now — a stale or archived evaluation is
  // left out and the tiles say so — or, when the page is focused on one
  // evaluation, that evaluation's headline run alone.
  const summary = headlineSummary(shownEvaluations, { focusId: linkedEvaluationId });
  const { samplesScored, samplesPassed, passRatio, spend } = summary;
  const notCounted = notCountedText(summary);
  const agentNames = [...new Set(shownEvaluations.map((e) => e.agent?.name).filter(Boolean))];
  const modelsCompared = shownEvaluations.reduce((max, e) => Math.max(max, modelCount(e, headlineRun(e) || e.latest_run)), 0);
  const fixCounts = shownEvaluations.map(fixCountFor);
  const toFix = fixCounts.reduce((sum, count) => sum + count, 0);
  const toFixEvaluations = fixCounts.filter(Boolean).length;
  const evaluationsSub = shownEvaluations.length
    ? [
      `${plural(agentNames.length, 'agent')} · ${modelsCompared > 1 ? `${modelsCompared} models compared` : 'no model comparisons'}`,
      notCounted,
    ].filter(Boolean).join(' · ')
    : 'none defined yet';
  const scoredSub = summary.focused
    ? 'headline run of this evaluation'
    : `headline run of ${plural(summary.counted, 'current evaluation')}${notCounted ? ` · ${notCounted}` : ''}`;
  // The pass rate's fraction sits on the tile; when the runs compared
  // models, the leader under it and a toggle for the leaderboard, which
  // lays every model against every evaluation below the tiles.
  const leaderboard = modelLeaderboard(summary);
  const leader = leaderboard.length > 1 ? leaderboard[0] : null;
  // The operating figure clients budget against: the agent's spend over the
  // interactions the headline runs covered, with the judge's own spend
  // named apart so it never inflates it; "~" marks an estimated part. One
  // fact per line — the scope, then the two figures in mono so they line
  // up, then the estimate's legend when a part was estimated — in place of
  // a sentence that wrapped to four lines.
  const spendEstimated = (spend.agentCost != null && spend.estimated) || (spend.judgeCost != null && spend.judgeEstimated);
  const spendSub = spend.agentCost != null
    ? (
      <span style={{ display: 'flex', flexDirection: 'column', gap: 4 }}>
        <span data-testid="stat-agent-cost-scope">{`over ${plural(spend.interactions, 'interaction')}`}</span>
        <span style={{ display: 'grid', gridTemplateColumns: 'max-content minmax(0, 1fr)', columnGap: 10, rowGap: 2, fontFamily: MONO, fontSize: 11, color: 'var(--color-text-muted)' }}>
          <span>agent</span>
          <span data-testid="stat-agent-cost-agent" style={{ color: 'var(--color-text-cell)' }}>{fmtSpend(spend.agentCost, { estimated: spend.estimated })}</span>
          <span>judge</span>
          <span data-testid="stat-agent-cost-judge" style={{ color: 'var(--color-text-cell)' }} title="The judge's spend is the evaluation's own, outside the interactions, so it is not in the figure above">
            {spend.judgeCost != null ? `${fmtSpend(spend.judgeCost, { estimated: spend.judgeEstimated })} · offline` : 'none'}
          </span>
        </span>
        {spendEstimated && (
          <span title={COST_LEGEND} style={{ fontFamily: MONO, fontSize: 11, color: 'var(--color-text-muted)' }}>~ estimated</span>
        )}
      </span>
    )
    : 'no priced runs yet';

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 20 }}>
      {/* Header — embedded in the agent page, that page owns the heading. */}
      <div style={{ display: 'flex', alignItems: 'flex-start', gap: 16, flexWrap: 'wrap' }}>
        {!embedded && (
          <div style={{ flex: 1, minWidth: 260 }}>
            <h1 style={{ margin: 0, fontSize: 24, fontWeight: 700, letterSpacing: '-0.01em', color: 'var(--color-text-primary)' }}>Evaluations</h1>
            <p style={{ margin: '4px 0 0', fontSize: 14, color: 'var(--color-text-secondary)', textWrap: 'pretty' }}>
              Score recorded outputs, or paste a list of user messages to replay through the agent under one or more models. Every run is kept.
            </p>
          </div>
        )}
        <div style={{ marginLeft: 'auto', display: 'flex', alignItems: 'center', gap: 12 }}>
          {(archivedCount > 0 || showArchived) && (
            <Button size="sm" onClick={() => setShowArchived((value) => !value)} testId="show-archived-toggle" title="Archived evaluations keep their runs but leave the list and the tiles">
              {showArchived ? 'Hide archived' : `Show archived (${archivedCount})`}
            </Button>
          )}
          <Button variant="primary" onClick={() => setShowForm(!showForm)} testId="new-evaluation-button">
            {showForm ? 'Cancel' : 'New Evaluation'}
          </Button>
        </div>
      </div>

      {loadError && (
        <div style={{ padding: '10px 12px', borderRadius: 8, fontSize: 13, background: 'var(--color-error-soft)', color: 'var(--color-error-text)' }}>
          Failed to load evaluations: {loadError}
        </div>
      )}

      {showForm && (
        <EvaluationForm
          agents={agents}
          agentId={agentId}
          judgeProvider={judgeProvider}
          judgeProviderError={judgeProviderError}
          modelProviders={modelProviders}
          onCancel={() => setShowForm(false)}
          onCreated={async (evaluation) => {
            setShowForm(false);
            await fetchEvaluations();
            if (evaluation?.id != null) {
              setOpenIds((current) => new Set([...(current || []), evaluation.id]));
              setPath(`/evaluations/${evaluation.id}`);
            }
          }}
        />
      )}

      {/* Stats */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(min(190px, 100%), 1fr))', gap: 16 }}>
        <StatCard label="Evaluations" value={shownEvaluations.length} sub={evaluationsSub} testId="stat-evaluations" />
        <StatCard label="Samples scored" value={samplesScored} sub={scoredSub} testId="stat-samples-scored" />
        <StatCard
          label="Pass rate"
          value={fmtPercent(passRatio)}
          valueColor={passRatio == null ? 'var(--color-text-muted)' : TONE[toneFor(passRatio)].strong}
          sub={passRatio == null
            ? (notCounted || 'no completed runs yet')
            : (
              <span style={{ display: 'flex', flexDirection: 'column', gap: 2 }}>
                <span data-testid="stat-pass-rate-fraction">{`${samplesPassed}/${samplesScored} passed`}</span>
                {leader && (
                  <>
                    {/* The model's name gives way before its rate does. */}
                    <span
                      data-testid="stat-pass-rate-leader"
                      title={`${leader.label} ${fmtPasses(leader.passed, leader.total)}: best of ${leaderboard.length} models by the low end of its pass rate`}
                      style={{ display: 'flex', gap: 6, minWidth: 0, fontFamily: MONO, fontSize: 11, color: 'var(--color-text-muted)', whiteSpace: 'nowrap' }}
                    >
                      <span>best</span>
                      <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', minWidth: 0, color: 'var(--color-text-cell)' }}>{splitModelLabel(leader.label).short}</span>
                      <span style={{ flexShrink: 0 }}>{fmtPercent(leader.ratio)}</span>
                    </span>
                    <button
                      type="button"
                      onClick={() => setShowLeaderboard((value) => !value)}
                      aria-expanded={showLeaderboard}
                      data-testid="stat-pass-rate-leaderboard-toggle"
                      style={{ alignSelf: 'flex-start', background: 'transparent', border: 'none', padding: 0, cursor: 'pointer', fontFamily: MONO, fontSize: 11, color: 'var(--color-text-secondary)' }}
                    >
                      <Glyph kind="chevron" open={showLeaderboard} /> {`${showLeaderboard ? 'hide' : 'compare'} ${leaderboard.length} models`}
                    </button>
                  </>
                )}
              </span>
            )}
          testId="stat-pass-rate"
        />
        <StatCard
          label="To fix"
          value={toFix}
          valueColor={toFix ? 'var(--color-error)' : undefined}
          sub={toFix ? `across ${plural(toFixEvaluations, 'evaluation')}` : 'nothing outstanding'}
          testId="stat-to-fix"
        />
        <StatCard
          label="Cost / interaction"
          value={fmtRate(spend.perInteraction, spend.estimated)}
          valueColor={spend.perInteraction == null ? 'var(--color-text-muted)' : undefined}
          sub={spendSub}
          testId="stat-agent-cost"
        />
      </div>

      {showLeaderboard && <ModelLeaderboard rows={leaderboard} columns={summary.columns} />}

      {/* Evaluations */}
      <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
        {shownEvaluations.map((evaluation, index) => {
          const run = evaluation.latest_run;
          // The badge describes the headline run; a newer run still pending
          // or failed shows beside it, never in its place.
          const headline = headlineRun(evaluation);
          const newer = run && headline && run.id !== headline.id ? run : null;
          const standing = evaluationStanding(evaluation);
          const standingBadge = STANDING_BADGE[standing];
          const archived = standing === 'archived';
          const open = isOpen(evaluation.id);
          const suite = !!evaluation.scenario_suite;
          const fixCount = fixCounts[index];
          // Criteria are only rendered once expanded, so this exposes on the
          // collapsed card whether the evaluation scores from telemetry —
          // otherwise nothing can select one without opening every card.
          const scoresFromTelemetry = (evaluation.criteria || []).some((criterion) => criterionGroup(criterion) === 'telemetry');
          const { runs, runCount } = runsOf(evaluation);
          return (
            <Card
              key={evaluation.id}
              padding={0}
              testId="evaluation-card"
              data-telemetry={scoresFromTelemetry ? 'true' : 'false'}
              data-kind={suite ? 'suite' : 'sampling'}
              data-open={open ? 'true' : 'false'}
              data-standing={standing}
              data-evaluation-id={evaluation.id}
              style={{ overflow: 'hidden', opacity: archived ? 0.75 : 1 }}
            >
              <div
                role="button"
                tabIndex={0}
                aria-expanded={open}
                onClick={() => toggleOpen(evaluation)}
                onKeyDown={(event) => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); toggleOpen(evaluation); } }}
                className="hover:bg-[var(--color-hover)]"
                style={{ display: 'flex', alignItems: 'center', gap: 10, rowGap: 8, padding: '12px 16px', cursor: 'pointer', flexWrap: 'wrap' }}
              >
                <Glyph kind="chevron" open={open} />
                <span
                  style={{ width: 22, height: 22, borderRadius: 6, background: 'var(--color-muted)', display: 'inline-flex', alignItems: 'center', justifyContent: 'center', fontFamily: MONO, fontSize: 11, fontWeight: 700, color: 'var(--color-text-secondary)', flexShrink: 0 }}
                  title={suite ? 'scenario suite' : 'sampling evaluation'}
                >
                  {suite ? '=' : '~'}
                </span>
                <span style={{ fontSize: 15, fontWeight: 700, color: 'var(--color-text-primary)' }}>{evaluation.name}</span>
                {/* What the evaluation is set up to cover; a run's own row says what it scored. */}
                <span style={monoStyle(11)}>{`@${evaluation.agent?.name || 'agent'} · ${runLabel(evaluation)}`}</span>
                <span style={{ marginLeft: 'auto', display: 'flex', alignItems: 'center', gap: 12, rowGap: 6, flexShrink: 0, flexWrap: 'wrap', maxWidth: '100%' }}>
                  <span style={monoStyle(11)}>{timeAgo(run?.completed_at || run?.created_at || evaluation.created_at)}</span>
                  {fixCount > 0 && <span style={monoStyle(11, 'var(--color-error)')}>{`${fixCount} to fix`}</span>}
                  {standingBadge && <Badge tone={standingBadge.tone} size={10} style={{ padding: '1px 6px' }} title={standingBadge.title} testId="evaluation-standing">{standingBadge.text}</Badge>}
                  {newer && <RunBadge run={newer} testId="evaluation-newer-run-badge" />}
                  <RunBadge run={headline || run} testId={suite ? 'suite-pass-badge' : 'evaluation-pass-badge'} />
                  <CopyLinkButton
                    evaluationId={evaluation.id}
                    label="copy link"
                    testId="evaluation-copy-link"
                    title="Copy a link that opens this evaluation, for a teammate in your organization"
                    style={{ padding: '0 4px', fontFamily: MONO, fontSize: 11 }}
                  />
                  <button
                    type="button"
                    onClick={(event) => { event.stopPropagation(); handleArchive(evaluation, !archived); }}
                    disabled={archivingId === evaluation.id}
                    title={archived ? 'Bring this evaluation back into the list and the tiles' : 'Archive: keep its runs, leave it out of the list and the tiles'}
                    data-testid="evaluation-archive-toggle"
                    style={{ background: 'transparent', border: 'none', padding: 0, cursor: archivingId === evaluation.id ? 'not-allowed' : 'pointer', fontFamily: MONO, fontSize: 11, color: 'var(--color-text-muted)', opacity: archivingId === evaluation.id ? 0.5 : 1 }}
                  >
                    {archivingId === evaluation.id ? '…' : archived ? 'unarchive' : 'archive'}
                  </button>
                </span>
              </div>

              {open && (
                <div style={{ borderTop: '1px solid var(--color-border-light)' }}>
                  {suite ? (
                    <ScenarioSuitePanel
                      evaluation={evaluation}
                      modelProviders={modelProviders}
                      onChanged={fetchEvaluations}
                      onDelete={() => handleDelete(evaluation)}
                      deleting={deletingId === evaluation.id}
                      initialRunId={openRun?.evaluationId === evaluation.id ? openRun.runId : null}
                      initialResultId={openRun?.evaluationId === evaluation.id ? openRun.resultId : null}
                      onRunSelected={(runId) => setPath(evaluationLinkPath({ evaluationId: evaluation.id, runId }))}
                    />
                  ) : (
                    <div style={{ padding: 16, display: 'flex', flexDirection: 'column', gap: 12 }} data-testid="sampling-evaluation-panel">
                      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
                        <span style={{ fontSize: 13, color: 'var(--color-text-secondary)' }}>
                          {runs.length ? runsSummary(runs, runCount) : `@${evaluation.agent?.name || 'agent'} · no runs yet`}
                        </span>
                        <Button
                          variant="primary"
                          size="sm"
                          disabled={runningId === evaluation.id}
                          onClick={(event) => { event.stopPropagation(); handleRun(evaluation); }}
                          testId="evaluation-run-button"
                        >
                          {runningId === evaluation.id ? 'Running…' : `Run ${runLabel(evaluation)}`}
                        </Button>
                      </div>
                      <RunsList
                        runs={runs}
                        runCount={runCount}
                        evaluation={evaluation}
                        agentName={evaluation.agent?.name}
                        previousRun={evaluation.previous_run}
                        onOpen={(candidate) => openRunDetail(evaluation, candidate)}
                        testId="evaluation-runs-panel"
                      />
                      <JudgeCalibration evaluation={evaluation} onChanged={fetchEvaluations} />
                      <CriteriaFooter
                        evaluation={evaluation}
                        run={run}
                        spend={runSpend(run)}
                        onDelete={() => handleDelete(evaluation)}
                        deleting={deletingId === evaluation.id}
                      />
                    </div>
                  )}
                </div>
              )}
            </Card>
          );
        })}
      </div>

      {shownEvaluations.length === 0 && !showForm && (
        <Card style={{ textAlign: 'center', padding: '48px 20px' }}>
          <div style={{ fontSize: 16, fontWeight: 600, color: 'var(--color-text-primary)' }}>No evaluations yet</div>
          <p style={{ margin: '8px 0 0', fontSize: 13, color: 'var(--color-text-secondary)', textWrap: 'pretty' }}>
            Create an evaluation to score recorded outputs, or paste scenarios to test new tasks across models. Every run is kept, so scores stay comparable over time.
          </p>
        </Card>
      )}
    </div>
  );
}
