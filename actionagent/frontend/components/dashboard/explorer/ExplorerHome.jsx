import React, { useEffect, useState } from 'react';
import AgentAvatar from '../../AgentAvatar';
import { Badge, Button, Card, MicroLabel } from '../primitives';
import ExplorerStart from '../projects/ExplorerStart';
import ExplorationReview from '../explorations/ExplorationReview';
import SessionReplayView from '../SessionReplayView';
import { navigateTo } from '../../../utils/dashboardPath';
import { sessionReplayPath } from '../../../utils/dashboardRoutes.mjs';
import { isExplorationActive, VERDICTS } from '../../../utils/explorations.mjs';

export function ExplorerNav({ view, onNavigate, pending }) {
  return (
    <>
      <div className="aa-explore-brand"><AgentAvatar size={30} />ActiveAgents</div>
      <nav aria-label="Dashboard" className="aa-explore-nav">
        {[['explore', 'Explore'], ['list', 'Agents'], ['interactions', 'Runs']].map(([key, label]) => (
          <button key={key} aria-current={view === key ? 'page' : undefined} onClick={() => onNavigate(key)}>
            {label}{key === 'interactions' && pending && <Badge tone="warning" title="Waiting for input">{pending}</Badge>}
          </button>
        ))}
      </nav>
    </>
  );
}

// Each project has its own keyed list. Don't carry responses or drafts over
// when the user switches projects during a request.
function Collection({ path, name, children }) {
  const [items, setItems] = useState(null);
  const [failed, setFailed] = useState(false);
  const [retry, setRetry] = useState(0);
  useEffect(() => {
    const controller = new AbortController();
    fetch(path, { signal: controller.signal }).then(async (response) => {
      if (!response.ok) throw new Error();
      const data = await response.json();
      if (!Array.isArray(data[name])) throw new Error();
      if (!controller.signal.aborted) setItems(data[name]);
    }).catch(() => { if (!controller.signal.aborted) setFailed(true); });
    return () => controller.abort();
  }, [path, name, retry]);

  if (failed) return (
    <Card>
      Could not load {name}.{' '}
      <Button onClick={() => { setFailed(false); setRetry(retry + 1); }}>Retry</Button>
    </Card>
  );
  if (!items) return <p role="status">Loading {name}…</p>;
  return children(items, setItems);
}

function Question({ agent, onNavigate, assistantEnabled, executionEnabled }) {
  const [question, setQuestion] = useState('');
  if (!executionEnabled || (!agent && !assistantEnabled)) return null;

  const draft = question.trim();
  return (
    <form className="aa-explore-question" onSubmit={(event) => {
      event.preventDefault();
      if (draft) onNavigate(agent ? 'runner' : 'assistant', agent, draft);
    }}>
      <input aria-label="Question" value={question} onChange={(event) => setQuestion(event.target.value)}
        placeholder={agent ? `Ask ${agent.name} a question…` : 'Ask ActiveAgents a question…'} />
      <Button type="submit" variant="primary" disabled={!draft}>{agent ? 'Ask agent' : 'Ask ActiveAgents'}</Button>
      {agent && assistantEnabled && (
        <Button onClick={() => onNavigate('assistant', null, draft)}>Ask ActiveAgents</Button>
      )}
    </form>
  );
}

function Evidence({ tab, exploration, candidate, onNavigate }) {
  const replay = tab === 'Replay';
  const kind = replay ? 'recording' : 'run';
  const id = replay ? candidate.provenance?.recording_id || exploration.session_recording_id : exploration.agent_run_id;
  const path = sessionReplayPath(kind, id);
  const steps = candidate.provenance?.steps || [];
  return (
    <section className="aa-explore-evidence">
      <div className="aa-explore-row">
        <MicroLabel>{replay ? 'Browser replay' : `Explorer run${path ? ' #' + id : ''}`}</MicroLabel>
        {path
          ? <Button size="sm" variant="ghost" onClick={() => navigateTo(path)}>Full replay ↗</Button>
          : <Button size="sm" variant="ghost" onClick={() => onNavigate(replay ? 'sessions' : 'traces')}>{replay ? 'All sessions' : 'All traces'} ↗</Button>}
      </div>
      {path
        ? <SessionReplayView key={path} kind={kind} id={id} preview={replay ? 'browser' : 'trace'} offsetMs={candidate.provenance?.range?.from_ms} />
        : <p>{replay ? 'No browser recording was attached to this finding.' : 'This exploration has no linked run.'}</p>}
      {steps.length > 0 && <ol>{steps.map((step, i) => <li key={i}>{step}</li>)}</ol>}
    </section>
  );
}

