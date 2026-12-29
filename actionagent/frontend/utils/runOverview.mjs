import { fmtScore, fmtSpend } from './evalFormat.mjs';
import { PASS_THRESHOLD, plural } from './evaluationRuns.mjs';

// lib/active_agent/evals/overview.rb is the Ruby copy of these rules, which
// the HTML and Markdown reports lead with. Both are held to one fixture,
// test/fixtures/run-overview-words.json, so a wording changed here needs
// the same change there, and the fixture.

// One observation per completed model trial. Include failed attempts and
// actual zero-cost trials. A judge call is evaluation overhead.
export function answerStats(results) {
  const settled = results.filter((r) => ['passed', 'failed', 'errored'].includes(r.status));
  const priced = settled.filter((r) => r.cost != null && r.cost !== '' && Number.isFinite(Number(r.cost)));
  return {
    total: settled.length, passed: settled.filter((r) => r.status === 'passed').length,
    priced: priced.length,
    average: priced.length ? priced.reduce((sum, r) => sum + Number(r.cost), 0) / priced.length : null,
    estimated: priced.some((r) => r.cost_source === 'estimated'),
  };
}

export function averageAnswerCost(stats) {
  if (!stats.total) return '—';
  if (!stats.priced) return 'Price unavailable';
  const coverage = stats.priced < stats.total ? ` (${stats.priced}/${stats.total} priced)` : '';
  return fmtSpend(stats.average, { estimated: stats.estimated }) + coverage;
}

// A fault as a finding's headline: what happened, in a sentence a person
// who has never seen the fault taxonomy can read.
export const FAULT_TITLES = {
  run_error: 'The replay hit an error before the agent answered',
  tool_error: 'A tool returned an error',
  forbidden_tool_called: 'The agent used a tool it should not have',
  missing_capability: 'The agent has no way to do what was asked',
  expected_tool_not_called: 'The agent skipped a tool it was expected to use',
  tool_arguments_mismatch: 'The agent called a tool with the wrong arguments',
  ungrounded_answer: 'The agent answered without checking',
  forbidden_content: 'The answer said something it should not',
  missing_content: 'The answer left out something it needed to say',
  low_quality: 'The answer was not good enough',
  judge_unavailable: 'The judge could not score the answer',
};

// The same fault as a verdict pill: two or three words.
export const FAULT_PILLS = {
  run_error: 'error',
  tool_error: 'tool error',
  forbidden_tool_called: 'forbidden tool',
  missing_capability: 'could not do it',
  expected_tool_not_called: 'skipped a tool',
  tool_arguments_mismatch: 'wrong arguments',
  ungrounded_answer: 'did not check',
  forbidden_content: 'said too much',
  missing_content: 'left something out',
  low_quality: 'low quality',
  judge_unavailable: 'not judged',
};

const spaced = (fault) => String(fault || '').replace(/_/g, ' ');
const sentenceCase = (text) => (text ? text.charAt(0).toUpperCase() + text.slice(1) : text);

export const faultTitle = (fault) => FAULT_TITLES[fault] || sentenceCase(spaced(fault)) || 'Something went wrong';

const list = (value) => (Array.isArray(value) ? value : value == null || value === '' ? [] : [value]).map(String);

// `a`, `a or b`, `a, b or c`.
export const joinWords = (words = [], conjunction = 'or') => {
  if (words.length <= 1) return words.join('');
  return `${words.slice(0, -1).join(', ')} ${conjunction} ${words[words.length - 1]}`;
};

// What a pass needs, as the parts of a sentence: [{ text }, { code }, …],
// so the view can set tool names and quoted text in mono. A scenario with
// no expectations of its own passes on its score alone.
export const passNeeds = (scenario, { threshold = PASS_THRESHOLD } = {}) => {
  const expectations = scenario?.expectations || {};
  const tools = list(expectations.tools);
  const contains = list(expectations.contains);
  const notContains = list(expectations.not_contains);
  // The tools a tool_arguments expectation names.
  const toolArguments = expectations.tool_arguments;
  const withArguments = toolArguments && typeof toolArguments === 'object' && !Array.isArray(toolArguments) ? Object.keys(toolArguments) : [];
  const clauses = [
    { lead: 'a call to', values: tools, conjunction: 'or' },
    { lead: 'the expected arguments to', values: withArguments, conjunction: 'and' },
    { lead: 'no call to', values: list(expectations.not_tools), conjunction: 'or' },
    { lead: 'a reply that mentions', values: contains, conjunction: 'and' },
    { lead: 'no mention of', values: notContains, conjunction: 'or' },
  ].filter((clause) => clause.values.length);
  if (!clauses.length) return [{ text: `A reply that scores ${fmtScore(threshold)} or more` }];
  const parts = [];
  clauses.forEach((clause, at) => {
    const last = at === clauses.length - 1;
    const lead = at === 0 ? sentenceCase(clause.lead) : `${clauses.length > 2 ? ',' : ''}${last ? ' and' : ''} ${clause.lead}`;
    parts.push({ text: `${lead} ` });
    clause.values.forEach((value, index) => {
      if (index > 0) parts.push({ text: index === clause.values.length - 1 ? ` ${clause.conjunction} ` : ', ' });
      parts.push({ code: value });
    });
  });
  return parts;
};

