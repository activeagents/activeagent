import React, { useState, useEffect, useCallback, useMemo, useRef } from 'react';
import { dashboardPath, navigateTo } from '../../utils/dashboardPath';
import { reportExports } from '../../utils/reportExport.mjs';
import { Button, Chip, Empty, MicroLabel, MonoLink, MONO } from './primitives';
import { scenarioRowsForRun } from '../../utils/evaluationHistory.mjs';
import {
  DETAILS_KEPT, KEY_COLUMN_MIN_WIDTH, PANEL_GUTTER, STEPS_HEIGHT,
  currentStepKey, groupResultsByKey, groupsOutsideRun, keepDetails, keepSandboxChoice, orderScenarioRows, pollIntervalFor,
  changesText, readDetailChoice, reconcileResults, rerunFailedKeys, resultChanges, runNumber as historyNumber, runRequestBody, runRequestSelection, runSandboxLabel,
  runSandboxOptions, runSpend, runnableKeys, scenarioStep, writeDetailChoice,
} from '../../utils/evaluationRuns.mjs';
import { buildModelOptions, parseModelList } from '../../utils/modelOptions.mjs';
import { MODEL_PROVIDERS } from '../../utils/providerModels';
import { useProviderModels } from '../../hooks/useProviderModels';
import useMeasuredWidth, { useIsoLayoutEffect } from '../../hooks/useMeasuredWidth';
import MultiModelPicker from './MultiModelPicker';
import ReplayRunnerPicker, { savedLocalRunner } from './evaluations/ReplayRunnerPicker';
import SuiteJudgeSettings from './evaluations/SuiteJudgeSettings';
import RunOverview from './evaluations/RunOverview';
import GateTable from './evaluations/GateTable';
import CriteriaFooter from './evaluations/CriteriaFooter';
import JudgeCalibration from './evaluations/JudgeCalibration';
import { scenariosToText } from '../../utils/scenarioSuiteText.mjs';
import {
  ModelsPanel, ScenarioDetail, ScenarioMatrix,
  fixItemsFor, inProgress, isPassed, isSettled, labelForResult, modelColumns, plural,
  runBars, runScenarioCount, runScenarioKeys, runTotalOf, runTotals,
} from './EvaluationRunPanels';

const stripResults = (run) => {
  const { results, comparison, fix_items: fixItems, ...summary } = run;
  return summary;
};

const NO_RERUN = { keys: [], dropped: [] };
const NO_CHANGES = { byKey: {}, improved: 0, regressed: 0, errored: 0 };

const inputStyle = {
  padding: '6px 10px', borderRadius: 8, fontSize: 12, fontFamily: MONO,
  background: 'var(--color-card)', border: '1px solid var(--color-border-strong)', color: 'var(--color-text-primary)',
};

const boxEmptyStyle = { border: '1px solid var(--color-border-light)', borderRadius: 10 };

const sameSet = (a, b) => a.size === b.size && [...a].every((entry) => b.has(entry));

// The browser's storage for the remembered detail level; none in a static
// render, which readDetailChoice reads as unset.
const storage = () => (typeof localStorage !== 'undefined' ? localStorage : null);

const hidden = () => typeof document !== 'undefined' && document.visibilityState === 'hidden';