function Finding({ candidate, agent, onNavigate, onReview, assistantEnabled, executionEnabled }) {
  const verdict = VERDICTS[candidate.verdict] || VERDICTS.unverified;
  const tools = candidate.expectations?.tools || [];
  const missing = candidate.missing_tools || [];
  const suggest = () => onNavigate('assistant', null, [
    'Suggest an agent draft with instructions and the tools needed to answer this question.',
    candidate.prompt,
    candidate.notes && `Rubric: ${candidate.notes}`,
    tools.length > 0 && `Expected tools: ${tools.join(', ')}`,
  ].filter(Boolean).join('\n'));

  return (
    <section className="aa-explore-finding">
      <div className="aa-explore-row">
        <MicroLabel>Explorer finding</MicroLabel>
        <Badge tone={verdict.tone} title={verdict.title}>{verdict.label}</Badge>
      </div>
      <h2>{candidate.prompt}</h2>
      <dl>
        <dt>Agent</dt><dd>{agent?.name || 'No target agent'}</dd>
        <dt>Expected outcome</dt><dd>{candidate.notes || candidate.expectations?.contains?.join(', ') || 'No rubric provided'}</dd>
        <dt>Tools</dt><dd>{tools.join(', ') || 'None specified'}</dd>
        {missing.length > 0 && <><dt>Missing tools</dt><dd>{missing.join(', ')}</dd></>}
      </dl>
      <div className="aa-explore-row">
        {executionEnabled && agent && <Button variant="primary" onClick={() => onNavigate('runner', agent, candidate.prompt)}>Try agent</Button>}
        <Button onClick={onReview}>Review all in Eval</Button>
        {assistantEnabled && executionEnabled && <Button variant="ghost" onClick={suggest}>Suggest a draft</Button>}
      </div>
    </section>
  );
}

function Findings({ detail, review, selection, onSelect, ...actions }) {
  const { exploration, target_agent: agent, candidates = [] } = detail;
  const [tab, setTab] = useState('Replay');
  const candidate = candidates.find((item) => item.id === selection.candidateId) || candidates[0];

  if (isExplorationActive(exploration)) {
    return (
      <>
        {exploration.project_id && (
          <div>
            <Button onClick={() => navigateTo(`/projects/${exploration.project_id}?tab=browser`)}>View live browser</Button>
          </div>
        )}
        {review}
      </>
    );
  }
  if (!candidate || exploration.status === 'failed') return review;
  return (
    <>
      <div className="aa-explore-row">
        <div className="aa-explore-tabs" role="group" aria-label="Explore results">
          {['Replay', 'Trace', 'Eval'].map((label) => (
            <button key={label} aria-pressed={tab === label} onClick={() => setTab(label)}>{label}</button>
          ))}
        </div>
        {tab !== 'Eval' && (
          <select aria-label="Finding" value={candidate.id} onChange={(event) => onSelect({ ...selection, candidateId: Number(event.target.value) })}>
            {candidates.map((item, i) => <option key={item.id} value={item.id}>{i + 1}. {item.prompt}</option>)}
          </select>
        )}
        {tab === 'Eval' && detail.evaluation && (
          <Button onClick={() => navigateTo(`/evaluations/${detail.evaluation.id}`)}>Open evaluation</Button>
        )}
      </div>
      {tab === 'Eval' ? review : (
        <div className="aa-explore-split">
          <Evidence tab={tab} exploration={exploration} candidate={candidate} onNavigate={actions.onNavigate} />
          <Finding candidate={candidate} agent={agent} onReview={() => setTab('Eval')} {...actions} />
        </div>
      )}
    </>
  );
}

