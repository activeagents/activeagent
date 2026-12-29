import React, { useEffect, useMemo, useRef, useState } from 'react';
import { changedFiles, numberedLines, splitLines } from '../../utils/changes.mjs';
import { fileStatusLetter, formatBytes } from '../../utils/draftPullRequests.mjs';
import FullViewButton from './FullViewButton';
import { Icon } from './WorkspaceIcon';

function Counts({ additions, deletions }) {
  return <span className="aa-counts"><span>+{additions}</span><span>−{deletions}</span></span>;
}

function Line({ line, side }) {
  if (!line) return <div className="aa-blank" />;
  return <div className="aa-line" data-change={line.kind}>
    {side !== 'after' && <span aria-hidden="true">{line.before}</span>}
    {side !== 'before' && <span aria-hidden="true">{line.after}</span>}
    <code>{line.text}</code>
  </div>;
}

const Patch = React.memo(function Patch({ file, split }) {
  const lines = useMemo(() => numberedLines(file.lines), [file]);
  if (file.binary) {
    // A draft's file says how big it is, and is published byte for byte.
    return file.size == null
      ? <p>Binary file · No text preview available.</p>
      : <p>Binary file, {formatBytes(file.size)}: published as it is in the sandbox.</p>;
  }
  if (!lines.length) return <p>No patch was recorded for this file.</p>;
  return <>
    {file.header.length > 0 && <details>
      <summary>Git headers</summary>
      <pre>{file.header.map(line => line.text).join('\n')}</pre>
    </details>}
    {split && !file.combined
      ? splitLines(lines).map(({ left, right, header }, i) => header
        ? <Line key={i} line={header} />
        : <div key={i} className="aa-pair"><Line line={left} side="before" /><Line line={right} side="after" /></div>)
      : lines.map((line, i) => <Line key={i} line={line} />)}
  </>;
});

function Tool({ name, icon, ...props }) {
  return <button type="button" title={name} aria-label={name} {...props}><Icon name={icon} /></button>;
}

function FileHead({ file }) {
  return <div className="aa-file-head">
    <b data-change={file.status}>{fileStatusLetter(file)}</b>
    <strong>{file.path}</strong>
    <Counts {...file} />
  </div>;
}

// File filtering and navigation are local to review. The draft dialog owns
// the publish selection and supplies only the files it will include.
// `stacked` shows every matching file's patch one under another, so what is
// about to be published can be read in one pass; choosing a file scrolls to it.
export default function ChangesView({ files, diff, fill = false, stacked = false }) {
  const changes = useMemo(() => changedFiles(diff, files), [files, diff]);
  const [filter, setFilter] = useState('');
  const [path, setPath] = useState(null);
  const [split, setSplit] = useState(false);
  const list = useRef(null);
  const stack = useRef(null);
  const query = filter.trim().toLowerCase();
  const matches = changes.filter(file => file.path.toLowerCase().includes(query));
  const index = Math.max(0, matches.findIndex(file => file.path === path));
  const current = matches[index];
  useEffect(() => {
    const selected = list.current?.querySelector('[aria-current=true]');
    if (!selected || !selected.offsetHeight) return;
    const container = list.current.getBoundingClientRect();
    const row = selected.getBoundingClientRect();
    if (row.top < container.top) list.current.scrollTop += row.top - container.top;
    if (row.bottom > container.bottom) list.current.scrollTop += row.bottom - container.bottom;
  }, [current, index]);
  // Navigation must also work when the same path is chosen again after
  // scrolling. Updating the highlight while reading must never move the page.
  const choose = next => {
    setPath(matches[next].path);
    const section = stack.current?.children[next];
    if (section) stack.current.scrollTop += section.getBoundingClientRect().top - stack.current.getBoundingClientRect().top;
  };
  const followScroll = event => {
    const view = event.currentTarget;
    const top = view.getBoundingClientRect().top;
    const selected = view.children[index]?.getBoundingClientRect();
    // A short last patch may be unable to reach the top of the viewport.
    const atEnd = view.scrollHeight - view.scrollTop <= view.clientHeight + 1;
    const inView = selected && selected.bottom > top && selected.top < top + view.clientHeight;
    if (inView && (selected.top <= top + 1 || atEnd)) return;
    const next = matches.findIndex((_, i) => view.children[i].getBoundingClientRect().bottom > top + 1);
    if (next >= 0) setPath(matches[next].path);
  };
  const total = field => changes.reduce((sum, file) => sum + file[field], 0);

  if (diff?.startsWith('(diff not recorded:')) return <p role="status">{diff}</p>;
  return <div className={'aa-changes' + (fill ? ' aa-fill' : '')} data-full-view="">
    <div className="aa-change-tools">
      <strong>{changes.length} {changes.length === 1 ? 'file' : 'files'} changed</strong>
      <Counts additions={total('additions')} deletions={total('deletions')} />
      <div className="aa-buttons">
        <Tool name="Previous file" icon="Previous" disabled={!index} onClick={() => choose(index - 1)} />
        <Tool name="Next file" icon="Next" disabled={index + 1 >= matches.length} onClick={() => choose(index + 1)} />
        <Tool name="Unified diff" icon="Unified" aria-pressed={!split || !!current?.combined} onClick={() => setSplit(false)} />
        <Tool name="Side by side" icon="Split" aria-pressed={split && !current?.combined} disabled={current?.combined} onClick={() => setSplit(true)} />
        {!fill && <FullViewButton />}
      </div>
    </div>
    {changes.some(file => file.lines.at(-1)?.text === '… diff truncated') &&
      <p role="status">Partial patch · The saved diff was truncated.</p>}
    <div className="aa-change-grid">
      <div className="aa-files">
        <label><Icon name="Search" /><input aria-label="Filter files" type="search" placeholder="Filter files" value={filter}
          onChange={event => {
            if (stack.current) {
              stack.current.scrollTop = 0;
              setPath(null);
            }
            setFilter(event.target.value);
          }} /></label>
        <select aria-label="Changed file" value={current?.path || ''} disabled={!current} onChange={event => choose(event.target.selectedIndex)}>
          {matches.map(file => <option key={file.path} value={file.path}>{fileStatusLetter(file)} · {file.path}</option>)}
        </select>
        <div className="aa-file-list" ref={list}>
          {matches.map((file, i) => (
            <button key={file.path} type="button" title={file.path} aria-current={current === file} onClick={() => choose(i)}>
              <b data-change={file.status}>{fileStatusLetter(file)}</b>
              <span>{file.path.split('/').pop()}<small>{file.path.slice(0, file.path.lastIndexOf('/') + 1)}</small></span>
            </button>
          ))}
        </div>
      </div>
      {!current ? <p role="status">No matching files.</p> : stacked ? <div className="aa-patch aa-stack" tabIndex={0} ref={stack} onScroll={followScroll}>
        {matches.map(file => <section key={file.path} aria-label={file.path}>
          <FileHead file={file} />
          <div className="aa-code"><Patch file={file} split={split} /></div>
        </section>)}
      </div> : <div className="aa-patch">
        <FileHead file={current} />
        <div className="aa-code" tabIndex={0} key={current.path}>
          <Patch file={current} split={split} />
        </div>
      </div>}
    </div>
  </div>;
}
