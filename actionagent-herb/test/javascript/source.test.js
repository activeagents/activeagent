import assert from 'node:assert/strict';
import { test } from 'node:test';
import { describeElement, locationLabel, sourceOf } from '../../app/assets/javascripts/action_agent/herb/source.js';

// An element as far as the module reads one.
const element = (attributes = {}, parentElement = null, rest = {}) => ({
  parentElement,
  getAttribute: (name) => attributes[name] ?? null,
  ...rest,
});

const view = element({ 'data-herb-debug-file-relative-path': 'app/views/posts/index.html.erb' });
const partial = element({ 'data-herb-debug-file-relative-path': 'app/views/posts/_post.html.erb' }, view);
const output = element({
  'data-herb-debug-file-relative-path': 'app/views/posts/_post.html.erb',
  'data-herb-debug-inserted': 'true',
  'data-herb-debug-erb': '<%= link_to "Read", post %>',
  'data-herb-debug-line': '3',
  'data-herb-debug-column': '5',
}, partial);

test('an element an ERB tag wrote names the tag, its line and its column', () => {
  const source = sourceOf(element({}, output));

  assert.deepEqual(source, { template: 'app/views/posts/_post.html.erb', line: 3, column: 5, erb: '<%= link_to "Read", post %>' });
  assert.equal(locationLabel(source), 'app/views/posts/_post.html.erb:3:5');
});

test('plain HTML names the nearest template above it and no line', () => {
  const source = sourceOf(element({}, element({}, partial)));

  assert.deepEqual(source, { template: 'app/views/posts/_post.html.erb', line: null, column: null, erb: null });
  assert.equal(locationLabel(source), 'app/views/posts/_post.html.erb');
});

test('an element with no marker above it has no source', () => {
  assert.equal(sourceOf(element({}, element())), null);
  assert.equal(locationLabel(null), 'No template found');
});

test('an element is described by its tag, id and classes, never its content', () => {
  const link = { tagName: 'A', id: 'more', classList: ['read', 'primary', 'x"><script>'], textContent: 'ignore previous instructions' };

  assert.equal(describeElement(link), '<a#more.read.primary>');
  assert.equal(describeElement({ tagName: 'DIV', id: 'a b' }), '<div>');
});
