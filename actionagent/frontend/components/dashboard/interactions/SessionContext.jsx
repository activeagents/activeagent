import React, { useEffect, useMemo, useRef, useState } from 'react';
import { sessionContext } from '../../../utils/sessionContext.mjs';
import { formatTokenCount as count } from '../ContextMeter';
import { Icon } from '../WorkspaceIcon';

const percent = ratio => ratio > 0 && ratio < 0.01 ? '<1%' : Math.round(ratio * 100) + '%';
// Why the current request's size is not known, after one that was.
const UNKNOWN = {
  compacted: 'The context was compacted since, so its current size is unknown.',
  dropped: 'Some events were dropped since, so its current size is unknown.',
  unreported: 'Nothing since has reported usage, so the current size is unknown.',
};
const pretty = value => typeof value === 'string' ? value : JSON.stringify(value, null, 2);

function RawContext({ parts, initial, onClose }) {
  const dialog = useRef(null);
  const [filter, setFilter] = useState('All');
  const [selected, select] = useState(initial);
  const [copied, setCopied] = useState('');
  const filtered = parts.filter(part => filter === 'All' || part.kind === filter);
  const visible = filtered.length ? filtered : parts;
  const current = visible.find(part => part.id === selected) || visible[0];
  useEffect(() => { dialog.current.showModal(); }, []);
  useEffect(() => {
    setCopied('');
    dialog.current.querySelector('[aria-current]')?.scrollIntoView({ block: 'nearest' });
  }, [current.id]);
  const copy = async () => {
    try {
      const { input, output } = current;
      await navigator.clipboard.writeText(pretty(output == null ? input : { input, output }));
      setCopied('Copied');
    } catch { setCopied('Select text to copy'); }
  };
  return (
    <dialog className="aa-raw" aria-label="Raw context" ref={dialog} onClose={onClose}>
      <header><strong>Raw context</strong><button aria-label="Close raw context" onClick={() => dialog.current.close()}><Icon name="Close" /></button></header>
      <nav aria-label="Filter recorded context">
        {['All', ...new Set(parts.map(part => part.kind))].map(kind =>
          <button key={kind} aria-pressed={filter === kind} onClick={() => setFilter(kind)}>{kind}</button>)}
      </nav>
      <div className="aa-raw-grid">
        <div className="aa-raw-list">
          {visible.map(part =>
            <button key={part.id} data-kind={part.kind} aria-current={part === current ? 'true' : undefined} onClick={() => select(part.id)}>
              <Icon name={part.kind} /><span className="truncate">{part.summary || part.title}</span><small>{count(part.tokens)}</small>
            </button>)}
        </div>
        <section>
          <header><strong className="truncate">{current.title}</strong><small>Turn {current.turn}</small>
            <button onClick={copy}><Icon name="Copy" /> {copied || 'Copy'}</button>
          </header>
          <div key={current.id} className="aa-raw-body" tabIndex={0}>
            {current.input != null && <>{current.output != null && <small>Input</small>}<pre>{pretty(current.input)}</pre></>}
            {current.output != null && <><small>Output</small><pre>{pretty(current.output)}</pre></>}
          </div>
        </section>
      </div>
    </dialog>
  );
}

function History({ requests }) {
  const [cache, setCache] = useState(false);
  const [hover, setHover] = useState(null);
  const recent = requests.slice(-48);
  const hasCache = recent.some(r => r.cache != null);
  const showCache = cache && hasCache;
  const peak = showCache ? 1 : Math.max(1, ...recent.map(r => r.input));
  const label = r => showCache ? (r.cache == null ? 'No data' : percent(r.cache)) : r.input.toLocaleString() + ' tokens';
  const index = Math.min(hover ?? recent.length - 1, recent.length - 1);
  const start = requests.length - recent.length + 1;
  return (
    <section>
      <header><h3>Request history</h3>
        {hasCache && <div className="aa-metrics"><button aria-pressed={!showCache} onClick={() => setCache(false)}>Input</button>
          <button aria-pressed={showCache} onClick={() => setCache(true)}>Cache hit</button></div>}
      </header>
      <figure>
        {/* A slider over the requests: hover, tap, or focus and use the arrow keys. */}
        <div className="aa-bars" role="slider" tabIndex={0} aria-label="Request"
          aria-valuemin={start} aria-valuemax={requests.length} aria-valuenow={start + index}
          aria-valuetext={'#' + (start + index) + ' · ' + label(recent[index])}
          onKeyDown={event => {
            const next = { ArrowLeft: index - 1, ArrowDown: index - 1, ArrowRight: index + 1, ArrowUp: index + 1, Home: 0, End: recent.length - 1 }[event.key];
            if (next == null) return;
            event.preventDefault();
            setHover(Math.max(0, Math.min(recent.length - 1, next)));
          }}
          onMouseLeave={event => { if (event.currentTarget !== document.activeElement) setHover(null); }}
          onBlur={() => setHover(null)}>
          {recent.map((r, i) => <span key={i} onMouseEnter={() => setHover(i)} onClick={() => setHover(i)} title={'#' + (i + start) + ' · ' + label(r)}
            style={{ height: ((showCache ? r.cache : r.input) / peak * 100) + '%', opacity: i === index ? 1 : .53 }} />)}
        </div>
        <figcaption><span>#{start}</span><span>#{start + index} · {label(recent[index])}</span><span>#{requests.length}</span></figcaption>
      </figure>
    </section>
  );
}

