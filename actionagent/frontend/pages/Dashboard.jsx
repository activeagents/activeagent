import React, { useState, useEffect, useRef } from 'react';
import ExplorerHome, { ExplorerNav } from '../components/dashboard/explorer/ExplorerHome';
import { readLayout, saveLayout } from '../utils/dashboardLayout.mjs';
import AgentList from '../components/dashboard/AgentList';
import AgentBuilder from '../components/dashboard/AgentBuilder';
import AgentEditor from '../components/dashboard/AgentEditor';
import AgentRunner from '../components/dashboard/AgentRunner';
import DashboardAnalytics from '../components/dashboard/DashboardAnalytics';
import AgentInteractions from '../components/dashboard/AgentInteractions';
import TemplateLibrary from '../components/dashboard/TemplateLibrary';
import Sidebar from '../components/dashboard/Sidebar';
import Header from '../components/dashboard/Header';
import TracesView from '../components/dashboard/TracesView';
import MetricsView from '../components/dashboard/MetricsView';
import InteractionsView from '../components/dashboard/InteractionsView';
import ToolsView from '../components/dashboard/ToolsView';
import McpServersView from '../components/dashboard/McpServersView';
import EvaluationsView from '../components/dashboard/EvaluationsView';
import SandboxRunner from '../components/dashboard/SandboxRunner';
import SessionReplayView from '../components/dashboard/SessionReplayView';
import SessionsView from '../components/dashboard/SessionsView';
import OrganizationView from '../components/dashboard/OrganizationView';
import SettingsView from '../components/dashboard/SettingsView';
import DashboardAssistant from '../components/dashboard/DashboardAssistant';
import ProjectsView from '../components/dashboard/ProjectsView';
import ExplorationsView from '../components/dashboard/ExplorationsView';
import ScenariosView from '../components/dashboard/scenarios/ScenariosView';
import { ThemeProvider, useTheme } from '../contexts/ThemeContext';
import { TimeWindowProvider } from '../contexts/TimeWindowContext';
import { useInputRequests } from '../hooks/useInputRequests';
import { pendingBadge } from '../utils/inputRequests.mjs';
import { dashboardPath, dashboardRelativePath } from '../utils/dashboardPath';
import {
  dashboardFeatures,
  dashboardViewPath,
  isDashboardViewEnabled,
  matchDashboardRoute,
  navView,
} from '../utils/dashboardRoutes.mjs';
import { openedFromSessions } from '../utils/sessionsQuery.mjs';
import { requestConfirm } from '../utils/confirm.mjs';
import { ConfirmHost } from '../components/dashboard/ConfirmDialog';

/**
 * Dashboard - Main dashboard application
 *
 * Routes are handled client-side for SPA-like experience
 * Real routes still go through Rails/Inertia for SSR benefits
 */
