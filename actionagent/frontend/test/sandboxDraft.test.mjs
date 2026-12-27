import assert from 'node:assert/strict';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { buildSync } from 'esbuild';
import { JSDOM } from 'jsdom';

const script = buildSync({
  stdin: {
    contents: `
      import React from 'react';
      import { createRoot } from 'react-dom/client';
      import { ThemeProvider } from './contexts/ThemeContext';
      import DraftPullRequestPanel from './components/dashboard/DraftPullRequestPanel';
      createRoot(document.getElementById('root')).render(
        <ThemeProvider><DraftPullRequestPanel {...window.props} /></ThemeProvider>
      );
    `,
    resolveDir: fileURLToPath(new URL('..', import.meta.url)),
    loader: 'jsx',
  },
  bundle: true, write: false, format: 'iife', define: { 'process.env.NODE_ENV': '"production"' },
}).outputFiles[0].text;

async function until(read) {
  for (let i = 0; i < 150; i++) {
    const result = read();
    if (result) return result;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  assert.fail(`Timed out waiting for ${read}`);
}

const base = '/api/sandboxes/s1/pull_request';
const preview = { base_commit: 'abc', files: [
  { path: 'README.md', digest: 'a', status: 'modified' },
  { path: 'lib/example.rb', digest: 'b', status: 'added' },
] };
const changed = { ...preview, files: [preview.files[0], { ...preview.files[1], digest: 'new' }] };

async function review(t, { snapshots = [preview, preview, preview], checkout = 's1' } = {}) {
  const { window } = new JSDOM('<div id="root"></div>', {
    url: 'http://localhost/admin/agents', runScripts: 'outside-only', pretendToBeVisual: true,
  });
  t.after(() => window.close());
  window.ACTIVE_AGENT_DASHBOARD = { mountPath: '/admin/agents' };
  window.props = {
    sandbox: { session_id: 's1', status: 'ready', runtime_server_key: 'runtime', repository: 'example/library', repository_ref: 'main' },
    codeSession: { id: 2, evaluation_run_id: 5, fix_item: { models: ['small'] }, verification: { status: 'complete', run_id: 6 } },
    evaluationId: 3,
  };
  const calls = [];
  const downloads = [];
  window.Blob = Blob;
  window.URL.createObjectURL = blob => { downloads.push(blob); return 'blob:test'; };
  window.URL.revokeObjectURL = () => {};
  window.HTMLAnchorElement.prototype.click = () => {};
  window.fetch = async (url, init) => {
    const method = init?.method || 'GET';
    calls.push({ url, method, body: init?.body && JSON.parse(init.body) });
    let result;
    if (url === base + '?code_session_id=2') result = { publishing: { supported: true, patch_available: true, available: true } };
    if (url === base + '/preview') result = { preview: snapshots.shift() };
    if (url === '/api/evaluations/3/run') result = { run: { id: 7, status: 'pending' } };
    if (url === '/api/evaluations/3/runs/7') result = { run: {
      id: 7, status: 'complete', sandbox: { session_id: checkout }, samples_passed: 3, samples_evaluated: 4,
    } };
    return { ok: Boolean(result), json: async () => result || {} };
  };
  const doc = window.document;
  const button = label => [...doc.querySelectorAll('button')].find(b => b.textContent === label);
  window.eval(script);
  (await until(() => button('Open draft in sandbox'))).click();
  const run = await until(() => button('Run full suite on checkout'));
  doc.querySelector('[aria-label="Include lib/example.rb"]').click();
  return { doc, calls, downloads, run, download: button('Download draft') };
}

test('reviewing and exporting never publishes, and only an explicit run starts the full suite', async t => {
  const { doc, calls, downloads, run, download } = await review(t);
  assert.deepEqual(calls.map(c => c.url), [base + '?code_session_id=2', base + '/preview']);
  assert.equal(doc.querySelector('[role="dialog"]').textContent.includes('Open draft PR'), false);
  run.click();
  const link = await until(() => doc.querySelector('a[href="/admin/agents/evaluations/3/runs/7"]'));
  await until(() => link.textContent.includes('3/4 passed'));
  download.click();
  const notes = await downloads[0].text();
  assert.match(notes, /README.md/);
  assert.doesNotMatch(notes, /example.rb/);
  assert.match(notes, /Full checkout run #7 · 3\/4 passed/);
  assert.deepEqual(calls.filter(c => c.method === 'POST' && c.url !== base + '/preview'), [
    { url: '/api/evaluations/3/run', method: 'POST', body: { sandbox_id: 's1', models: ['small'] } },
  ]);
});

for (const [label, snapshots, count] of [
  ['before the run', [preview, changed], 0],
  ['during the run', [preview, preview, changed], 1],
]) {
  test(`a file excluded from the export changes ${label}`, async t => {
    const { doc, run, calls, downloads, download } = await review(t, { snapshots });
    run.click();
    const alert = await until(() => doc.querySelector('[role="alert"]'));
    assert.match(alert.textContent, /Reopen the draft/);
    assert.equal(calls.filter(c => c.url.endsWith('/run')).length, count);
    download.click();
    assert.doesNotMatch(await downloads[0].text(), /Full checkout run/);
  });
}

test('a run on another checkout cannot certify this draft', async t => {
  const { doc, run } = await review(t, { checkout: 's2' });
  run.click();
  const alert = await until(() => doc.querySelector('[role="alert"]'));
  assert.match(alert.textContent, /different checkout/);
  assert.doesNotMatch(doc.body.textContent, /3\/4 passed/);
});

test('a partial preview cannot start a full run', async t => {
  const partial = { ...preview, files: [...preview.files, { path: 'extra', refusal: 'not_read' }] };
  const { run, calls } = await review(t, { snapshots: [partial] });
  assert.equal(run.disabled, true);
  assert.equal(calls.length, 2);
});
