import assert from 'node:assert/strict';
import test from 'node:test';
import { traceEvaluationPrompt } from '../utils/traceEvaluation.mjs';

test('trace handoff includes only bounded identifiers and prompts for sanitized evidence', () => {
  const prompt = traceEvaluationPrompt({
    id: 'secret-id', agent: 'Library::Agent', action: 'check', status: 'ERROR', error: 'secret-error',
    spans: [
      { type: 'tool', name: 'tool.lookup', attributes: { 'tool.input.args': 'secret-input', 'tool.result': 'secret-output' } },
      { type: 'tool', name: 'tool.lookup' },
      { type: 'tool', name: 'secret instruction' },
      { type: 'generation', name: 'secret', attributes: { 'tool.name': 'secret' } },
    ],
  });
  assert.match(prompt, /Library::Agent/);
  assert.match(prompt, /"tools":\["lookup"\]/);
  assert.match(prompt, /Sanitized input/);
  assert.doesNotMatch(prompt, /secret/);
});
