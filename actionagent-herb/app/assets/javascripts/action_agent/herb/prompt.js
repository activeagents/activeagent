// The message a set of notes becomes for Claude Code or Codex.

import { locationLabel } from './source.js';

function where(source) {
  if (!source) return 'no template found for this element';
  if (source.erb) return `${locationLabel(source)}, the output of \`${source.erb}\``;
  return `${source.template}, in this template or one it renders`;
}

// notes: [{ page, element, source, comment }]
export function buildPrompt(notes) {
  const items = notes.map((note, index) => [
    `${index + 1}. ${where(note.source)}`,
    `   Page: ${note.page}`,
    `   Element: ${note.element}`,
    `   Note: ${note.comment.trim().replace(/\s*\n\s*/g, ' ')}`,
  ].join('\n'));

  return [
    'Someone looking at the running app left these notes. Each points at an element of a page and names the HTML+ERB that rendered it.',
    items.join('\n\n'),
    "Make the changes the notes ask for. Paths are relative to the app's root. A location is where the element was written, which is where to start looking and not always where the change belongs.",
  ].join('\n\n');
}
