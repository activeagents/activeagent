import React, { useEffect, useMemo, useRef, useState } from 'react';
import { sessionContext } from '../../../utils/sessionContext.mjs';
import { formatTokenCount as count } from '../ContextMeter';

const icons = {
  Context: 'M20 12a8 8 0 1 1-8-8v8z M15 3v6h6a8 8 0 0 0-6-6Z',
  Browser: 'M3 6q0-2 2-2h14q2 0 2 2v12q0 2-2 2H5q-2 0-2-2Z M3 9h18M6 6.5h.2m2.8 0h.2',
  Messages: 'M4 4h16v13H9l-5 4Z',
  Shell: 'M3 4h18v16H3Z M7 9l3 3-3 3m6 0h4',
  Notes: 'M5 3h10l4 4v14H5Z M9 11h6m-6 4h4',
  Tools: 'M4 4h6v6H4z M14 4h6v6h-6z M4 14h6v6H4z M14 14h6v6h-6z',
  Close: 'M6 6l12 12M6 18 18 6',
  Raw: 'M8 6l-6 6 6 6m8-12 6 6-6 6M14 4l-4 16',
  Send: 'M12 20V4m-7 7 7-7 7 7',
  Back: 'M20 12H4m7-7-7 7 7 7',
  Next: 'M9 6l6 6-6 6',
  Copy: 'M9 9h11v12H9z M15 6V3H4v12h2',
  Diff: 'M5 8h14M12 3v10M5 18h14',
};

export function Icon({ name }) {
  return <svg width="16" height="16" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor"
    strokeWidth="1.65" strokeLinecap="round" strokeLinejoin="round"><path d={icons[name]} /></svg>;
}

const percent = ratio => ratio > 0 && ratio < 0.01 ? '<1%' : Math.round(ratio * 100) + '%';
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
        <div className="aa-bars" onMouseLeave={() => setHover(null)}>
          {recent.map((r, i) => <span key={i} onMouseEnter={() => setHover(i)} title={'#' + (i + start) + ' · ' + label(r)}
            style={{ height: ((showCache ? r.cache : r.input) / peak * 100) + '%', opacity: i === index ? 1 : .53 }} />)}
        </div>
        <figcaption><span>#{start}</span><span>#{start + index} · {label(recent[index])}</span><span>#{requests.length}</span></figcaption>
      </figure>
    </section>
  );
}

export default function SessionContext({ turns }) {
  const { parts, groups, latest, total, requests } = useMemo(() => sessionContext(turns), [turns]);
  const dropped = turns.some(turn => turn.dropped_events_count > 0);
  const [raw, setRaw] = useState(null);
  const [open, setOpen] = useState(null);
  const ratio = latest?.limit ? latest.input / latest.limit : null;
  const toggle = kind => setOpen(open === kind ? null : kind);
  return (
    <div className="aa-context">
      <section>
        <header><h3>{latest ? 'Latest request' : 'Recorded context'}</h3>
          <button disabled={!parts.length} onClick={() => setRaw(0)}><Icon name="Raw" /> Raw</button>
        </header>
        <div className="aa-usage">
          <strong>{ratio == null ? (latest ? '' : '≈') + count(latest?.input ?? total) : percent(ratio)}</strong>
          <span>{ratio != null ? count(latest.input) + ' / ' + count(latest.limit) + ' tokens' : latest ? 'input tokens' : 'transcript tokens'}</span>
          {latest?.cache != null && <small>{percent(latest.cache)} cache hit</small>}
        </div>
        {ratio != null && <div className="aa-capacity" title={latest.input + ' of ' + latest.limit + ' input tokens'}>
          <div style={{ width: Math.min(100, ratio * 100) + '%', background: ratio >= .9 ? 'var(--color-error)' : ratio >= .75 ? 'var(--color-warning)' : undefined }} />
        </div>}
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
