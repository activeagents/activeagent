# Code session workspace

## Issue

Chat and a live sandbox compete for space. Reviewing request size previously meant leaving the conversation. On smaller screens the browser could fall below a long transcript. This is a local design task with no linked issue.

## Milestone

First review covers the code conversation route for Claude Code and Codex. Check keyboard and pointer resizing, independent scrolling, inspection of saved tool input and output, handoff, and small screens. No release milestone is assigned.

## Branch

`codex/session-workspace` starts from `fde88188a` of `activeagents/activeagent`. The engine includes its compiled dashboard assets. No migration, host configuration or new API is required.

## Pull request

Local review only. No PR opened.

## Review guide

- Open a code interaction. Drag the divider or focus it and use the arrow keys. Enter restores an even split. A narrow workspace switches between Chat, Context and Browser.
- Expand a group of tool calls. Compare its output with Context → Shell → a command. Raw includes only the recorded conversation parts the inspector can classify. It never requests a system prompt or private reasoning.
- The latest request uses reported input, cache reads and cache writes. The percentage requires a matching reported context limit. A request with no cache measurement gets no cache rate. Session totals can span many requests. The transcript breakdown estimates saved content separately using roughly four characters per token. Clipped events and omitted instructions can make that estimate much smaller.
- Open Browser and take control. Switching to Context keeps the viewer connected and shows a return control. Handing back preserves an existing draft. Closing the side panel while watching disconnects the viewer unless the person is driving.
- Check the shared diff in a session and in draft PR review. Check the same throughput chart in light and dark modes. The interaction and trace meters share peak selection and agent colors.

## Verification

The engine build and 840 frontend tests passed. Local Chromium checks used synthetic responses, including a simulated browser transport. Verify a live authenticated sandbox and actual provider usage events before rollout.
