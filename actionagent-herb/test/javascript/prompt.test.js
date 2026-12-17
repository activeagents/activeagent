import assert from 'node:assert/strict';
import { test } from 'node:test';
import { buildPrompt } from '../../app/assets/javascripts/action_agent/herb/prompt.js';

test('each note names where its element was written', () => {
  const prompt = buildPrompt([
    {
      page: '/posts',
      element: '<a.read>',
      source: { template: 'app/views/posts/_post.html.erb', line: 3, column: 5, erb: '<%= link_to "Read", post %>' },
      comment: 'Make this a button,\n  not a link',
    },
    { page: '/posts', element: '<h1>', source: { template: 'app/views/posts/index.html.erb', line: null, column: null, erb: null }, comment: 'Rename' },
    { page: '/about', element: '<p>', source: null, comment: 'Too long' },
  ]);

  assert.match(prompt, /^1\. app\/views\/posts\/_post\.html\.erb:3:5, the output of `<%= link_to "Read", post %>`$/m);
  assert.match(prompt, /^ {3}Note: Make this a button, not a link$/m);
  assert.match(prompt, /^2\. app\/views\/posts\/index\.html\.erb, in this template or one it renders$/m);
  assert.match(prompt, /^3\. no template found for this element\n {3}Page: \/about$/m);
});