// `initialRunId` is the run a deep link (/evaluations/:id/runs/:run_id)
// asks for, and `initialResultId` the scenario result one asks for
// (…/runs/:run_id/results/:result_id), whose row opens once the run's
// results land; `onRunSelected` reports the run a click in the list picked, so
// the page can put it in the URL. `modelProviders` are the providers the
// models field suggests models from: those runs have credentials for,
// undefined until known and null when the evaluations list did not say.
export default function ScenarioSuitePanel({
  evaluation, modelProviders, localRunners = [], onChanged, onDelete, deleting = false, initialRunId = null, initialResultId = null, onRunSelected,
}) {
  const evaluationId = evaluation.id;
  const agentName = evaluation.agent?.name || 'Agent';

  // The suite's scenarios and run history land with the first fetch; until
  // then the matrix shows a loading line rather than an empty suite. The
  // show payload already carries the catalog (the index payload does not),
  // so a deep link opens on its rows.
  const [loaded, setLoaded] = useState(false);
  // A host evaluation adapter owns both replay and judging. Only the native
  // runner can hand either operation to the selected local CLI.
  const [localRunnerSupported, setLocalRunnerSupported] = useState(evaluation.local_judge_supported === true);
  // Why the last suite fetch failed, when it did. A suite that could not be
  // loaded is not an empty suite: reporting one as the other hides the
  // failure and invites a paste over scenarios that are still there.
  const [loadError, setLoadError] = useState(null);
  const [scenarios, setScenarios] = useState(evaluation.scenarios || []);
  const [groups, setGroups] = useState(evaluation.scenario_groups || []);
  const [runs, setRuns] = useState(evaluation.latest_run ? [evaluation.latest_run] : []);
  // The suite's total run count when the API reports it (`run_count`); the
  // run list itself is capped at the most recent RUNS_PAGE.
  const [runCount, setRunCount] = useState(null);
  // A deep-linked run starts selected, so the latest run does not show
  // first and give way once the linked one lands.
  const [selectedRunId, setSelectedRunId] = useState(initialRunId ?? evaluation.latest_run?.id ?? null);
  // Fetched runs with their results, by id — at most DETAILS_KEPT of them.
  const [details, setDetails] = useState({});
  // Why a run's results could not be fetched, by run id.
  const [detailErrors, setDetailErrors] = useState({});
  // A deep-linked run older than the fetched page: shown pinned at the top
  // of the rail, never spliced into `runs` (whose neighbours give movement).
  const [linkedRun, setLinkedRun] = useState(null);
  const savedRunnerId = savedLocalRunner(evaluation.compare_models);
  const [modelsInput, setModelsInput] = useState(savedRunnerId ? '' : (evaluation.compare_models || []).join(', '));
  const [runnerChoice, setRunnerId] = useState(savedRunnerId);
  const runnerId = localRunnerSupported ? runnerChoice : '';
  const runProviders = useMemo(
    () => (modelProviders === undefined ? [] : (modelProviders ?? MODEL_PROVIDERS)),
    [modelProviders],
  );
  const catalog = useProviderModels(runProviders);
  const modelOptions = useMemo(() => buildModelOptions(catalog, { providers: runProviders }), [catalog, runProviders]);
  const [runError, setRunError] = useState(null);
  const [isRunning, setIsRunning] = useState(false);
  // "Run against sandbox": the caller's ready checkout sandboxes, and the one
  // chosen ('' runs on the agent's own servers only).
  const [sandboxOptions, setSandboxOptions] = useState([]);
  const [sandboxId, setSandboxId] = useState('');
  const [editing, setEditing] = useState(false);
  const [editText, setEditText] = useState('');
  const [editError, setEditError] = useState(null);
  const [groupFilter, setGroupFilter] = useState(null);
  const [failedOnly, setFailedOnly] = useState(false);
  const [changedOnly, setChangedOnly] = useState(false);
  const [openKey, setOpenKey] = useState(null);
  // Whether the box keeps the running run's cursor in view; off once the
  // person scrolls, clicks or focuses into the box, on again for a new run.
  const [following, setFollowing] = useState(true);
  // Folded groups (by name, '' for the ungrouped), starting with those the
  // first shown run leaves out (a static render and a deep link see them
  // folded); `manualGroups` remembers which the person opened (true) or
  // folded (false) by hand, so the auto-fold leaves them.
  const [collapsedGroups, setCollapsedGroups] = useState(() => {
    const catalog = evaluation.scenarios || [];
    const shown = initialRunId == null || initialRunId === evaluation.latest_run?.id ? evaluation.latest_run || null : null;
    return groupsOutsideRun(catalog, new Set(runScenarioKeys(shown, catalog)));
  });
  const [manualGroups, setManualGroups] = useState(() => new Map());
  // The row detail level the browser remembers (`tools`), or null for the
  // default: one-line steps.
  const [detailChoice, setDetailChoice] = useState(() => readDetailChoice(storage()));
  // Row order: the suite's, or failed groups and rows first.
  const [order, setOrder] = useState('suite');

  const rootRef = useRef(null);
  const boxRef = useRef(null);
  // One request per run id at a time: a second fetch awaits the first.
  const inflight = useRef(new Map());
  // scenarioRowsForRun's row cache: a row keeps its identity across polls
  // while nothing about it changed.
  const rowCache = useRef(new Map());
  const resultsByKeyRef = useRef({});
  const detailsRef = useRef(details);
  const selectedRef = useRef(selectedRunId);
  // The poll's timer, re-armed from inside its own callback.
  const pollTimer = useRef(null);
  const width = useMeasuredWidth(rootRef);

  // --- layout -----------------------------------------------------------

  const detail = detailChoice ?? 'steps';
  const showKey = width === 0 || width - PANEL_GUTTER >= KEY_COLUMN_MIN_WIDTH;

  // --- data -------------------------------------------------------------

  const fetchScenarios = useCallback(async () => {
    const response = await fetch(`/api/evaluations/${evaluationId}/scenarios`);
    if (!response.ok) return;
    const data = await response.json();
    setScenarios(data.scenarios || []);
    setGroups(data.groups || []);
  }, [evaluationId]);

  // The suite with its scenarios and run history (the most recent RUNS_PAGE,
  // newest first, plus `run_count` — the total — when the API reports it).
  // A refused or failed fetch records why rather than leaving the panel to
  // render what it already has as the whole suite — see loadError.
  const fetchSuite = useCallback(async () => {
    try {
      const response = await fetch(`/api/evaluations/${evaluationId}`);
      if (!response.ok) {
        setLoadError(`Could not load this suite (HTTP ${response.status})`);
        return null;
      }
      const data = await response.json();
      const suite = data.evaluation || {};
      setLocalRunnerSupported(suite.local_judge_supported === true);
      setScenarios(suite.scenarios || []);
      setGroups(suite.scenario_groups || []);
      setRuns(suite.runs || []);
      setRunCount(Number.isFinite(suite.run_count) ? suite.run_count : null);
      setLoadError(null);
      return suite;
    } catch (error) {
      // Caught rather than propagated: the callers await this from an effect
      // and from the poll, where a rejection would surface as an unhandled
      // one instead of as the message below.
      setLoadError(`Could not load this suite: ${error.message}`);
      return null;
    } finally {
      setLoaded(true);
    }
  }, [evaluationId]);

  // The details the fetch reconciles against, and the run shown: the state
  // as last rendered, for the effects that read it after an await.
  useIsoLayoutEffect(() => {
    detailsRef.current = details;
    selectedRef.current = selectedRunId;
  });

  // A run with its results. One request per run id is in flight at a time;
  // a refused or failed fetch records why (the box offers a retry) and
  // answers null. A landed run replaces the kept one only when something
  // changed — its results are reconciled by id so unchanged ones keep their
  // objects — and the run's summary in `runs` is refreshed with it, so an
  // unchanged poll re-renders nothing.
  const fetchRunDetail = useCallback((runId) => {
    if (!runId) return Promise.resolve(null);
    if (inflight.current.has(runId)) return inflight.current.get(runId);
    const request = (async () => {
      try {
        const response = await fetch(`/api/evaluations/${evaluationId}/runs/${runId}`);
        if (!response.ok) {
          setDetailErrors((prev) => ({ ...prev, [runId]: `HTTP ${response.status}` }));
          return null;
        }
        const data = await response.json();
        const run = data.run;
        if (!run) {
          setDetailErrors((prev) => ({ ...prev, [runId]: 'no run in the response' }));
          return null;
        }
        setDetailErrors((prev) => {
          if (!(runId in prev)) return prev;
          const { [runId]: _cleared, ...rest } = prev;
          return rest;
        });
        const previous = detailsRef.current[run.id];
        const { results, changed } = reconcileResults(previous?.results, run.results);
        const same = !!previous && !changed && previous.status === run.status && previous.completed_at === run.completed_at
          && JSON.stringify(previous.comparison) === JSON.stringify(run.comparison)
          && (previous.fix_items?.length ?? 0) === (run.fix_items?.length ?? 0);
        if (!same) {
          const summary = stripResults(run);
          setDetails((prev) => ({ ...prev, [run.id]: { ...run, results } }));
          setRuns((prev) => (prev.some((r) => r.id === run.id) ? prev.map((r) => (r.id === run.id ? { ...r, ...summary } : r)) : prev));
          setLinkedRun((prev) => (prev && prev.id === run.id ? { ...prev, ...summary } : prev));
        }
        return run;
      } catch (error) {
        setDetailErrors((prev) => ({ ...prev, [runId]: error.message }));
        return null;
      } finally {
        inflight.current.delete(runId);
      }
    })();
    inflight.current.set(runId, request);
    return request;
  }, [evaluationId]);

  // A deep-linked run outside the fetched page, once its detail has landed:
  // pinned at the top of the rail and selected.
  const adoptLinked = (linked) => {
    setLinkedRun(stripResults(linked));
    setSelectedRunId(linked.id);
    setOpenKey(null);
  };

  useEffect(() => {
    let cancelled = false;
    (async () => {
      const suite = await fetchSuite();
      if (cancelled) return;
      const latestId = suite?.runs?.[0]?.id ?? null;
      const inPage = Boolean(initialRunId && suite?.runs?.some((r) => r.id === initialRunId));
      if (initialRunId && !inPage) {
        // Older than the page: fetched before falling back to the latest,
        // so the latest run does not show first.
        const linked = await fetchRunDetail(initialRunId);
        if (cancelled) return;
        if (linked) {
          adoptLinked(linked);
          return;
        }
      }
      // The run shown so far (the index's latest run) stays shown while the
      // page still lists it — a run started elsewhere since the index was
      // read does not take its place — else the latest is shown. Whichever
      // it is, that is the run fetched: a selection whose detail was never
      // requested would read "loading results…" for good.
      const wanted = inPage ? initialRunId : null;
      const current = selectedRef.current;
      const next = wanted || (current && suite?.runs?.some((r) => r.id === current) ? current : latestId);
      setSelectedRunId(next);
      if (next) fetchRunDetail(next);
    })();
    return () => { cancelled = true; };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [fetchSuite, fetchRunDetail]);

  // A run started elsewhere (the page header, another tab) shows up as a new
  // latest run on the evaluation; pick it up.
  const latestFromParent = evaluation.latest_run?.id ?? null;
  useEffect(() => {
    if (!latestFromParent || runs.some((r) => r.id === latestFromParent)) return;
    fetchSuite();
  }, [latestFromParent, runs, fetchSuite]);

  const selectedRun = details[selectedRunId]
    || runs.find((r) => r.id === selectedRunId)
    || (linkedRun?.id === selectedRunId ? linkedRun : null);
  const latestRun = runs[0] || null;
  // The latest complete run listed after `runId` that replayed at least one
  // of its models: the one its changes are read against. A run that failed
  // or was abandoned mid-way is passed over.
  const runBefore = (runId) => {
    const index = runs.findIndex((r) => r.id === runId);
    if (index < 0) return null;
    const models = new Set(modelColumns(runs[index], [], evaluation));
    return runs.slice(index + 1).find((r) => r.status === 'complete' && modelColumns(r, [], evaluation).some((m) => models.has(m))) || null;
  };

  // A run replays every scenario through the provider, so it finishes in the
  // background; poll the run being viewed (or the latest, when that is the
  // one still going) until it settles. The timer re-arms itself from inside
  // its callback — a poll that found the run still going, failed or was
  // refused touches no state, so an unchanged poll re-renders nothing at
  // all. Nothing is armed while the tab is hidden, and a timer that fires
  // hidden neither fetches nor re-arms: the visibility listener restarts
  // polling, at once, when the tab is back. The wait grows with the polled
  // run's result count, since every poll re-sends every result.
  const pollId = inProgress(selectedRun) ? selectedRun.id : inProgress(latestRun) ? latestRun.id : null;
  useEffect(() => {
    if (!pollId) return undefined;
    let cancelled = false;
    const interval = () => pollIntervalFor(detailsRef.current[pollId]?.results?.length ?? 0);
    const arm = (delay) => {
      clearTimeout(pollTimer.current);
      pollTimer.current = setTimeout(async () => {
        if (cancelled || hidden()) return;
        let latest = null;
        try {
          latest = await fetchRunDetail(pollId);
        } catch (_error) {
          latest = null;
        }
        if (cancelled) return;
        if (latest && !inProgress(latest)) {
          await fetchSuite();
          onChanged?.();
          return;
        }
        arm(interval());
      }, delay);
    };
    const onVisibility = () => {
      if (document.visibilityState === 'visible') arm(0);
    };
    if (!hidden()) arm(interval());
    if (typeof document !== 'undefined') document.addEventListener('visibilitychange', onVisibility);
    return () => {
      cancelled = true;
      clearTimeout(pollTimer.current);
      if (typeof document !== 'undefined') document.removeEventListener('visibilitychange', onVisibility);
    };
  }, [pollId, fetchRunDetail, fetchSuite, onChanged]);

  // The checkout sandboxes a run can replay against. Listing them is a
  // convenience: a dashboard without sandboxes (or one that refuses the
  // listing) just offers none.
  const fetchSandboxes = useCallback(async () => {
    try {
      const response = await fetch('/api/sandboxes?sandbox_type=app_runtime');
      if (!response.ok) return;
      const data = await response.json();
      const options = runSandboxOptions(data.sandboxes);
      setSandboxOptions(options);
      setSandboxId((current) => keepSandboxChoice(current, options));
    } catch (_error) {
      // None offered.
    }
  }, []);
  useEffect(() => { fetchSandboxes(); }, [fetchSandboxes]);

  // --- actions ----------------------------------------------------------

  const runner = localRunners.find(option => option.id === runnerId);
  const selectedModels = runnerId ? [runnerId + '/local'] : parseModelList(modelsInput);

  // Leaving models empty would ask the server for the suite default and
  // silently run its CLI even after the developer chose a provider.
  const needsProviderModel = savedRunnerId && !runnerId && selectedModels.length === 0;
  const runnerError = needsProviderModel ? 'Choose a provider model to override the saved CLI.' :
    (runnerId && !runner?.available ? runner?.reason || 'The selected CLI is unavailable.' : null);

  const startRun = async (selection) => {
    if (runnerError) {
      setRunError(runnerError);
      return;
    }
    setIsRunning(true);
    setRunError(null);
    try {
      const response = await fetch(`/api/evaluations/${evaluationId}/run`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(runRequestBody(selection, selectedModels, sandboxId)),
      });
      const data = await response.json().catch(() => ({}));
      if (!response.ok) {
        // A sandbox that stopped since it was listed: list again, so it is
        // no longer offered.
        if (data.code === 'sandbox_refused') fetchSandboxes();
        throw new Error((data.errors || [data.error]).filter(Boolean).join(', ') || 'Run failed to start');
      }
      const run = data.run;
      setRuns((prev) => [run, ...prev.filter((r) => r.id !== run.id)]);
      setRunCount((count) => (count == null ? null : count + 1));
      setDetails((prev) => ({ ...prev, [run.id]: { ...run, results: [] } }));
      setSelectedRunId(run.id);
      onRunSelected?.(run.id);
      setOpenKey(null);
      setFollowing(true);
      setOrder('suite');
      onChanged?.();
    } catch (error) {
      setRunError(error.message);
    } finally {
      setIsRunning(false);
    }
  };

  // The details worth keeping once `runId` is shown: it, the latest run and
  // the run shown before it — DETAILS_KEPT in all; the rest are fetched
  // again on return, reading as loading meanwhile.
  const keptAround = (runId) => [runId, runBefore(runId)?.id, latestRun?.id, selectedRunId].slice(0, DETAILS_KEPT);

  const selectRun = (runId) => {
    setSelectedRunId(runId);
    setOpenKey(null);
    setDetails((prev) => keepDetails(prev, keptAround(runId)));
    if (!details[runId]) fetchRunDetail(runId);
  };

  const openRun = (candidate) => {
    selectRun(candidate.id);
    onRunSelected?.(candidate.id);
  };

  // A later deep link to another of this suite's runs selects it in place —
  // fetched and pinned first when it is older than the fetched page.
  useEffect(() => {
    if (!initialRunId || initialRunId === selectedRunId) return undefined;
    if (runs.some((r) => r.id === initialRunId) || linkedRun?.id === initialRunId) {
      selectRun(initialRunId);
      return undefined;
    }
    if (!loaded) return undefined;
    let cancelled = false;
    (async () => {
      const linked = await fetchRunDetail(initialRunId);
      if (cancelled || !linked) return;
      setDetails((prev) => keepDetails(prev, keptAround(linked.id)));
      adoptLinked(linked);
    })();
    return () => { cancelled = true; };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [initialRunId]);

  const toggleScenario = async (scenario) => {
    if (!scenario.id) return;
    await fetch(`/api/evaluations/${evaluationId}/scenarios/${scenario.id}`, {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ scenario: { enabled: scenario.enabled === false } }),
    });
    await fetchScenarios();
  };

  const saveScenarios = async () => {
    setEditError(null);
    const response = await fetch(`/api/evaluations/${evaluationId}/scenarios`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ scenarios_text: editText }),
    });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) {
      setEditError((data.errors || [data.error]).filter(Boolean).join(', ') || 'Could not save scenarios');
      return;
    }
    setScenarios(data.scenarios || []);
    setGroups(data.groups || []);
    setEditing(false);
    onChanged?.();
  };

  // --- derivations ------------------------------------------------------

  const run = selectedRun;
  // A run whose results are still being fetched (its summary from the runs
  // page, or its detail evicted): every figure the summary carries is
  // shown, and the rows read as loading rather than as missing.
  const detailLoading = !!run && !Array.isArray(run.results);
  const detailError = run ? detailErrors[run.id] : null;
  const results = useMemo(() => (run?.results || []).filter((r) => r && r.scenario_key), [run]);
  // The model columns keep their array while their labels are the same, so
  // a memoised row keeps its columns across polls.
  const columnsKey = modelColumns(run, results, evaluation).join('\u0000');
  const columns = useMemo(() => (columnsKey ? columnsKey.split('\u0000') : []), [columnsKey]);
  // Results by scenario key, then by column; a key whose results did not
  // change keeps its object from the previous poll.
  const resultsByKey = useMemo(
    () => groupResultsByKey(results, (result) => labelForResult(run, result), resultsByKeyRef.current),
    [results, run],
  );
  useIsoLayoutEffect(() => {
    resultsByKeyRef.current = resultsByKey;
  });
  const runKeys = useMemo(() => new Set(runScenarioKeys(run, scenarios)), [run, scenarios]);

  // Which results passed or failed differently from the run before, once
  // its results are fetched. A run still going is read against it as its
  // results land.
  const comparedRun = inProgress(run) ? runBefore(run.id) : null;
  const comparedResults = comparedRun ? details[comparedRun.id]?.results : null;
  useEffect(() => {
    if (comparedRun && !comparedResults) fetchRunDetail(comparedRun.id);
  }, [comparedRun, comparedResults, fetchRunDetail]);
  const comparedByKey = useMemo(
    () => (comparedResults ? groupResultsByKey(comparedResults, (result) => labelForResult(comparedRun, result)) : null),
    [comparedResults, comparedRun],
  );
  const changes = useMemo(
    () => (comparedByKey && !detailLoading ? resultChanges(resultsByKey, comparedByKey, columns) : NO_CHANGES),
    [comparedByKey, detailLoading, resultsByKey, columns],
  );
  const running = inProgress(run);
  const scenarioCount = runScenarioCount(run, columns, scenarios);
  const totals = runTotals(run, results, columns, scenarios);

  // Whether the selected run covers a scenario at all — a cell outside the
  // run reads "—", and its drill-down offers a replay instead of results.
  const inRun = useCallback(
    (scenario) => runKeys.has(scenario.key) || Boolean(resultsByKey[scenario.key]),
    [runKeys, resultsByKey],
  );

  // Every scenario of the suite stays listed whatever the last run covered,
  // so a group can be filtered, toggled and replayed after a partial run; a
  // result whose scenario has since been removed from the suite still
  // renders from what the result recorded about it.
  const matrixScenarios = useMemo(
    () => scenarioRowsForRun(scenarios, resultsByKey, rowCache.current),
    [scenarios, resultsByKey],
  );

  // Every scenario's step — over the whole suite, not the filtered rows, so
  // the cursor cannot hide behind a filter.
  const stepsByKey = useMemo(() => {
    const steps = {};
    matrixScenarios.forEach((scenario) => {
      const covered = inRun(scenario);
      steps[scenario.key] = detailLoading
        ? (covered ? 'loading' : 'skipped')
        : run ? scenarioStep(resultsByKey[scenario.key], columns, { inRun: covered, running }) : 'none';
    });
    return steps;
  }, [matrixScenarios, inRun, resultsByKey, columns, run, detailLoading, running]);
  const stepOf = useCallback((scenario) => stepsByKey[scenario.key], [stepsByKey]);
  // The step the build is on: the first being replayed, else the first
  // still queued, in suite order.
  const currentKey = useMemo(
    () => (running ? currentStepKey(matrixScenarios.map((scenario) => ({ key: scenario.key, step: stepsByKey[scenario.key] }))) : null),
    [running, matrixScenarios, stepsByKey],
  );

  const failedOn = useCallback((scenario) => columns.some((label) => {
    const result = resultsByKey[scenario.key]?.[label];
    return isSettled(result) && !isPassed(result);
  }), [columns, resultsByKey]);
  const failedScenarioCount = useMemo(() => matrixScenarios.filter(failedOn).length, [matrixScenarios, failedOn]);
  // Failed-first only orders a complete run whose results are in; the
  // stream of a running run stays in run order.
  const orderable = !!run && run.status === 'complete' && !detailLoading;
  const visibleRows = useMemo(() => orderScenarioRows(
    matrixScenarios
      .filter((s) => !groupFilter || (s.group || '') === groupFilter)
      .filter((s) => !failedOnly || failedOn(s))
      .filter((s) => !changedOnly || changes.byKey[s.key]),
    stepOf,
    orderable ? order : 'suite',
  ), [matrixScenarios, groupFilter, failedOnly, failedOn, changedOnly, changes, stepOf, orderable, order]);

  const settledCount = results.filter(isSettled).length;
  const expectedResults = Math.max(results.length, scenarioCount * Math.max(columns.length, 1));
  const verdict = run?.scores?._verdict || null;
  const judgedBy = Object.prototype.hasOwnProperty.call(run?.scores || {}, '_judge_label')
    ? (run.scores._judge_label || 'rules')
    : ((verdict?.judge && verdict.judge !== 'pass rate') ? verdict.judge : (evaluation.judge_model || 'rules'));
  const fixItems = useMemo(() => (run ? fixItemsFor(run, results) : []), [run, results]);
  // The scenarios `re-run failed` posts: those with a settled failure, less
  // the ones since disabled or removed. Nothing until the results are in.
  const rerun = useMemo(() => (detailLoading ? NO_RERUN : rerunFailedKeys(results, scenarios)), [detailLoading, results, scenarios]);
  const criteriaKeys = Object.keys(run?.scores || {}).filter((key) => !key.startsWith('_'));

  const rows = useMemo(() => runs.map((candidate, index) => ({
    run: candidate, number: historyNumber(candidate, index, runs, runCount),
  })), [runs, runCount]);
  const runNumber = rows.find((row) => row.run.id === run?.id)?.number ?? run?.number ?? null;
  const comparedNumber = rows.find((row) => row.run.id === comparedRun?.id)?.number ?? null;
  const headerBars = run ? runBars(run, results, evaluation, scenarios) : [];
  const latestNumber = runTotalOf(runs, runCount);
  const runningElsewhere = inProgress(latestRun) && latestRun.id !== run?.id ? latestRun : null;

  // Until the suite has loaded, the counts the index already knows stand in
  // for the scenario list — unless the catalog came with the evaluation.
  const catalogKnown = loaded || scenarios.length > 0;
  const scenarioTotal = catalogKnown ? scenarios.length : (evaluation.scenario_count ?? 0);
  const enabledCount = catalogKnown
    ? scenarios.filter((s) => s.enabled !== false && (!groupFilter || (s.group || '') === groupFilter)).length
    : scenarioTotal;
  const runLabel = `Run ${plural(enabledCount, 'scenario')}${selectedModels.length ? ` × ${plural(selectedModels.length, 'model')}` : ''}`;

  const summary = `@${agentName} · ${plural(scenarioTotal, 'scenario')}${groups.length ? ` in ${plural(groups.length, 'group')}` : ''}`
    + ` · ${loadError ? 'not loaded' : !loaded ? 'loading…' : runs.length ? plural(latestNumber, 'run') : 'no runs yet'}`;

  const reportPath = run && run.status === 'complete' ? `/evaluations/${evaluationId}/runs/${run.id}/report` : null;
  // The run's Markdown report, which the copy buttons read their pieces from.
  const markdownUrl = reportPath ? dashboardPath(reportExports(reportPath).markdown) : null;

  const visibleGroups = [...new Set([...groups, ...matrixScenarios.map((s) => s.group).filter(Boolean)])];
  const groupChips = [{ label: `All ${matrixScenarios.length || scenarioTotal}`, value: null }]
    .concat(visibleGroups.map((group) => ({ label: catalogKnown ? `${group} ${matrixScenarios.filter((s) => s.group === group).length}` : group, value: group })));
  // The groups the box draws a row for, '' being the ungrouped scenarios
  // among grouped ones.
  const foldableGroups = useMemo(() => {
    const names = [...new Set(matrixScenarios.map((s) => s.group || ''))];
    return names.some(Boolean) ? names : [];
  }, [matrixScenarios]);
  const anyGroupOpen = foldableGroups.some((name) => !collapsedGroups.has(name));

  const suiteEmpty = matrixScenarios.length === 0;

  const emptyLabel = changedOnly ? '[ ] nothing changed in this group' : failedOnly ? '[+] nothing failed in this group' : '[ ] no scenarios';

  // --- the box's state --------------------------------------------------

  // Every new run starts followed, in suite order, with nothing open and
  // no folds of the person's.
  useEffect(() => {
    setFollowing(true);
    setManualGroups(new Map());
    setOrder('suite');
    setOpenKey(null);
  }, [run?.id]);

  // The groups a run leaves out start folded; read again once the catalog
  // lands, since the index payload carries no scenarios to read it from.
  useEffect(() => {
    setCollapsedGroups(groupsOutsideRun(scenarios, runKeys));
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [run?.id, loaded]);

  // While a run goes and the box follows it, a group whose steps all passed
  // folds itself and the group holding the cursor opens — except groups the
  // person folded or opened by hand. Built on the folds as they stand (the
  // reset above lands in the same commit when the run changed), and left
  // for the next poll when the run has just changed, so a run's own folds
  // never carry a previous run's.
  const foldedFor = useRef(run?.id ?? null);
  useEffect(() => {
    if (foldedFor.current !== (run?.id ?? null)) {
      foldedFor.current = run?.id ?? null;
      return;
    }
    if (!running || !following) return;
    setCollapsedGroups((prev) => {
      const next = new Set(prev);
      foldableGroups.forEach((name) => {
        if (manualGroups.has(name)) return;
        const members = matrixScenarios.filter((s) => (s.group || '') === name && inRun(s));
        if (!members.length) return;
        if (members.every((s) => stepsByKey[s.key] === 'passed')) next.add(name);
        if (members.some((s) => s.key === currentKey)) next.delete(name);
      });
      return sameSet(next, prev) ? prev : next;
    });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [run?.id, currentKey, settledCount, following, running]);

  const onToggleGroup = (name) => {
    const nowOpen = collapsedGroups.has(name);
    setCollapsedGroups((prev) => {
      const next = new Set(prev);
      if (nowOpen) next.delete(name);
      else next.add(name);
      return next;
    });
    setManualGroups((prev) => new Map(prev).set(name, nowOpen));
  };
  const setAllGroups = (open) => {
    setCollapsedGroups(new Set(open ? [] : foldableGroups));
    setManualGroups(new Map(foldableGroups.map((name) => [name, open])));
  };

  const chooseDetail = (next) => {
    setDetailChoice(next);
    writeDetailChoice(storage(), next);
  };

  const toggleRow = useCallback((key) => {
    setOpenKey((open) => (open === key ? null : key));
    setFollowing(false);
  }, []);
  const stopFollowing = useCallback(() => setFollowing(false), []);

  const retryDetail = () => {
    if (!run) return;
    setDetailErrors((prev) => {
      const { [run.id]: _cleared, ...rest } = prev;
      return rest;
    });
    fetchRunDetail(run.id);
  };

  // --- render -----------------------------------------------------------

  const box = suiteEmpty && loadError ? (
    // The banner above carries the reason; this slot only has to stop
    // short of calling a suite that never loaded an empty one.
    <Empty style={boxEmptyStyle}>[!] suite not loaded</Empty>
  ) : suiteEmpty && !loaded ? (
    <Empty style={boxEmptyStyle}>loading…</Empty>
  ) : suiteEmpty ? (
    <Empty style={boxEmptyStyle}>No scenarios yet — paste some with “Edit scenarios”.</Empty>
  ) : selectedRunId != null && !run ? (
    // A deep-linked run older than the fetched page, still being resolved:
    // not the catalog as "not run yet", and not the latest run first.
    <Empty style={boxEmptyStyle}>loading…</Empty>
  ) : detailError && !Array.isArray(run.results) ? (
    <Empty style={boxEmptyStyle}>
      {`[!] results not loaded (${detailError}) · `}
      <MonoLink onClick={retryDetail} title="Fetch this run's results again" testId="suite-detail-retry">retry</MonoLink>
    </Empty>
  ) : (
    <ScenarioMatrix
      rows={visibleRows}
      columns={run ? columns : []}
      run={run}
      resultsByKey={resultsByKey}
      changesByKey={changes.byKey}
      comparedNumber={comparedNumber}
      runKeys={runKeys}
      running={running}
      loading={detailLoading}
      stepsByKey={stepsByKey}
      currentKey={currentKey}
      bars={headerBars}
      detail={detail}
      showKey={showKey}
      collapsedGroups={collapsedGroups}
      onToggleGroup={onToggleGroup}
      openKey={openKey}
      onToggleRow={toggleRow}
      following={following}
      onStopFollowing={stopFollowing}
      emptyLabel={emptyLabel}
      maxHeight={STEPS_HEIGHT}
      boxRef={boxRef}
      renderDetail={(scenario) => (
        <ScenarioDetail
          scenario={scenario}
          run={run}
          columns={run ? columns : []}
          resultsByKey={resultsByKey}
          running={running}
          inRun={inRun(scenario)}
          canMutate={!scenario.orphan}
          onRerun={(s) => startRun({ keys: [s.key] })}
          onToggleEnabled={toggleScenario}
          markdownUrl={markdownUrl}
          evaluationId={evaluationId}
          linkedResultId={run && run.id === initialRunId ? initialResultId : null}
        />
      )}
    />
  );

  return (
    <div
      ref={rootRef}
      style={{ padding: 16, display: 'flex', flexDirection: 'column', gap: 16 }}
      data-testid="scenario-suite-panel"
    >
      {!initialResultId && <div style={{ display: 'flex', alignItems: 'center', gap: 10, flexWrap: 'wrap' }}>
        <span style={{ fontSize: 13, color: 'var(--color-text-secondary)' }}>{summary}</span>
        <span style={{ marginLeft: 'auto', minWidth: 0, maxWidth: '100%', display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
          <Button size="sm" onClick={() => { setEditText(scenariosToText(scenarios)); setEditError(null); setEditing(!editing); }}>
            {editing ? 'Cancel' : 'Edit scenarios'}
          </Button>
          <ReplayRunnerPicker runners={localRunnerSupported ? localRunners : []} value={runnerId} onChange={setRunnerId} onRefresh={onChanged}>
            <MultiModelPicker
              value={modelsInput}
              onChange={setModelsInput}
              models={modelOptions}
              inputLabel="Models to run"
              placeholder={needsProviderModel ? 'Choose a provider model' : 'models, e.g. gpt-5-mini, ollama/qwen3:8b'}
              title={savedRunnerId ? 'Choose a provider model to override the saved CLI.' : "Blank runs the suite's saved models, or the agent's own model when it has none. Prefix a typed name with its provider (ollama/llama3.2) when the name alone is ambiguous."}
              style={{ ...inputStyle, minWidth: 'min(250px, 100%)', maxWidth: 'min(420px, 100%)' }}
              testId="suite-models-picker"
            />
          </ReplayRunnerPicker>
          {localRunners.length > 0 && localRunnerSupported && <SuiteJudgeSettings
            key={evaluation.judge_model || 'default'} evaluation={evaluation} runners={localRunners}
            models={modelOptions} onChanged={onChanged} />}
          {sandboxOptions.length > 0 && (
            <select
              value={sandboxId}
              onChange={(e) => setSandboxId(e.target.value)}
              style={{ ...inputStyle, maxWidth: 260 }}
              aria-label="Run against sandbox"
              title="Replays also reach this checkout sandbox's app runtime, as if the agent listed it in its MCP servers. The agent is not changed."
              data-testid="suite-run-sandbox"
            >
              <option value="">Run against: agent's own tools</option>
              {sandboxOptions.map((option) => (
                <option key={option.value} value={option.value}>{`Run against sandbox ${option.label}`}</option>
              ))}
            </select>
          )}
          <Button
            variant="primary"
            size="sm"
            disabled={isRunning || !loaded || enabledCount === 0 || Boolean(runnerError)}
            onClick={() => startRun(groupFilter ? { group: groupFilter } : {})}
            testId="suite-run-button"
          >
            {isRunning ? 'Starting…' : runLabel}
          </Button>
        </span>
      </div>}

      {!initialResultId && runningElsewhere && <MonoLink onClick={() => openRun(runningElsewhere)}>Watch the run in progress</MonoLink>}
      {run && detailError && !run.results && <div role="alert">Could not load the results ({detailError}). <MonoLink onClick={retryDetail}>Retry</MonoLink></div>}
      {(loadError || runError) && (
        <div style={{ fontSize: 13, color: 'var(--color-error-text)', background: 'var(--color-error-soft)', borderRadius: 8, padding: '8px 12px' }}>
          {loadError || runError}
        </div>
      )}

      {!initialResultId && editing && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
          <textarea
            value={editText}
            onChange={(e) => setEditText(e.target.value)}
            rows={Math.min(Math.max(scenarios.length + 4, 6), 24)}
            style={{ ...inputStyle, width: '100%', boxSizing: 'border-box', lineHeight: '18px' }}
          />
          <div style={{ display: 'flex', alignItems: 'center', gap: 12, fontSize: 12, color: 'var(--color-text-muted)', flexWrap: 'wrap' }}>
            <span style={{ flex: 1, minWidth: 240 }}>
              One message per line. <code style={{ fontFamily: MONO }}># Heading</code> starts a group; <code style={{ fontFamily: MONO }}>| tools: a, b</code>, <code style={{ fontFamily: MONO }}>| not_tools: c</code>, <code style={{ fontFamily: MONO }}>| contains: x</code>, <code style={{ fontFamily: MONO }}>| not_contains: y</code>, <code style={{ fontFamily: MONO }}>{'| tool_arguments: {"a":{"id":5}}'}</code> set expectations. Keep a scenario's <code style={{ fontFamily: MONO }}>key</code> to keep its history.
            </span>
            <Button variant="primary" size="sm" onClick={saveScenarios}>Save scenarios</Button>
          </div>
          {editError && <div style={{ fontSize: 13, color: 'var(--color-error-text)' }}>{editError}</div>}
        </div>
      )}

      {/* The shown run: which, how it moved, what it passed and cost, how
          far it is while it goes. */}
      {run && !running && visibleGroups.length > 0 && !initialResultId && (
        <label style={{ fontSize: 13 }}>Scenario group{' '}
          <select value={groupFilter || ''} onChange={(event) => setGroupFilter(event.target.value || null)}>
            <option value="">All groups</option>
            {visibleGroups.map((name) => <option key={name}>{name}</option>)}
          </select>
        </label>
      )}
      {run && (
        <RunOverview
          key={run.id}
          linked={run.id === initialRunId && !initialResultId}
          evaluation={evaluation}
          run={run}
          runNumber={runNumber}
          runs={rows}
          runCount={runCount}
          agentName={agentName}
          columns={columns}
          bars={headerBars}
          totals={totals}
          settledCount={settledCount}
          expectedResults={expectedResults}
          running={running}
          loading={detailLoading}
          scenarios={matrixScenarios.filter(inRun)}
          group={groupFilter}
          onGroupChange={setGroupFilter}
          resultsByKey={resultsByKey}
          results={results}
          fixItems={fixItems}
          judgedBy={judgedBy}
          spend={runSpend(run)}
          sandboxLabel={runSandboxLabel(run)}
          reportPath={reportPath}
          markdownUrl={markdownUrl}
          rerun={rerun}
          evaluationId={evaluationId}
          labelFor={(result) => labelForResult(run, result)}
          onOpenRun={openRun}
          onRerunFailed={() => startRun({ keys: rerun.keys })}
          onRunAgain={() => startRun(runRequestSelection(run, scenarios))}
          linkedResultId={run.id === initialRunId ? initialResultId : null}
          onRerunKeys={(keys) => startRun({ keys })}
          onToggleEnabled={toggleScenario}
          runnableFor={(keys) => runnableKeys(keys, scenarios)}
          onSelectResult={(resultId) => navigateTo(`/evaluations/${evaluationId}/runs/${run.id}/results/${resultId}`)}
          onBackToRun={() => navigateTo(`/evaluations/${evaluationId}/runs/${run.id}`)}
        />
      )}

      {/* Scenarios — the shown run's results, step by step, in a box that
          scrolls on its own and follows a run that is still going, beside
          the suite's runs. */}
      {(!run || (running && !initialResultId)) && (
      <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
          <MicroLabel style={{ marginRight: 4 }}>Scenarios</MicroLabel>
          {groupChips.map((chip) => (
            <Chip key={chip.label} selected={groupFilter === chip.value} onClick={() => setGroupFilter(chip.value)}>{chip.label}</Chip>
          ))}
          <span style={{ marginLeft: 'auto', display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
            <Chip
              square
              mono
              selected={detail === 'tools'}
              onClick={() => chooseDetail(detail === 'tools' ? 'steps' : 'tools')}
              style={{ background: 'transparent' }}
              title="Show the tools each replay called and what each cell cost"
              testId="suite-detail-toggle"
            >
              {detail === 'tools' ? '[x] tools' : '[ ] tools'}
            </Chip>
            <Chip
              square
              mono
              selected={failedOnly}
              onClick={() => setFailedOnly(!failedOnly)}
              style={{ background: 'transparent' }}
              title="Hide scenarios that passed on every model"
              testId="suite-failed-only"
            >
              {`${failedOnly ? '[x]' : '[ ]'} failed only${!detailLoading && failedScenarioCount ? ` · ${failedScenarioCount}` : ''}`}
            </Chip>
            {comparedByKey && (
              <Chip
                square
                mono
                selected={changedOnly}
                onClick={() => setChangedOnly(!changedOnly)}
                style={{ background: 'transparent' }}
                title={`Show only scenarios that passed or failed differently from run #${comparedNumber}: ▲ now passes, ▼ now fails, ○ errored this time`}
                testId="suite-changed-only"
              >
                {`${changedOnly ? '[x]' : '[ ]'} changed vs #${comparedNumber}${changesText(changes)}`}
              </Chip>
            )}
            {run && run.status !== 'failed' && (
              orderable ? (
                <Chip
                  square
                  mono
                  selected={order === 'failed-first'}
                  onClick={() => setOrder(order === 'failed-first' ? 'suite' : 'failed-first')}
                  style={{ background: 'transparent' }}
                  title="Groups with the most failures first, and failed scenarios first within each"
                  testId="suite-order-toggle"
                >
                  {order === 'failed-first' ? '[x] failed first' : '[ ] failed first'}
                </Chip>
              ) : (
                <Chip square mono disabled style={{ background: 'transparent' }} title="applies once the run completes" testId="suite-order-toggle">
                  [ ] failed first
                </Chip>
              )
            )}
            {running && (
              <Chip
                square
                mono
                selected={following}
                onClick={() => setFollowing((value) => !value)}
                style={{ background: 'transparent' }}
                title="Keep the step being replayed in view as the run goes"
                testId="suite-follow"
              >
                {following ? '[x] follow' : '[ ] follow'}
              </Chip>
            )}
            {foldableGroups.length > 1 && (
              anyGroupOpen
                ? <MonoLink onClick={() => setAllGroups(false)} title="Fold every group" testId="suite-collapse-all">collapse all</MonoLink>
                : <MonoLink onClick={() => setAllGroups(true)} title="Unfold every group" testId="suite-collapse-all">expand all</MonoLink>
            )}
          </span>
        </div>

        {box}
      </div>
      )}

      {run?.status === 'complete' && !initialResultId && (
        <details>
          <summary style={{ cursor: 'pointer' }}>Model and judge diagnostics</summary>
          <GateTable run={run} />
          <ModelsPanel run={run} columns={columns} results={results} scenarioCount={scenarioCount} judgedBy={judgedBy} verdict={verdict} evaluation={evaluation} onJudgeChanged={onChanged} markdownUrl={markdownUrl} />
        </details>
      )}

      <JudgeCalibration evaluation={evaluation} onChanged={onChanged} />

      {/* Footer. The run's total closes its spend line: the suite has no
          SpendStrip to carry it. */}
      {!initialResultId && <CriteriaFooter
        evaluation={evaluation}
        run={run}
        keys={criteriaKeys.length ? criteriaKeys : null}
        spend={runSpend(run)}
        spendTotal
        onDelete={onDelete}
        deleting={deleting}
        deleteLabel="Delete suite"
      />}
    </div>
  );
}