export const passNeedsText = (scenario, options) => passNeeds(scenario, options).map((part) => part.code ?? part.text).join('');

// One result as a verdict pill: { tone, text, title }. Null result (the run
// did not cover this scenario on this model) reads as a dash.
export const verdictPill = (result, { running = false } = {}) => {
  if (!result || result.status === 'pending') {
    return running
      ? { tone: 'muted', text: 'waiting', title: 'This replay has not finished yet' }
      : { tone: 'muted', text: '—', title: 'Not part of this run' };
  }
  const score = result.score == null ? '' : ` ${fmtScore(result.score)}`;
  if (result.status === 'passed') return { tone: 'success', text: `pass${score}`, title: 'Passed' };
  const fault = result.fault || (result.status === 'errored' ? 'run_error' : null);
  const label = FAULT_PILLS[fault] || spaced(fault) || 'failed';
  // A score only helps where the score is the reason.
  const scored = fault === 'low_quality' || !fault;
  return { tone: fault === 'run_error' || fault === 'judge_unavailable' ? 'warning' : 'error', text: `${label}${scored ? score : ''}`, title: faultTitle(fault) };
};

const modelsPhrase = (models = [], columns = []) => {
  const unique = [...new Set(models)];
  if (columns.length <= 1 || unique.length === 0) return null;
  if (unique.length >= columns.length) return columns.length === 2 ? 'both models' : 'every model';
  return joinWords(unique.map((label) => String(label).split('/').pop()), 'and');
};

// The run's findings, from its fix items: one per fault, the most frequent
// first, each with what happened (the first matching result's diagnosis),
// the fix, and where it showed up.
export const findings = (fixItems = [], results = [], columns = [], labelFor = (result) => result?.model) => (
  (Array.isArray(fixItems) ? fixItems : [])
    .map((item, index) => {
      const instruction = item.kind === 'instruction';
      const keys = item.scenario_keys || [];
      const sample = results.find((result) => result?.fault === item.fault && keys.includes(result.scenario_key));
      const models = item.models?.length
        ? item.models
        : results.filter((result) => result?.fault === item.fault && keys.includes(result.scenario_key)).map(labelFor);
      const scope = [plural(keys.length, 'scenario'), modelsPhrase(models, columns)].filter(Boolean).join(' · ');
      return {
        id: `${item.fault}-${index}`,
        item,
        tone: instruction ? 'info' : 'error',
        title: instruction ? 'The judge suggests changing the instructions' : faultTitle(item.fault),
        happened: instruction ? (item.quote ? `“${item.quote}”` : null) : (sample?.diagnosis?.summary || null),
        fix: item.recommendation || null,
        count: item.count || keys.length,
        scope,
        scenarioKeys: keys,
      };
    })
    .sort((a, b) => (b.count || 0) - (a.count || 0))
);

// Count every scored replay, including repeated trials and all models.
export const overviewHeadline = ({ run, bars = [], totals = null, settled = 0, expected = 0 } = {}) => {
  if (!run) return 'No runs yet';
  if (run.status === 'failed') return 'This run stopped before it finished';
  if (run.status !== 'complete') return expected ? `Running — ${settled} of ${expected} replays in` : 'Running…';
  const { passed, total } = totals || bars.reduce((sum, bar) => ({
    passed: sum.passed + (bar.passed || 0), total: sum.total + (bar.total || 0),
  }), { passed: 0, total: 0 });
  if (!total) return 'Nothing was scored';
  return `${passed} of ${plural(total, 'replay')} passed (${Math.round(passed * 100 / total)}%)`;
};

// The paragraph under the headline: what ran, how long it took, what it
// cost, and how it moved against the run before.
export const overviewLede = ({
  run, runNumber = null, agentName = null, scenarioCount = 0, modelCount = 0, judgedBy = 'rules', duration = null, cost = null,
  delta = null, sandbox = null,
} = {}) => {
  if (!run) return '';
  const subject = runNumber != null ? `Run #${runNumber}` : 'This run';
  const verb = run.status === 'complete' ? 'replayed' : run.status === 'failed' ? 'was asked to replay' : 'is replaying';
  const against = modelCount > 1 ? ` against ${plural(modelCount, 'model')}` : '';
  const judge = judgedBy === 'rules' ? "scored by each scenario's own rules" : `judged by ${judgedBy}`;
  const sentences = [`${subject} ${verb} ${plural(scenarioCount, 'scenario')}${agentName ? ` through @${agentName}` : ''}${against}${sandbox ? `, with ${sandbox}` : ''}, ${judge}.`];
  if (run.status === 'complete') {
    const facts = [duration && `took ${duration}`, cost && `cost ${cost}`].filter(Boolean);
    if (facts.length) sentences.push(`It ${facts.join(' and ')}.`);
    if (delta?.text && delta.text !== 'first run') sentences.push(`${sentenceCase(delta.text)}.`);
  }
  return sentences.join(' ');
};
