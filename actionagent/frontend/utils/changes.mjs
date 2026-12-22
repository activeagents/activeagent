import { diffLines } from './codeSessions.mjs';

// Session diffs are a single git patch. Draft previews already carry a
// canonical path and status per file, so keep those when provided.
function patchFile(diff, file = {}) {
  const lines = diffLines(diff);
  const hunk = lines.findIndex(line => line.kind === 'hunk');
  const header = hunk < 0 ? lines : lines.slice(0, hunk);
  const field = prefix => header.find(line => line.text.startsWith(prefix))?.text.slice(prefix.length);
  const before = field('--- ');
  const after = field('+++ ');
  const added = field('new file mode ') || before === '/dev/null';
  const deleted = field('deleted file mode ') || after === '/dev/null';
  const path = (deleted ? before : after)?.replace(/\t.*$/, '').replace(/^[abiw]\//, '');
  const fallback = field('diff --git ')?.split(' b/').at(-1) || field('diff --cc ') || field('diff --combined ');
  return {
    path: file.path || field('rename to ') || path || fallback || 'Checkout patch',
    status: file.status || (added ? 'added' : deleted ? 'deleted' : 'modified'),
    binary: file.binary || header.some(({ text }) => /^(Binary files |GIT binary patch)/.test(text)),
    additions: lines.filter(line => line.kind === 'add').length,
    deletions: lines.filter(line => line.kind === 'del').length,
    header: hunk < 0 ? [] : header,
    lines: hunk < 0 ? lines : lines.slice(hunk),
    combined: lines.some(line => line.kind === 'hunk' && line.text.startsWith('@@@')),
  };
}

export function changedFiles(diff, files) {
  if (files) return files.filter(file => !file.refusal).map(file => patchFile(file.diff, file));
  if (!diff) return [];
  return diff.split(/^(?=diff (?:--git|--cc|--combined) )/m).map(chunk => patchFile(chunk));
}

// Keep the original line text, including +/- markers. Reset line numbers
// for each hunk. A combined diff has multiple parents and stays unified.
export function numberedLines(lines) {
  let oldLine, newLine;
  return lines.map(line => {
    if (line.kind === 'hunk') {
      const range = line.text.match(/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/);
      oldLine = range && Number(range[1]);
      newLine = range && Number(range[2]);
    }
    if (oldLine == null || line.kind === 'meta' || line.kind === 'hunk' || line.text.startsWith('\\')) return line;
    return {
      ...line,
      before: line.kind === 'add' ? null : oldLine++,
      after: line.kind === 'del' ? null : newLine++,
    };
  });
}

export function splitLines(lines) {
  const pairs = [];
  let removed = [], added = [];
  const flush = () => {
    for (let i = 0; i < Math.max(removed.length, added.length); i++) {
      pairs.push({ left: removed[i], right: added[i] });
    }
    removed = [];
    added = [];
  };
  for (const line of lines) {
    if (line.kind === 'del') {
      if (added.length) flush();
      removed.push(line);
    } else if (line.kind === 'add') {
      added.push(line);
    } else {
      flush();
      pairs.push(line.before != null ? { left: line, right: line } : { header: line });
    }
  }
  flush();
  return pairs;
}
