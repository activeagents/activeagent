import React, { useState } from 'react';
import AgentAvatar from '../AgentAvatar';
import AgentStatCard from './AgentStatCard';
import AgentsEmptyState from './AgentsEmptyState';
import { Badge, statusTone } from './primitives';
import { fmtPercent } from '../../utils/evalFormat.mjs';
import { currentTelemetryEndpoint } from '../../utils/telemetrySetup.mjs';

// Mirrors Api::AgentsController::LIST_SORTS. Ordering is applied server-side
// over the scorecards, so these values are sent, not sorted on.
const SORTS = [
  { value: 'recent', label: 'Recently updated' },
  { value: 'popular', label: 'Most runs' },
  { value: 'longest', label: 'Longest average' },
  { value: 'cost', label: 'Highest cost' },
  { value: 'tokens', label: 'Most tokens' },
];

export default function AgentList({
  agents,
  meta,
  onSelect,
  onNew,
  onBrowseTemplates,
  onDuplicate,
  onDelete,
  onRefresh,
  sort = 'recent',
  onSortChange,
  isLoading
}) {
  const [searchQuery, setSearchQuery] = useState('');
  const [filterProvider, setFilterProvider] = useState('');
  const [filterStatus, setFilterStatus] = useState('');

  const filteredAgents = agents.filter(agent => {
    const matchesSearch = !searchQuery ||
      agent.name.toLowerCase().includes(searchQuery.toLowerCase()) ||
      agent.description?.toLowerCase().includes(searchQuery.toLowerCase());

    const matchesProvider = !filterProvider || agent.provider === filterProvider;
    const matchesStatus = !filterStatus || agent.status === filterStatus;

    return matchesSearch && matchesProvider && matchesStatus;
  });

  const formatDate = (dateString) => {
    const date = new Date(dateString);
    const now = new Date();
    const diff = now - date;
    const days = Math.floor(diff / (1000 * 60 * 60 * 24));

    if (days === 0) return 'Today';
    if (days === 1) return 'Yesterday';
    if (days < 7) return `${days} days ago`;
    return date.toLocaleDateString();
  };

  const formatDuration = (ms) => {
    if (ms == null) return '—';
    if (ms < 1000) return `${Math.round(ms)}ms`;
    return `${(ms / 1000).toFixed(1)}s`;
  };

  const formatTokens = (tokens) => {
    if (tokens == null) return '—';
    if (tokens >= 1_000_000) return `${(tokens / 1_000_000).toFixed(1)}M`;
    if (tokens >= 1_000) return `${(tokens / 1_000).toFixed(1)}k`;
    return `${tokens}`;
  };

  // nil cost means nothing priceable ran — "—", not "$0.00", which would
  // read as free rather than unknown.
  const formatCost = (cost) => {
    if (cost == null) return '—';
    if (cost > 0 && cost < 0.01) return '<$0.01';
    return `$${cost.toFixed(2)}`;
  };

  const formatLastRun = (dateString) => {
    if (!dateString) return '—';
    const days = Math.floor((new Date() - new Date(dateString)) / (1000 * 60 * 60 * 24));
    if (days <= 0) return 'Today';
    if (days < 30) return `${days}d ago`;
    return new Date(dateString).toLocaleDateString();
  };



  return (
    <div className="space-y-6 max-md:space-y-4 aa-text-primary">
      {/* Header Actions */}
      {/* Toolbar: on a phone the search takes a row, the three selects sit
          on a two-column grid under it (the sort spanning both) and the
          actions share one row; one flex row from md, where the grid wrapper
          dissolves (md:contents) so the desktop layout is untouched. */}
      <div className="flex flex-col md:flex-row md:items-center md:justify-between gap-4 max-md:gap-3">
        <div className="flex-1 flex flex-wrap items-center gap-4 max-md:gap-3 min-w-0">
          {/* Search */}
          <div className="relative flex-1 max-w-md max-md:basis-full">
            <input
              type="text"
              placeholder="Search agents..."
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
              className="w-full aa-bg-card aa-text-primary placeholder:aa-text-secondary pl-10 pr-4 py-2 max-md:h-10 border aa-border-strong rounded-lg focus:ring-2 focus:ring-red-500 focus:border-transparent"
            />
            <svg className="absolute left-3 top-2.5 h-5 w-5 aa-text-secondary" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M21 21l-6-6m2-5a7 7 0 11-14 0 7 7 0 0114 0z" />
            </svg>
          </div>

          {/* Filters */}
          <div className="grid grid-cols-2 gap-3 max-md:basis-full md:contents" data-testid="agent-filters">
            <select
              value={filterProvider}
              onChange={(e) => setFilterProvider(e.target.value)}
              className="aa-select pl-3 pr-9 py-2 border aa-border-strong rounded-lg focus:ring-2 focus:ring-red-500 max-md:w-full max-md:min-w-0 max-md:h-10"
            >
              <option value="">All Providers</option>
              {meta.providers?.map(p => (
                <option key={p} value={p}>{p.charAt(0).toUpperCase() + p.slice(1)}</option>
              ))}
            </select>

            <select
              value={filterStatus}
              onChange={(e) => setFilterStatus(e.target.value)}
              className="aa-select pl-3 pr-9 py-2 border aa-border-strong rounded-lg focus:ring-2 focus:ring-red-500 max-md:w-full max-md:min-w-0 max-md:h-10"
            >
              <option value="">All Status</option>
              <option value="active">Active</option>
              <option value="draft">Draft</option>
              <option value="archived">Archived</option>
            </select>

            <select
              value={sort}
              onChange={(e) => onSortChange?.(e.target.value)}
              className="aa-select pl-3 pr-9 py-2 border aa-border-strong rounded-lg focus:ring-2 focus:ring-red-500 max-md:w-full max-md:min-w-0 max-md:h-10 max-md:col-span-2"
              title="Rank agents by their scorecard"
            >
              {SORTS.map((option) => (
                <option key={option.value} value={option.value}>{option.label}</option>
              ))}
            </select>
          </div>
        </div>

        {/* Refresh is an icon button the same height as its neighbours; on
            a phone it gets their border too, and the two labelled buttons
            share the rest of the row, dropping their icons below sm so all
            three fit at 360. */}
        <div className="flex flex-wrap items-center gap-3 md:flex-shrink-0" data-testid="agent-actions">
          <button
            onClick={onRefresh}
            disabled={isLoading}
            title="Refresh"
            aria-label="Refresh"
            className="p-2 flex-shrink-0 aa-text-cell hover:aa-text-primary hover:aa-bg-hover rounded-lg transition-colors disabled:opacity-50 max-md:h-10 max-md:w-10 max-md:inline-flex max-md:items-center max-md:justify-center max-md:border max-md:aa-border-strong"
          >
            <svg className={`h-5 w-5 ${isLoading ? 'animate-spin' : ''}`} fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M4 4v5h.582m15.356 2A8.001 8.001 0 004.582 9m0 0H9m11 11v-5h-.581m0 0a8.003 8.003 0 01-15.357-2m15.357 2H15" />
            </svg>
          </button>
          <button
            onClick={onBrowseTemplates}
            className="flex items-center space-x-2 px-4 py-2 border aa-border-strong aa-text-cell rounded-lg hover:aa-bg-hover transition-colors max-md:flex-1 max-md:justify-center max-md:h-10 max-md:px-3 max-md:text-sm max-md:whitespace-nowrap"
          >
            <svg className="h-5 w-5 max-sm:hidden" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M19 11H5m14 0a2 2 0 012 2v6a2 2 0 01-2 2H5a2 2 0 01-2-2v-6a2 2 0 012-2m14 0V9a2 2 0 00-2-2M5 11V9a2 2 0 012-2m0 0V5a2 2 0 012-2h6a2 2 0 012 2v2M7 7h10" />
            </svg>
            <span>Browse Templates</span>
          </button>
          <button
            onClick={onNew}
            className="flex items-center space-x-2 px-4 py-2 bg-red-500 text-white rounded-lg hover:bg-red-600 transition-colors max-md:flex-1 max-md:justify-center max-md:h-10 max-md:px-3 max-md:text-sm max-md:whitespace-nowrap"
          >
            <svg className="h-5 w-5 max-sm:hidden" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M12 4v16m8-8H4" />
            </svg>
            <span>New Agent</span>
          </button>
        </div>
      </div>

      {/* Agent Grid */}
      {filteredAgents.length > 0 ? (
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4 gap-6">
          {filteredAgents.map((agent) => {
            const stats = agent.stats || {};
            const sources = stats.run_sources || [];
            const runsTitle = sources.length
              ? `Counted from ${sources.map((s) => (s === 'platform' ? 'dashboard runs' : 'reported telemetry')).join(' + ')}`
              : undefined;

            const samples = stats.eval_samples_evaluated || 0;
            const latestEval = stats.eval_last_run_at && new Date(stats.eval_last_run_at).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric' });
            const day = (value) => value && new Date(value).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric' });
            const notCounted = stats.eval_not_counted || 0;
            // Suites last run against an earlier version, or archived, are
            // left out of the pass rate. Say so, with how many and when.
            const notCountedText = notCounted > 0 && `${notCounted} ${notCounted === 1 ? 'suite' : 'suites'} not counted (stale or archived)`;
            const staleEval = day(stats.eval_not_counted_last_run_at);
            const errors = stats.run_errors ?? 0;
            const settled = stats.settled_runs || 0;
            const errorRate = settled > 0 ? errors / settled : null;

            return (
              <AgentStatCard
                key={agent.id}
                name={agent.name}
                subtitle={agent.description}
                badge={<Badge tone={statusTone(agent.status)}>{agent.status}</Badge>}
                onClick={() => onSelect(agent)}
                summary={
                  <div style={{ display: 'grid', gap: 2, paddingTop: 8, borderTop: '1px solid var(--color-border)' }}>
                    <span style={{ color: 'var(--color-text-secondary)', fontSize: 12 }}>Latest evaluations</span>
                    {samples > 0 ? (
                      <>
                        <div style={{ color: 'var(--color-text-primary)' }}>
                          <strong style={{ fontSize: 20 }}>{fmtPercent(stats.eval_score)}</strong>
                          {' '}<span style={{ fontSize: 13 }}>{stats.eval_samples_passed.toLocaleString()} of {samples.toLocaleString()} checks passed</span>
                        </div>
                        <span style={{ color: 'var(--color-text-secondary)', fontSize: 12 }}>
                          {stats.eval_runs} {stats.eval_runs === 1 ? 'suite' : 'suites'}{latestEval && ` · Last evaluated ${latestEval}`}{notCountedText && ` · ${notCountedText}`}
                        </span>
                      </>
                    ) : (notCounted ? (
                      <>
                        <span style={{ fontSize: 13 }}>No results for the current version</span>
                        <span style={{ color: 'var(--color-text-secondary)', fontSize: 12 }}>
                          {notCountedText}{staleEval && ` · Last evaluated ${staleEval}`}
                        </span>
                      </>
                    ) : <span style={{ fontSize: 13 }}>No scored evaluations yet</span>)}
                  </div>
                }
                statsHeading={`Runtime · last ${stats.window_days || 30} days`}
                stats={[
                  { label: 'Runs', value: stats.runs ?? 0, title: runsTitle },
                  { label: 'Error rate', value: errorRate == null ? '—' : errorRate > 0 && errorRate < 0.001 ? '<0.1%' : errorRate.toLocaleString(undefined, { style: 'percent', maximumFractionDigits: 1 }),
                    tone: settled ? (errors ? 'bad' : 'good') : 'muted',
                    title: settled ? `${errors} of ${settled} finished runs failed` : 'No finished runs' },
                  { label: 'Avg latency', value: formatDuration(stats.avg_duration_ms) },
                ]}
                statsFootnote={stats.runs > 0 && `${formatTokens(stats.tokens)} tokens · ${stats.cost == null ? 'Cost unavailable' : `${formatCost(stats.cost)} estimated`}`}
                footer={
                  <>
                    <span style={{ display: 'flex', alignItems: 'center', gap: '6px', minWidth: 0 }}>
                      <Badge tone="muted" style={{ flexShrink: 0 }}>{agent.provider}</Badge>
                      {/* Model ids run long (meta-llama/llama-3.3-70b-instruct);
                          truncate rather than wrap the card to three lines. */}
                      <span
                        title={agent.model}
                        style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}
                      >
                        {agent.model}
                      </span>
                    </span>
                    {/* Last activity beats last edit on an observability
                        card; the edit date stays in the tooltip. */}
                    <span
                      style={{ whiteSpace: 'nowrap' }}
                      title={`Updated ${formatDate(agent.updatedAt || agent.updated_at)}`}
                    >
                      {stats.last_run_at
                        ? `Last run ${formatLastRun(stats.last_run_at)}`
                        : `Updated ${formatDate(agent.updatedAt || agent.updated_at)}`}
                    </span>
                  </>
                }
                actions={
                  <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: '13px' }}>
                    <button
                      onClick={(e) => { e.stopPropagation(); onDuplicate(agent.id); }}
                      className="aa-text-secondary hover:text-red-600 transition-colors"
                    >
                      Duplicate
                    </button>
                    <button
                      onClick={(e) => { e.stopPropagation(); onDelete(agent.id); }}
                      className="text-red-500 hover:text-red-700 transition-colors"
                    >
                      Delete
                    </button>
                  </div>
                }
              />
            );
          })}
        </div>
      ) : agents.length === 0 ? (
        <AgentsEmptyState
          endpoint={currentTelemetryEndpoint()}
          multiTenant={Boolean(meta.multiTenant)}
          onRefresh={onRefresh}
          isLoading={isLoading}
          onBrowseTemplates={onBrowseTemplates}
          onNew={onNew}
        />
      ) : (
        <div className="text-center py-16">
          <div className="inline-block mb-4">
            <AgentAvatar size={100} />
          </div>
          <h3 className="text-lg font-medium aa-text-primary mb-2">No matching agents</h3>
          <p className="aa-text-secondary mb-6">Try adjusting your search or filters</p>
        </div>
      )}
    </div>
  );
}
