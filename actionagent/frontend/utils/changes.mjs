import { diffLines } from './codeSessions.mjs';

// Git quotes a path that holds a control character, a quote, a backslash or
// (unless core.quotePath is off) a non-ASCII byte: "caf\303\251.rb".
const ESCAPES = { a: 7, b: 8, t: 9, n: 10, v: 11, f: 12, r: 13, '"': 34, '\\': 92 };
export function unquotePath(path) {
  if (!/^".*"$/.test(path || '')) return path;
  const bytes = [];
  const body = path.slice(1, -1);
  for (let i = 0; i < body.length; i++) {
    if (body[i] !== '\\') {
      bytes.push(...new TextEncoder().encode(body[i]));
      continue;
    }
    const octal = body.slice(i + 1, i + 4);
    if (/^[0-7]{3}$/.test(octal)) {
      bytes.push(parseInt(octal, 8));
      i += 3;
    } else {
      bytes.push(ESCAPES[body[i + 1]] ?? body.charCodeAt(i + 1));
      i += 1;
    }
  }
  return new TextDecoder().decode(new Uint8Array(bytes));
}

// Session diffs are a single git patch. Draft previews already carry a
// canonical path and status per file, so keep those when provided.
function patchFile(diff, file = {}) {
  const lines = diffLines(diff);
  const hunk = lines.findIndex(line => line.kind === 'hunk');
  const header = hunk < 0 ? lines : lines.slice(0, hunk);
  const field = prefix => header.find(line => line.text.startsWith(prefix))?.text.slice(prefix.length);
  const side = prefix => unquotePath(field(prefix)?.replace(/\t.*$/, ''));
  const before = side('--- ');
  const after = side('+++ ');
  const renamed = unquotePath(field('rename to '));
  const added = field('new file mode ') || before === '/dev/null';
  const deleted = field('deleted file mode ') || after === '/dev/null';
  const path = (deleted ? before : after)?.replace(/^[abiw]\//, '');
  const git = field('diff --git ');
  const fallback = unquotePath(git?.match(/ ("b\/(?:[^"\\]|\\.)*")$/)?.[1])?.slice(2) || git?.split(' b/').at(-1)
    || unquotePath(field('diff --cc ') || field('diff --combined '));
  return {
    path: file.path || renamed || path || fallback || 'Checkout patch',
    status: file.status || (added ? 'added' : deleted ? 'deleted' : renamed ? 'renamed' : 'modified'),
    size: file.size,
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