function ProjectHome({ project, explorations, setExplorations, selection, onSelect, ...actions }) {
  const [setup, setSetup] = useState(false);
  const mounted = React.useRef(true);
  useEffect(() => {
    mounted.current = true;
    return () => { mounted.current = false; };
  }, []);
  const current = explorations.find((item) => item.id === selection.explorationId) || explorations[0];
  const choose = (id) => onSelect({ projectId: project.id, explorationId: id });
  const active = explorations.find(isExplorationActive);
  const canExplore = actions.executionEnabled && project.target_agent && project.sandbox_state === 'ready';
  return (
    <>
      <Question agent={project.target_agent} {...actions} />
      <div className="aa-explore-row">
        {current ? (
          <select aria-label="Exploration" value={current.id} onChange={(event) => choose(Number(event.target.value))}>
            {explorations.map((item) => <option key={item.id} value={item.id}>Exploration #{item.id}</option>)}
          </select>
        ) : <span>No explorations yet</span>}
        <div className="aa-explore-row">
          <Button variant="ghost" onClick={() => navigateTo(`/projects/${project.id}`)}>Open project ↗</Button>
          {active && active.id !== current.id && (
            <Button onClick={() => choose(active.id)}>View running exploration</Button>
          )}
          {canExplore && !active && <Button variant="primary" onClick={() => setSetup(!setup)}>{setup ? 'Close setup' : 'Explore app'}</Button>}
        </div>
      </div>
      {!actions.executionEnabled ? <p>Execution is disabled on this dashboard.</p> : !canExplore && (
        <p>Open the project to {project.target_agent ? 'boot the sandbox' : 'choose a target agent'} before exploring.</p>
      )}
      {setup && canExplore && !active && (
        <ExplorerStart projectId={project.id} sandboxReady onStarted={(item) => {
          if (!mounted.current) return;
          setExplorations([item, ...explorations]);
          choose(item.id);
          setSetup(false);
        }} />
      )}
      {current && (
        <ExplorationReview
          key={current.id}
          explorationId={current.id}
          executionEnabled={actions.executionEnabled}
          onLoaded={({ exploration }) => {
            if (exploration.status !== current.status) {
              setExplorations((items) => items.map((item) => item.id === exploration.id ? exploration : item));
            }
          }}
        >
          {(detail, review) => (
            <Findings detail={detail} review={review} selection={{ ...selection, projectId: project.id, explorationId: current.id }}
              onSelect={onSelect} {...actions} />
          )}
        </ExplorationReview>
      )}
    </>
  );
}

export default function ExplorerHome({ selection, onSelect, ...actions }) {
  return (
    <div className="aa-explore-home">
      <Collection path="/api/projects" name="projects">
        {(projects) => {
          const project = projects.find((item) => item.id === selection.projectId) || projects[0];
          return (
            <>
              <div className="aa-explore-row aa-explore-heading">
                <h1>Explore</h1>
                {project && (
                  <select aria-label="Project" value={project.id} onChange={(event) => onSelect({ projectId: Number(event.target.value) })}>
                    {projects.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
                  </select>
                )}
                <Button variant="ghost" onClick={() => actions.onNavigate('exploration')}>All explorations</Button>
              </div>
              {project ? (
                <Collection key={project.id} path={`/api/explorations?project_id=${project.id}`} name="explorations">
                  {(items, setItems) => (
                    <ProjectHome project={project} explorations={items} setExplorations={setItems}
                      selection={selection} onSelect={onSelect} {...actions} />
                  )}
                </Collection>
              ) : (
                <>
                  <Question {...actions} />
                  <Card>
                    <h2>Explore your first project</h2>
                    <p>Connect an app to discover questions, review browser sessions and build an evaluation.</p>
                    <Button variant="primary" onClick={() => navigateTo('/projects/new')}>New project</Button>
                  </Card>
                </>
              )}
            </>
          );
        }}
      </Collection>
    </div>
  );
}
