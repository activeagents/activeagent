import React, { useMemo } from 'react';
import { useTheme } from '../../contexts/ThemeContext';
import { diffLines, diffStats } from '../../utils/codeSessions.mjs';

function sandboxStyles(darkMode) {
  return {
    darkMode,
    muted: darkMode ? 'text-gray-400' : 'text-gray-500',
    strong: darkMode ? 'text-white' : 'text-gray-900',
    border: darkMode ? 'border-gray-700' : 'border-gray-200',
    link: `underline ${darkMode ? 'text-gray-300 hover:text-white' : 'text-gray-700 hover:text-gray-900'}`,
    secondaryButton: `px-3 py-1.5 text-sm rounded-lg disabled:opacity-50 ${darkMode ? 'bg-gray-700 text-gray-300 hover:bg-gray-600' : 'bg-gray-200 text-gray-700 hover:bg-gray-300'}`,
    primaryButton: 'px-3 py-1.5 text-sm bg-red-600 text-white rounded-lg hover:bg-red-700 disabled:opacity-50',
    input: `w-full px-3 py-2 border rounded-lg text-sm ${darkMode ? 'bg-gray-800 border-gray-700 text-white placeholder-gray-500' : 'bg-white border-gray-300 text-gray-900'}`,
    errorBox: `p-2 rounded text-xs border ${darkMode ? 'bg-red-900/20 border-red-800 text-red-300' : 'bg-red-50 border-red-200 text-red-700'}`,
    surface: { backgroundColor: darkMode ? '#1a1a1a' : '#ffffff' },
  };
}

const lightStyles = sandboxStyles(false);
const darkStyles = sandboxStyles(true);

export function useSandboxStyles() {
  return useTheme().darkMode ? darkStyles : lightStyles;
}

const BADGE_CLASSES = {
  success: { dark: 'bg-green-900/30 text-green-300', light: 'bg-green-50 text-green-700' },
  error: { dark: 'bg-red-900/30 text-red-300', light: 'bg-red-50 text-red-700' },
  progress: { dark: 'bg-amber-900/30 text-amber-300', light: 'bg-amber-50 text-amber-700' },
  neutral: { dark: 'bg-gray-700 text-gray-300', light: 'bg-gray-100 text-gray-600' },
};

// A status as the Integrations cards show it; the tone comes from
// sandboxStatus / codeSessionStatus.
export function StatusBadge({ tone = 'neutral', children }) {
  const { darkMode } = useTheme();
  const classes = BADGE_CLASSES[tone] || BADGE_CLASSES.neutral;
  return (
    <span className={`inline-flex items-center px-2 py-0.5 rounded text-xs font-medium ${darkMode ? classes.dark : classes.light}`}>
      {tone === 'progress' && <span className="mr-1 h-1.5 w-1.5 rounded-full bg-current animate-pulse" />}
      {children}
    </span>
  );
}

export function TranscriptRow({ row }) {
  const { darkMode, muted, strong } = useSandboxStyles();
  const nested = row.nested ? `ml-4 pl-2 border-l ${darkMode ? 'border-gray-700' : 'border-gray-200'}` : '';

  switch (row.kind) {
    case 'text':
      return <p className={`text-sm whitespace-pre-wrap break-words ${strong} ${nested}`}>{row.text}</p>;
    case 'user_text':
      return <p className={`text-sm whitespace-pre-wrap break-words ${muted} ${nested}`}>{row.text}</p>;
    case 'thinking':
      return <p className={`text-xs italic whitespace-pre-wrap break-words line-clamp-3 ${muted} ${nested}`}>{row.text}</p>;
    case 'tool_use':
      return (
        <p className={`text-xs font-mono break-words ${nested}`}>
          <span className={`font-semibold ${darkMode ? 'text-blue-300' : 'text-blue-700'}`}>{row.name}</span>
          {row.summary && <span className={muted}> {row.summary}</span>}
        </p>
      );
    case 'tool_result':
      return (
        <pre
          className={`ml-4 text-xs font-mono whitespace-pre-wrap break-words ${row.isError
            ? (darkMode ? 'text-red-400' : 'text-red-600')
            : muted} ${nested}`}
          title={row.name ? `${row.name} result` : undefined}
        >
          {row.text || '(no output)'}
        </pre>
      );
    case 'result':
      return (
        <p className={`text-sm font-medium ${row.tone === 'error'
          ? (darkMode ? 'text-red-400' : 'text-red-600')
          : (darkMode ? 'text-green-400' : 'text-green-600')}`}
        >
          {row.text}
        </p>
      );
    case 'system':
      return <p className={`text-xs ${muted}`}>{row.text}</p>;
    case 'raw':
      return <pre className={`text-xs font-mono whitespace-pre-wrap break-words ${muted} ${nested}`}>{row.text}</pre>;
    default:
      return (
        <pre className={`text-xs font-mono whitespace-pre-wrap break-words ${muted} ${nested}`}>
          [{row.label}] {row.text}
        </pre>
      );
  }
}

const DIFF_LINE_CLASSES = {
  add: { dark: 'text-green-400', light: 'text-green-700' },
  del: { dark: 'text-red-400', light: 'text-red-700' },
  hunk: { dark: 'text-blue-300', light: 'text-blue-700' },
  meta: { dark: 'text-gray-400 font-semibold', light: 'text-gray-500 font-semibold' },
  context: { dark: 'text-gray-300', light: 'text-gray-700' },
};

export function DiffView({ diff, pending, onReload }) {
  const { muted, link } = useSandboxStyles();
  const lines = useMemo(() => diffLines(diff), [diff]);

  if (diff == null) {
    // A session cancelled while running has its diff taken once its process
    // has stopped, which can land after the cancel did.
    return pending ? (
      <p className={`text-xs ${muted}`}>
        The diff is recorded once the agent has stopped.{' '}
        <button type="button" onClick={onReload} className={link}>Refresh</button>
      </p>
    ) : <p className={`text-xs ${muted}`}>No diff was recorded.</p>;
  }
  if (lines.length === 0) return <p className={`text-xs ${muted}`}>No changes in the checkout.</p>;

  return (
    <div className="space-y-1">
      <p className={`text-xs ${muted}`}>Diff · {diffStats(diff)}</p>
      <DiffLines lines={lines} />
    </div>
  );
}

export function DiffLines({ lines, compact = false }) {
  const { darkMode, surface } = useSandboxStyles();
  return (
    <pre className={`overflow-auto p-2 text-xs font-mono ${compact ? 'max-h-72' : 'max-h-96 rounded'}`} style={surface}>
      {lines.map((line, index) => {
        const tone = DIFF_LINE_CLASSES[line.kind] || DIFF_LINE_CLASSES.context;
        // A diff's lines have no identity but their position.
        return <div key={index} className={darkMode ? tone.dark : tone.light}>{line.text || ' '}</div>;
      })}
    </pre>
  );
}
