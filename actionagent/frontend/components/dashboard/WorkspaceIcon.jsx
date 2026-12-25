import React from 'react';

const icons = {
  Context: 'M20 12a8 8 0 1 1-8-8v8z M15 3v6h6a8 8 0 0 0-6-6Z',
  Browser: 'M3 6q0-2 2-2h14q2 0 2 2v12q0 2-2 2H5q-2 0-2-2Z M3 9h18M6 6.5h.2m2.8 0h.2',
  Messages: 'M4 4h16v13H9l-5 4Z',
  Shell: 'M3 4h18v16H3Z M7 9l3 3-3 3m6 0h4',
  Notes: 'M5 3h10l4 4v14H5Z M9 11h6m-6 4h4',
  Tools: 'M4 4h6v6H4z M14 4h6v6h-6z M4 14h6v6H4z M14 14h6v6h-6z',
  Close: 'M6 6l12 12M6 18 18 6',
  Raw: 'M8 6l-6 6 6 6m8-12 6 6-6 6M14 4l-4 16',
  Send: 'M12 20V4m-7 7 7-7 7 7',
  Back: 'M20 12H4m7-7-7 7 7 7',
  Next: 'M9 6l6 6-6 6',
  Copy: 'M9 9h11v12H9z M15 6V3H4v12h2',
  Expand: 'M3 9V4h5m8 0h5v5M3 15v5h5m8 0h5v-5',
  Restore: 'M8 4v5H3m18 0h-5V4M3 15h5v5m8 0v-5h5',
  Unified: 'M3 4h18v16H3z M3 12h18',
  Split: 'M3 4h18v16H3z M12 4v16',
  Previous: 'M15 6l-6 6 6 6',
  Search: 'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0ZM15 15l6 6',
  Changes: 'M5 8h14M12 3v10M5 18h14',
};

export function Icon({ name }) {
  return <svg width="16" height="16" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor"
    strokeWidth="1.65" strokeLinecap="round" strokeLinejoin="round"><path d={icons[name]} /></svg>;
}