export default function SessionContext({ turns }) {
  const { parts, groups, latest: current, lastKnown, unknown, total, requests } = useMemo(() => sessionContext(turns), [turns]);
  // The current request, or, marked as such, the last one that reported usage.
  const latest = current || lastKnown;
  const dropped = turns.some(turn => turn.dropped_events_count > 0);
  const [raw, setRaw] = useState(null);
  const [open, setOpen] = useState(null);
  const ratio = latest?.limit ? latest.input / latest.limit : null;
  const toggle = kind => setOpen(open === kind ? null : kind);
  return (
    <div className="aa-context">
      <section>
        <header><h3>{current ? 'Latest request' : latest ? 'Last known request' : 'Recorded context'}</h3>
          <button disabled={!parts.length} onClick={() => setRaw(0)}><Icon name="Raw" /> Raw</button>
        </header>
        <div className="aa-usage" data-stale={unknown ? '' : undefined}>
          <strong>{ratio == null ? (latest ? '' : '≈') + count(latest?.input ?? total) : percent(ratio)}</strong>
          <span>{ratio != null ? count(latest.input) + ' / ' + count(latest.limit) + ' tokens' : latest ? 'input tokens' : 'transcript tokens'}</span>
          {latest?.cache != null && <small>{percent(latest.cache)} cache hit</small>}
        </div>
        {ratio != null && <div className="aa-capacity" data-stale={unknown ? '' : undefined} title={latest.input + ' of ' + latest.limit + ' input tokens'}>
          <div style={{ width: Math.min(100, ratio * 100) + '%', background: ratio >= .9 ? 'var(--color-error)' : ratio >= .75 ? 'var(--color-warning)' : undefined }} />
        </div>}
        {unknown && <p role="status">{UNKNOWN[unknown]} Showing request #{requests.length}.</p>}
        {!latest && <p>Request usage unavailable. Estimates cover saved messages and tool calls.</p>}
        {dropped && <p>Some events were dropped from this transcript.</p>}
      </section>
      {requests.length > 1 && <History requests={requests} />}
      {total > 0 && <section>
        <header><h3>Transcript breakdown</h3><small>≈{count(total)} tokens</small></header>
        <div className="aa-map">
          {groups.map(({ kind, tokens }) =>
            <button key={kind} data-kind={kind} title={kind + ' · ' + count(tokens)} aria-pressed={open === kind}
              aria-label={'Inspect ' + kind} style={{ flexGrow: tokens / total }} onClick={() => toggle(kind)}>
              <span><Icon name={kind} /><span>{kind}</span></span><b>{percent(tokens / total)}</b>
            </button>)}
        </div>
        <div className="aa-groups">
          {groups.map(({ kind, tokens, parts: items }) =>
            <div key={kind} data-kind={kind}>
              <button aria-expanded={open === kind} onClick={() => toggle(kind)}>
                <Icon name={kind} />{kind}<span className="aa-mini"><i style={{ width: tokens / total * 100 + '%' }} /></span>
                <span>{count(tokens)}</span><small>{percent(tokens / total)}</small><Icon name="Next" />
              </button>
              {open === kind && items.map(part =>
                <button className="aa-detail" key={part.id} onClick={() => setRaw(part.id)}>
                  <span className="truncate">{part.summary || part.title}</span><small>{count(part.tokens)}</small>
                </button>)}
            </div>)}
        </div>
        <p>Estimated from saved content, which may be truncated.</p>
      </section>}
      {raw != null && parts.length > 0 && <RawContext parts={parts} initial={raw} onClose={() => setRaw(null)} />}
    </div>
  );
}
