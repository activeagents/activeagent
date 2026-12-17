// Where a rendered element was written, read from the attributes Herb's
// DebugVisitor leaves in a page (data-herb-debug-*). A template's first root
// element names the template; the <span> wrapped around an ERB output tag
// names the tag, its line and its column as well.

const marker = (node, name) => node.getAttribute?.(`data-herb-debug-${name}`) ?? null;

// The nearest marker at or above `element`, or null when there is none.
// Plain HTML, a template's later roots and block helpers carry no marker of
// their own, so an answer without a line means "in this template, or in one
// it renders".
export function sourceOf(element) {
  for (let node = element; node; node = node.parentElement) {
    const template = marker(node, 'file-relative-path');
    if (!template) continue;
    if (!marker(node, 'inserted')) return { template, line: null, column: null, erb: null };
    return {
      template,
      line: Number(marker(node, 'line')) || null,
      column: Number(marker(node, 'column')) || null,
      erb: marker(node, 'erb'),
    };
  }
  return null;
}

export function locationLabel(source) {
  if (!source) return 'No template found';
  return [source.template, source.line, source.line && source.column].filter(Boolean).join(':');
}

const NAME = /^[A-Za-z0-9_:-]{1,40}$/;

// The element as its tag, id and classes: "<a#more.read.primary>". Rendered
// text and other attribute values are left out, since a page can show text
// its visitors wrote.
export function describeElement(element) {
  const tag = String(element.tagName || 'element').toLowerCase();
  const id = NAME.test(element.id || '') ? `#${element.id}` : '';
  const classes = [...(element.classList || [])].filter((name) => NAME.test(name)).slice(0, 4);
  return `<${tag}${id}${classes.map((name) => `.${name}`).join('')}>`;
}
