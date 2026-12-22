import React, { useEffect, useMemo, useRef, useState } from 'react';
import { changedFiles, numberedLines, splitLines } from '../../utils/changes.mjs';
import { fileStatusLetter } from '../../utils/draftPullRequests.mjs';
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
  if (file.binary) return <p>Binary file · No text preview available.</p>;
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

// File filtering and navigation are local to review. The draft dialog owns
// the publish selection and supplies only the files it will include.
export default function ChangesView({ files, diff, fill = false }) {
  const changes = useMemo(() => changedFiles(diff, files), [files, diff]);
  const [filter, setFilter] = useState('');
  const [path, setPath] = useState(null);
  const [split, setSplit] = useState(false);
  const list = useRef(null);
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
  const total = field => changes.reduce((sum, file) => sum + file[field], 0);

  if (diff?.startsWith('(diff not recorded:')) return <p role="status">{diff}</p>;
  return <div className={'aa-changes' + (fill ? ' aa-fill' : '')} data-full-view="">
    <div className="aa-change-tools">
      <strong>{changes.length} {changes.length === 1 ? 'file' : 'files'} changed</strong>
      <Counts additions={total('additions')} deletions={total('deletions')} />
      <div className="aa-buttons">
        <Tool name="Previous file" icon="Previous" disabled={!index} onClick={() => setPath(matches[index - 1].path)} />
        <Tool name="Next file" icon="Next" disabled={index + 1 >= matches.length} onClick={() => setPath(matches[index + 1].path)} />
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
          onChange={event => setFilter(event.target.value)} /></label>
        <select aria-label="Changed file" value={current?.path || ''} disabled={!current} onChange={event => setPath(event.target.value)}>
          {matches.map(file => <option key={file.path} value={file.path}>{fileStatusLetter(file)} · {file.path}</option>)}
        </select>
        <div className="aa-file-list" ref={list}>
          {matches.map(file => (
            <button key={file.path} type="button" title={file.path} aria-current={current === file} onClick={() => setPath(file.path)}>
              <b data-change={file.status}>{fileStatusLetter(file)}</b>
              <span>{file.path.split('/').pop()}<small>{file.path.slice(0, file.path.lastIndexOf('/') + 1)}</small></span>
            </button>
          ))}
        </div>
      </div>
      {current ? <div className="aa-patch">
        <div className="aa-file-head">
          <b data-change={current.status}>{fileStatusLetter(current)}</b>
          <strong>{current.path}</strong>
          <Counts {...current} />
        </div>
        <div className="aa-code" tabIndex={0} key={current.path}>
          <Patch file={current} split={split} />
        </div>
      </div> : <p role="status">No matching files.</p>}
    </div>
  </div>;
}