function DashboardContent({ user, initialAgents = [], meta = {}, account = null, subscription = null }) {
  const { darkMode } = useTheme();
  const [agents, setAgents] = useState(initialAgents);
  const [layout, setLayout] = useState(readLayout);
  const explorerLayout = layout === 'explorer';
  const [currentView, setCurrentView] = useState(() => explorerLayout && dashboardRelativePath() === '/' ? 'explore' : 'list');
  // Keep only the selection across views. The question never goes into a URL
  // or browser storage, and opening a composer never submits it.
  const [selection, setSelection] = useState({});
  const [composer, setComposer] = useState(null);
  const agentRequest = useRef(0);
  const [selectedAgent, setSelectedAgent] = useState(null);
  const [isLoading, setIsLoading] = useState(false);
  const [notification, setNotification] = useState(null);
  const [showTemplateLibrary, setShowTemplateLibrary] = useState(false);
  const [agentSort, setAgentSort] = useState('recent');
  const [assistantSession, setAssistantSession] = useState({ messages: [] });
  const [builderDraft, setBuilderDraft] = useState(null);
  // What the server enabled. A view it turned off (the assistant, a
  // development and CI tool) has no nav item, no route and no view; the API
  // refuses the same way.
  const features = { ...dashboardFeatures(meta), explorerLayout };
  // Which MCP service the MCP view should open expanded — set when a tool
  // row links to the server that serves it, or from a /mcp/:server URL.
  const [focusServer, setFocusServer] = useState(null);
  // The Interactions badge: refetched whenever the view changes as well as on
  // the hook's own interval.
  const { requests: pendingInput } = useInputRequests({ refreshKey: currentView });
  // Counts in-app navigations, so a view that reads its own sub-path
  // (ProjectsView) re-reads it when the sidebar opens it again.
  const [visit, setVisit] = useState(0);
  // The session a /replay URL opens (see sessionReplayPath).
  const [replaySession, setReplaySession] = useState(null);
  // Explorer uses the drawer at all widths. Classic uses it below md.
  const [navOpen, setNavOpen] = useState(false);
  useEffect(() => {
    if (!navOpen) return undefined;
    const onKey = (event) => { if (event.key === 'Escape') setNavOpen(false); };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [navOpen]);

  // Parse the URL into a view. Runs on mount and on popstate, so browser
  // back/forward and in-app pushState navigation (e.g. a Traces agent card
  // opening its agent) both land on the right view.
  useEffect(() => {
    const applyPath = () => {
      // Relative to the mount: matched against the raw pathname, a mount like
      // /admin/agents made '/agents/' true for every URL and a mount like
      // /demo rendered the sandbox everywhere.
      const route = matchDashboardRoute(dashboardRelativePath(), features);
      agentRequest.current++;
      setNavOpen(false);
      setComposer(null);
      if (route.focusServer) setFocusServer(route.focusServer);
      if (route.sessionId) setReplaySession({ kind: route.sessionKind, id: route.sessionId });
      if (route.replacePath) window.history.replaceState({}, '', dashboardPath(route.replacePath));
      if (route.agentId) loadAgent(route.agentId, route.view);
      else setCurrentView(route.view);
    };

    applyPath();
    // popstate: browser back/forward. dashboard:navigate: in-app pushState
    // (e.g. a Traces agent card opening its agent) — a custom event because
    // Inertia's own popstate handler rejects synthetic ones.
    window.addEventListener('popstate', applyPath);
    window.addEventListener('dashboard:navigate', applyPath);
    return () => {
      window.removeEventListener('popstate', applyPath);
      window.removeEventListener('dashboard:navigate', applyPath);
    };
  }, [explorerLayout]);

  const loadAgent = async (id, view) => {
    // A late response must never open an earlier question in a different agent.
    const request = ++agentRequest.current;
    setIsLoading(true);
    try {
      const response = await fetch(`/api/agents/${id}`);
      const data = await response.json();
      if (request !== agentRequest.current) return;
      if (!response.ok || !data.agent) throw new Error();
      setSelectedAgent(data.agent);
      setCurrentView(view);
    } catch (error) {
      if (request === agentRequest.current) showNotification('Failed to load agent', 'error');
    } finally {
      setIsLoading(false);
    }
  };

  // Ranking is applied server-side (Api::AgentsController::LIST_SORTS) over
  // every agent and their scorecards, so changing it refetches rather than
  // reordering the array in place.
  const refreshAgents = async (sort = agentSort) => {
    setIsLoading(true);
    try {
      const response = await fetch(`/api/agents?sort=${sort}`);
      const data = await response.json();
      setAgents(data.agents);
    } catch (error) {
      showNotification('Failed to refresh agents', 'error');
    } finally {
      setIsLoading(false);
    }
  };

  const changeAgentSort = (sort) => {
    setAgentSort(sort);
    refreshAgents(sort);
  };

  const showNotification = (message, type = 'info') => {
    setNotification({ message, type });
    setTimeout(() => setNotification(null), 3000);
  };

  // Pushes the URL the view opens at; a view this dashboard does not have
  // pushes nothing.
  const pushViewPath = (view, agent = null) => {
    const path = dashboardViewPath(view, { agent, features });
    if (path !== null) window.history.pushState({}, '', dashboardPath(path));
  };

  const handleCreateAgent = async (agentData) => {
    setIsLoading(true);
    try {
      const response = await fetch('/api/agents', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ agent: agentData })
      });

      if (response.ok) {
        const data = await response.json();
        setAgents([data.agent, ...agents]);
        if (builderDraft && assistantSession.messages.some(item => item.evaluation?.agent_draft_id === builderDraft.id)) {
          setAssistantSession(prev => ({ ...prev, messages: prev.messages.map(item =>
            item.evaluation?.agent_draft_id === builderDraft.id && !item.evaluation.saved
              ? { ...item, evaluation: { ...item.evaluation, agent_id: data.agent.id, agent_draft_id: null } } : item) }));
          setBuilderDraft(null);
          navigateTo('assistant');
          showNotification('Agent saved. Review the evaluation next.', 'success');
          return null;
        }
        setSelectedAgent(data.agent);
        setCurrentView('editor');
        showNotification('Agent created successfully!', 'success');
        pushViewPath('editor', data.agent);
        return null;
      }

      // Handed back to the builder, which renders them on the form; a 422
      // from a validation is the common case, but any failure is reported.
      const error = await response.json().catch(() => ({}));
      const failure = {
        errors: error.errors?.length ? error.errors : [error.error || `Failed to create agent (${response.status})`],
        fieldErrors: error.field_errors || {},
      };
      showNotification(failure.errors.join(', '), 'error');
      return failure;
    } catch (error) {
      showNotification('Failed to create agent', 'error');
      return { errors: ['Failed to create agent: the request did not complete'], fieldErrors: {} };
    } finally {
      setIsLoading(false);
    }
  };

  const handleUpdateAgent = async (id, agentData) => {
    setIsLoading(true);
    try {
      const response = await fetch(`/api/agents/${id}`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ agent: agentData })
      });

      if (response.ok) {
        const data = await response.json();
        setAgents(agents.map(a => a.id === id ? data.agent : a));
        setSelectedAgent(data.agent);
        showNotification('Agent updated!', 'success');
      } else {
        const error = await response.json();
        showNotification(error.errors?.join(', ') || 'Failed to update agent', 'error');
      }
    } catch (error) {
      showNotification('Failed to update agent', 'error');
    } finally {
      setIsLoading(false);
    }
  };

  const handleDeleteAgent = async (id) => {
    const agent = agents.find((a) => a.id === id);
    if (!(await requestConfirm({
      title: agent ? `Delete ${agent.name}?` : 'Delete this agent?',
      message: 'Its versions and run history are deleted with it. This cannot be undone.',
      confirmLabel: 'Delete agent',
      danger: true,
      requireText: agent?.name,
    }))) return;

    setIsLoading(true);
    try {
      const response = await fetch(`/api/agents/${id}`, { method: 'DELETE' });

      if (response.ok) {
        setAgents(agents.filter(a => a.id !== id));
        setSelectedAgent(null);
        setCurrentView('list');
        showNotification('Agent deleted', 'success');
        pushViewPath('list');
      }
    } catch (error) {
      showNotification('Failed to delete agent', 'error');
    } finally {
      setIsLoading(false);
    }
  };

  const handleDuplicateAgent = async (id) => {
    setIsLoading(true);
    try {
      const response = await fetch(`/api/agents/${id}/duplicate`, { method: 'POST' });

      if (response.ok) {
        const data = await response.json();
        setAgents([data.agent, ...agents]);
        showNotification('Agent duplicated!', 'success');
      }
    } catch (error) {
      showNotification('Failed to duplicate agent', 'error');
    } finally {
      setIsLoading(false);
    }
  };

  const handleUseTemplate = (agent) => {
    setAgents([agent, ...agents]);
    setShowTemplateLibrary(false);
    showNotification('Agent created from template!', 'success');
    // Through navigateTo rather than setSelectedAgent directly: it refetches
    // the full record whenever it is handed a summary, so the editor never
    // initializes from a shallow object and wipes the template's
    // instructions, tools and model_config on the first save.
    navigateTo('editor', agent);
  };

  // Views that edit or run an agent need its detail fields (instructions,
  // tools, ...). List-serialized agents lack them — initializing the editor
  // from one wipes those fields on the next save, so refetch the full
  // record whenever the shallow object is all we have.
  const AGENT_DETAIL_VIEWS = ['editor', 'runner', 'agent-analytics', 'history'];

  const navigateTo = (view, agent = null, prompt = null) => {
    if (!isDashboardViewEnabled(view, features)) return;
    agentRequest.current++;
    setNavOpen(false);
    setComposer(prompt ? { view, agentId: agent?.id, prompt } : null);
    setVisit((count) => count + 1);
    if (view === 'builder') setBuilderDraft(null);
    if (agent?.id && AGENT_DETAIL_VIEWS.includes(view) && agent.instructions === undefined) {
      loadAgent(agent.id, view);
    } else {
      setSelectedAgent(agent);
      setCurrentView(view);
    }

    pushViewPath(view, agent);
  };

  // One renderer per view in utils/dashboardRoutes.mjs; the agent list is
  // also the fallback for a view without one.
  const views = {
    explore: () => (
      <ExplorerHome
        selection={selection}
        onSelect={setSelection}
        onNavigate={navigateTo}
        assistantEnabled={features.assistantEnabled}
        executionEnabled={meta.executionEnabled !== false}
      />
    ),
    assistant: () => (
      <DashboardAssistant
        agents={agents}
        session={assistantSession}
        initialPrompt={composer?.view === 'assistant' ? composer.prompt : ''}
        onSessionChange={setAssistantSession}
        executionEnabled={meta.executionEnabled !== false}
        onOpenSettings={() => navigateTo('settings')}
        onReviewDraft={draft => {
          setBuilderDraft(draft);
          setCurrentView('builder');
          pushViewPath('builder');
        }}
      />
    ),
    builder: () => (
      <AgentBuilder
        key={builderDraft?.id || 'new-agent'}
        initialDraft={builderDraft}
        meta={meta}
        onSave={handleCreateAgent}
        onCancel={() => navigateTo(builderDraft ? 'assistant' : 'list')}
        isLoading={isLoading}
      />
    ),
    editor: () => (selectedAgent ? (
      <AgentEditor
        key={`editor-${selectedAgent.id}`}
        agent={selectedAgent}
        meta={meta}
        onSave={(data) => handleUpdateAgent(selectedAgent.id, data)}
        onDelete={() => handleDeleteAgent(selectedAgent.id)}
        onRun={() => navigateTo('runner', selectedAgent)}
        onDuplicate={() => handleDuplicateAgent(selectedAgent.id)}
        onRunReport={() => navigateTo('history', selectedAgent)}
        onBack={() => navigateTo('list')}
        isLoading={isLoading}
      />
    ) : null),
    runner: () => (selectedAgent ? (
      <AgentRunner
        key={`runner-${selectedAgent.id}-${window.location.search}`}
        agent={selectedAgent}
        recorderUrl={meta.recorderUrl}
        initialPrompt={composer?.view === 'runner' && composer.agentId === selectedAgent.id ? composer.prompt : ''}
        freshConversation={composer?.view === 'runner' || new URLSearchParams(window.location.search).has('new')}
        onBack={() => navigateTo('editor', selectedAgent)}
      />
    ) : null),
    // Per-agent analytics is a tab on the agent page now, so the old
    // /analytics deep link opens that page with the tab selected.
    'agent-analytics': () => (selectedAgent ? (
      <AgentEditor
        key={`agent-analytics-${selectedAgent.id}`}
        agent={selectedAgent}
        meta={meta}
        initialTab="metrics"
        onSave={(data) => handleUpdateAgent(selectedAgent.id, data)}
        onDelete={() => handleDeleteAgent(selectedAgent.id)}
        onRun={() => navigateTo('runner', selectedAgent)}
        onDuplicate={() => handleDuplicateAgent(selectedAgent.id)}
        onRunReport={() => navigateTo('history', selectedAgent)}
        onBack={() => navigateTo('list')}
        isLoading={isLoading}
      />
    ) : null),
    history: () => (selectedAgent ? (
      <AgentInteractions
        agent={selectedAgent}
        onBack={() => navigateTo('editor', selectedAgent)}
      />
    ) : null),
    analytics: () => (
      <DashboardAnalytics
        onSelectAgent={(agent) => {
          loadAgent(agent.id, 'agent-analytics');
        }}
      />
    ),
    traces: () => <TracesView onDraftEvaluation={features.assistantEnabled
      ? prompt => navigateTo('assistant', null, prompt) : undefined} />,
    metrics: () => <MetricsView />,
    interactions: () => <InteractionsView />,
    tools: () => (
      <ToolsView
        onOpenServer={(key) => {
          setFocusServer(key);
          navigateTo('mcp');
        }}
      />
    ),
    mcp: () => (
      <McpServersView
        focusServer={focusServer}
        onOpenTools={() => {
          setFocusServer(null);
          navigateTo('tools');
        }}
      />
    ),
    evaluations: () => <EvaluationsView />,
    projects: () => <ProjectsView visit={visit} />,
    scenarios: () => <ScenariosView visit={visit} />,
    sessions: () => <SessionsView agents={agents} user={user} />,
    exploration: () => <ExplorationsView visit={visit} />,
    replay: () => (replaySession ? (
      <SessionReplayView
        key={`${replaySession.kind}-${replaySession.id}`}
        kind={replaySession.kind}
        id={replaySession.id}
        onHandoff={(handoffData) => {
          // The agent stopped on a page only a person may finish (payment,
          // a login code). Open that page for them; the recording keeps
          // what the agent already entered.
          const state = handoffData?.handoff_state || {};
          if (state.url) window.open(state.url, '_blank', 'noopener,noreferrer');
          const entered = Object.entries(state.form_values || {}).map(([k, v]) => `${k}: ${v}`).join(' · ');
          showNotification(
            state.url
              ? `Taking over in a new tab${entered ? ` — already entered: ${entered}` : ''}`
              : 'Taking over session...',
            'info'
          );
        }}
        onBack={() => (openedFromSessions(window.history.state) ? window.history.back() : navigateTo('sessions'))}
      />
    ) : null),
    sandbox: () => (
      <SandboxRunner
        initialType="playwright_mcp"
        showAgents
        onClose={() => navigateTo('list')}
      />
    ),
    organization: () => (
      <OrganizationView
        user={user}
        account={account}
        subscription={subscription}
        agentCount={agents.length}
      />
    ),
    settings: () => (
      <SettingsView user={user} layout={layout} onLayoutChange={(choice) => {
        setLayout(choice);
        saveLayout(choice);
      }} />
    ),
    list: () => (
      <AgentList
        agents={agents}
        meta={meta}
        onSelect={(agent) => navigateTo('editor', agent)}
        onNew={() => navigateTo('builder')}
        onBrowseTemplates={() => setShowTemplateLibrary(true)}
        onDuplicate={handleDuplicateAgent}
        onDelete={handleDeleteAgent}
        onRefresh={refreshAgents}
        sort={agentSort}
        onSortChange={changeAgentSort}
        isLoading={isLoading}
      />
    ),
  };

  const renderContent = () => {
    if (!isDashboardViewEnabled(currentView, features)) return null;
    return (views[currentView] || views.list)();
  };

  return (
    <div
      // aa-dashboard scopes the design token layer (frontend/tokens.css); the
      // theme class switches it to the dark palette for every descendant.
      className={`aa-dashboard min-h-screen flex${explorerLayout ? ' aa-explorer-layout' : ''}${darkMode ? ' theme-dark' : ''}`}
      style={{ backgroundColor: darkMode ? '#0f0f0f' : '#f9fafb' }}
    >
      <Sidebar
        currentView={navView(currentView)}
        onNavigate={navigateTo}
        agentCount={agents.length}
        pendingInputCount={pendingBadge(pendingInput)}
        account={account}
        user={user}
        gemVersion={meta.activeagentVersion}
        features={features}
        open={navOpen}
        onClose={() => setNavOpen(false)}
      />

      {/* min-w-0: a flex item defaults to min-width:auto, so a view whose
          content is wider than the viewport — a long toolbar, a wide table —
          stretches this column instead of scrolling inside it, and the whole
          page scrolls sideways. */}
      <div className="flex-1 flex flex-col min-w-0">
        <Header
          user={user}
          account={account}
          onOpenNav={() => setNavOpen(true)}
        >
          {explorerLayout && (
            <ExplorerNav view={currentView} onNavigate={navigateTo} pending={pendingBadge(pendingInput)} />
          )}
        </Header>

        {/* The window scrolls, not main, so main clips instead of becoming a
            scroll container: one that never scrolls would pin sticky panes
            (a conversation's browser) in place. */}
        <main className="flex-1 p-4 md:p-6 overflow-x-clip">
          {renderContent()}
        </main>
      </div>

      {/* Template Library Modal */}
      {showTemplateLibrary && (
        <TemplateLibrary
          onUseTemplate={handleUseTemplate}
          onClose={() => setShowTemplateLibrary(false)}
        />
      )}

      <ConfirmHost />

      {/* Notification Toast */}
      {notification && (
        <div className={`fixed bottom-4 right-4 z-[60] px-6 py-3 rounded-lg shadow-lg transition-all transform ${
          notification.type === 'error' ? 'bg-red-500' :
          notification.type === 'success' ? 'bg-green-500' : 'bg-blue-500'
        } text-white`}>
          {notification.message}
        </div>
      )}

      {/* Loading Overlay */}
      {isLoading && (
        <div className="fixed inset-0 bg-black bg-opacity-20 flex items-center justify-center z-50">
          <div className={`rounded-lg p-4 shadow-xl ${darkMode ? 'bg-gray-800' : 'bg-white'}`}>
            <div className="animate-spin rounded-full h-8 w-8 border-b-2 border-red-500"></div>
          </div>
        </div>
      )}
    </div>
  );
}

// Wrap with ThemeProvider and TimeWindowProvider. The time window is
// app-level so it survives navigation between views.
export default function Dashboard(props) {
  return (
    <ThemeProvider>
      <TimeWindowProvider>
        <DashboardContent {...props} />
      </TimeWindowProvider>
    </ThemeProvider>
  );
}
