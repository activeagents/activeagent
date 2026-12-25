import test from 'node:test';
import assert from 'node:assert/strict';
import { changedFiles, numberedLines, splitLines, unquotePath } from '../utils/changes.mjs';
import { fileStatusLetter } from '../utils/draftPullRequests.mjs';

const patch = [
  'diff --git a/a file.rb b/a file.rb',
  '--- a/a file.rb',
  '+++ b/a file.rb',
  '@@ -3,3 +3,4 @@',
  ' before',
  '--- old',
  '+++ new',
  '+extra',
  ' after',
  '@@ -30 +31 @@',
  '-last',
  '+end',
  '\\ No newline at end of file',
  'diff --git a/gone b/gone',
  'deleted file mode 100644',
  '--- a/gone',
  '+++ /dev/null',
  '@@ -1 +0,0 @@',
  '-old',
  'diff --git a/new b/new',
  'new file mode 100644',
  '--- /dev/null',
  '+++ b/new',
  '@@ -0,0 +1 @@',
  '+new',
  '',
].join('\n');

test('counts changes per file without counting headers, preserving spaces and literal markers', () => {
  const files = changedFiles(patch);
  assert.deepEqual(files.map(f => [f.path, f.status, f.additions, f.deletions]), [
    ['a file.rb', 'modified', 3, 2], ['gone', 'deleted', 0, 1], ['new', 'added', 1, 0],
  ]);
  assert.equal(files[0].lines[2].text, '--- old');
  assert.equal(files[0].header.length, 3);
});

test('line numbers reset at hunks, skip the no-newline annotation and advance on the right side only for additions', () => {
  const lines = numberedLines(changedFiles(patch)[0].lines);
  assert.deepEqual(lines.map(({ before, after }) => [before, after]), [
    [undefined, undefined], [3, 3], [4, null], [null, 4], [null, 5], [5, 6],
    [undefined, undefined], [30, null], [null, 31], [undefined, undefined],
  ]);
});

test('split aligns replacements, padding unmatched lines and keeping headers full width', () => {
  const [one, two, three] = changedFiles(patch).map(f => splitLines(numberedLines(f.lines)));
  assert.equal(one[0].header.kind, 'hunk');
  assert.equal(one[2].left.text, '--- old');
  assert.equal(one[2].right.text, '+++ new');
  assert.equal(one[3].left, undefined);
  assert.equal(one[3].right.text, '+extra');
  assert.equal(one[4].left.text, one[4].right.text);
  assert.equal(two[1].right, undefined);
  assert.equal(three[1].left, undefined);
});

test('draft review uses authoritative paths, excludes refused files and handles missing or binary patches', () => {
  const files = changedFiles(null, [
    { path: 'excluded', refusal: 'excluded', diff: patch },
    { path: 'picture.png', status: 'added', binary: true },
    { path: 'empty', status: 'modified', diff: '' },
  ]);
  assert.deepEqual(files.map(f => f.path), ['picture.png', 'empty']);
  assert.equal(files[0].binary, true);
  assert.deepEqual(files[1].lines, []);
  assert.deepEqual(changedFiles(''), []);
});

test('keeps metadata-only changes, combined hunks and truncation visible', () => {
  const [rename, mode, merge] = changedFiles([
    'diff --git a/old b/renamed', 'rename from old', 'rename to renamed',
    'diff --git a/script b/script', 'old mode 100644', 'new mode 100755',
    'diff --cc conflict', '@@@ -1 -1 +1 @@@', '++merged', '… diff truncated',
  ].join('\n'));
  assert.equal(rename.path, 'renamed');
  assert.equal(mode.path, 'script');
  assert.equal(mode.lines.at(-1).text, 'new mode 100755');
  assert.equal(merge.combined, true);
  assert.equal(merge.lines.at(-1).kind, 'meta');
  assert.equal(merge.additions, 1);
});

test('a rename is its own status, and quoted paths are read as git wrote them', () => {
  const [rename, quoted, bare] = changedFiles([
    'diff --git a/old b/renamed', 'similarity index 90%', 'rename from old', 'rename to renamed',
    '--- a/old', '+++ b/renamed', '@@ -1 +1 @@', '-a', '+b',
    'diff --git "a/caf\\303\\251 \\"x\\".rb" "b/caf\\303\\251 \\"x\\".rb"',
    '--- "a/caf\\303\\251 \\"x\\".rb"', '+++ "b/caf\\303\\251 \\"x\\".rb"', '@@ -1 +1 @@', '-a', '+b',
    'diff --git "a/t\\303\\251.sh" "b/t\\303\\251.sh"', 'old mode 100644', 'new mode 100755',
  ].join('\n'));
  assert.equal(rename.status, 'renamed');
  assert.equal(fileStatusLetter(rename), 'R');
  assert.equal(quoted.path, 'café "x".rb');
  assert.equal(quoted.status, 'modified');
  assert.equal(bare.path, 'té.sh');
  assert.equal(unquotePath('plain path'), 'plain path');
  assert.equal(unquotePath('"tab\\there"'), 'tab\there');
});

test('a draft file keeps its size, and its own status over the patch\'s', () => {
  const [file] = changedFiles(null, [{ path: 'logo.png', status: 'added', binary: true, size: 2048 }]);
  assert.equal(file.size, 2048);
  assert.equal(file.status, 'added');
});
