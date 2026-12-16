// Like the theme, the layout is a browser preference, not an account change.
export const LAYOUT_OPTIONS = [
  { value: 'classic', label: 'Classic' },
  { value: 'explorer', label: 'Explorer first' },
];

const KEY = 'dashboard-layout';

export function readLayout() {
  try {
    return globalThis.localStorage?.getItem(KEY) === 'explorer' ? 'explorer' : 'classic';
  } catch {
    return 'classic';
  }
}

export function saveLayout(layout) {
  try {
    globalThis.localStorage?.setItem(KEY, layout);
  } catch {
    // Blocked storage leaves the in-memory preference in effect.
  }
}
