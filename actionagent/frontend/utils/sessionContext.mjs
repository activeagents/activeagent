import { estimateTokens } from './traceContext.mjs';
import { isCodeSessionActive, summarizeToolInput, toolResultText, truncate } from './codeSessions.mjs';

// Only include content that appears in this conversation. The saved transcript
// can be clipped and does not include the full provider prompt.
export function sessionContext(turns) {
  const parts = [];
  const requests = [];
  let latest = null;
  // Why the current request's size is not known, when it is not.
  let why = null;
  // Context windows the runner has reported so far, by model. A running turn
  // has no result event yet, so its requests are measured against the window
  // an earlier turn reported for the same model.
  const windows = {};
  for (const turn of turns) {
    const calls = new Map();
    const seen = new Map();
    const add = (kind, title, input, output) => {
      const part = { id: parts.length, turn: turn.turn_index + 1, kind, title, input, output };
      parts.push(part);
      return part;
    };
    // A turn that is still running and has not reported a request yet keeps
    // showing the last one, unless something in it says that is out of date.
    const carried = latest;
    let reported = false;
    latest = null;
    why = null;
    for (const [model, usage] of Object.entries(turn.events?.findLast(event => event?.type === 'result')?.modelUsage || {})) {
      if (Number.isFinite(usage?.contextWindow) && usage.contextWindow > 0) windows[model] = usage.contextWindow;
    }
    if (turn.context_note) add('Notes', 'Dashboard note', turn.context_note);
    if (turn.prompt) add('Messages', 'You', turn.prompt);
    for (const event of turn.events || []) {
      if (!event) continue;
      const { type, message, item } = event;
      if (type === 'system' && event.subtype === 'compact_boundary' && !event.parent_tool_use_id) {
        latest = null;
        why = 'compacted';
        reported = true;
      }
      if (type === 'item.completed') {
        if (item?.type === 'agent_message') add('Messages', 'Codex', item.text);
        if (item?.type === 'command_execution') add('Shell', 'Command', item.command, item.aggregated_output);
      }
      if (type !== 'assistant' && type !== 'user') continue;

      // Claude can stream several content blocks with the same message id.
      // Never use the result event's cumulative usage as a window size.
      if (type === 'assistant' && !event.parent_tool_use_id) {
        const { usage, id, model } = message || {};
        const previous = id && seen.get(id);
        latest = previous || null;
        why = null;
        reported = true;
        if (Number.isFinite(usage?.input_tokens)) {
          const cached = usage.cache_read_input_tokens;
          const created = usage.cache_creation_input_tokens;
          const input = usage.input_tokens + (Number.isFinite(cached) ? cached : 0) + (Number.isFinite(created) ? created : 0);
          latest = Object.assign(previous || {}, {
            input, limit: windows[model] ?? null,
            cache: Number.isFinite(cached) && input > 0 ? cached / input : null,
          });
          if (!previous) requests.push(latest);
          if (id) seen.set(id, latest);
        }
      }
      const content = message?.content;
      for (const block of Array.isArray(content) ? content : [content]) {
        if (typeof block === 'string' || block?.type === 'text') {
          const text = typeof block === 'string' ? block : block.text;
          if (text) add('Messages', type === 'assistant' ? 'Claude Code' : 'You', text);
        } else if (['tool_use', 'server_tool_use'].includes(block?.type)) {
          const name = String(block.name || 'Tool');
          const kind = /^(Bash|Shell)$/i.test(name) ? 'Shell' : /(^|__)browser_/.test(name) ? 'Browser' : 'Tools';
          const part = add(kind, name.split('__').pop(), block.input);
          if (block.id) calls.set(block.id, part);
        } else if (block?.type === 'tool_result') {
          const part = calls.get(block.tool_use_id) || add('Tools', 'Tool result');
          part.output = toolResultText(block.content);
        }
      }
    }
    if (turn.dropped_events_count) {
      latest = null;
      why = 'dropped';
    } else if (!reported && isCodeSessionActive(turn)) latest = carried;
    if (!latest) why ||= 'unreported';
  }

  const groups = new Map();
  let total = 0;
  for (const part of parts) {
    part.tokens = estimateTokens(part.input) + estimateTokens(part.output);
    const hint = part.kind === 'Tools' || part.kind === 'Shell' || part.kind === 'Browser'
      ? summarizeToolInput(part.title, part.input) : part.input;
    part.summary = truncate(hint || part.output || '', 90);
    if (!groups.has(part.kind)) groups.set(part.kind, { kind: part.kind, tokens: 0, parts: [] });
    const group = groups.get(part.kind);
    group.parts.push(part);
    group.tokens += part.tokens;
    total += part.tokens;
  }
  // `latest` is only ever the current request. When that is not known, the
  // last request that did report usage is still worth showing, as such.
  const lastKnown = requests.at(-1) || null;
  const unknown = latest || !lastKnown ? null : why;
  return { latest, lastKnown, unknown, requests, total, parts, groups: [...groups.values()].sort((a, b) => b.tokens - a.tokens) };
}
