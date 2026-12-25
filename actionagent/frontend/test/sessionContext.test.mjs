import assert from 'node:assert/strict';
import test from 'node:test';
import { sessionContext } from '../utils/sessionContext.mjs';
import { interactionContext, traceContext } from '../utils/traceContext.mjs';
import { conversationActivity, transcriptRows } from '../utils/codeSessions.mjs';

const request = (id, usage, ...content) => ({ type: 'assistant', message: { id, model: 'sample', content, usage } });
const result = { type: 'result', subtype: 'success', modelUsage: { sample: { contextWindow: 500 } }, usage: { input_tokens: 9000 } };
const turn = events => ({ turn_index: 0, prompt: 'Check the page', events });
const usage = { input_tokens: 15, cache_read_input_tokens: 80, cache_creation_input_tokens: 5 };
const command = { type: 'tool_use', id: 'a', name: 'Bash', input: { command: 'bin/test' } };
const output = { type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'a', content: 'passed' }] } };

test('one window per main request even when blocks stream or child agents run', () => {
  const data = sessionContext([turn([
    request('one', usage, command), request('one', usage), output,
    { ...request('child', { input_tokens: 900 }), parent_tool_use_id: 'a' }, result,
  ])]);
  assert.deepEqual(data.latest, { input: 100, limit: 500, cache: .8 });
  assert.deepEqual(data.requests, [data.latest]);
  assert.equal(data.parts.length, 2);
  assert.equal(data.parts[1].output, 'passed');
  assert.equal(data.groups.reduce((sum, group) => sum + group.tokens, 0), data.total);
});

test('no invented context limit or cache hit rate, including after compaction or dropped events', () => {
  const first = request('one', { input_tokens: 80 });
  assert.deepEqual(sessionContext([turn([first])]).latest, { input: 80, limit: null, cache: null });
  assert.equal(sessionContext([turn([first, { type: 'system', subtype: 'compact_boundary' }])]).latest, null);
  assert.equal(sessionContext([{ ...turn([first]), dropped_events_count: 1 }]).latest, null);
  assert.equal(sessionContext([turn([first]), turn([result])]).latest, null);
  assert.equal(sessionContext([turn([first, request('two')])]).latest, null);
});

test('Codex turns show saved commands and messages without treating totals as one request', () => {
  const data = sessionContext([turn([
    { type: 'item.completed', item: { type: 'command_execution', command: 'bin/test', aggregated_output: 'ok' } },
    { type: 'item.completed', item: { type: 'agent_message', text: 'Ready' } },
    { type: 'turn.completed', usage: { input_tokens: 1000 } }, result,
  ])]);
  assert.deepEqual(data.parts.map(p => p.kind), ['Messages', 'Shell', 'Messages']);
  assert.equal(data.parts[1].output, 'ok');
  assert.equal(data.latest, null);
});

test('partial transcripts keep unmatched results local to their own turn and omit unrelated metadata', () => {
  const data = sessionContext([turn([request('one', usage, command)]), {
    ...turn([output, request('two', undefined, { type: 'redacted_thinking' }, { type: 'tool_use', name: 'mcp__x__browser_open' })]),
    context_note: 'Handed back', turn_index: 1,
  }]);
  assert.deepEqual(data.parts.map(p => p.kind), ['Messages', 'Shell', 'Notes', 'Messages', 'Tools', 'Browser']);
  assert.equal(data.parts[1].output, undefined);
  assert.equal(data.parts[4].turn, 2);
  assert.equal(data.parts[4].output, 'passed');
});

test('compact chat keeps tool output, errors and denials while full transcript retains setup', () => {
  const events = [{ type: 'system', subtype: 'init' }, request('a', usage, command), output, result];
  assert.equal(transcriptRows(events).length, 4);
  const grouped = conversationActivity([...events, { ...result, permission_denials: [{}] }, { ...result, is_error: true }]);
  assert.equal(grouped.length, 3);
  assert.deepEqual(grouped[0].map(r => r.kind), ['tool_use', 'tool_result']);
  assert.match(grouped[1].text, /denial/);
  assert.equal(grouped[2].tone, 'error');
});

test('interactions and traces select the same peak request and secondary counts', () => {
  const spans = [{ tokens: { input: 30 } }, { model: 'gpt-5', tokens: { input: 20, output: 12, cached: 4, thinking: 2 } }];
  const interaction = interactionContext({ generations: spans });
  const trace = traceContext({ spans, model: 'gpt-5' });
  assert.equal(interaction.used, 32);
  for (const key of ['used', 'limit', 'cached', 'thinking']) assert.equal(interaction[key], trace[key]);
  assert.equal(interactionContext(null), null);
});

test('a running turn keeps the last reported request, and measures against the window already reported', () => {
  const first = turn([request('one', usage), result]);
  const waiting = { ...turn([]), turn_index: 1, status: 'running' };
  assert.deepEqual(sessionContext([first, waiting]).latest, { input: 100, limit: 500, cache: .8 });

  // Its own first request replaces the carried one, with the earlier turn's window.
  const working = { ...waiting, events: [request('two', { input_tokens: 250 })] };
  assert.deepEqual(sessionContext([first, working]).latest, { input: 250, limit: 500, cache: null });
  assert.equal(sessionContext([first, working]).requests.length, 2);

  // Nothing is carried past a compaction, a finished turn, dropped events or another model.
  const compacted = { ...waiting, events: [{ type: 'system', subtype: 'compact_boundary' }] };
  assert.equal(sessionContext([first, compacted]).latest, null);
  assert.equal(sessionContext([first, { ...waiting, status: 'succeeded' }]).latest, null);
  assert.equal(sessionContext([first, { ...waiting, dropped_events_count: 2 }]).latest, null);
  const other = { type: 'assistant', message: { id: 'x', model: 'other', content: [], usage: { input_tokens: 40 } } };
  assert.equal(sessionContext([first, { ...waiting, events: [other] }]).latest.limit, null);
});
