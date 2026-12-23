# Code session workspace

## Issue

Chat and a live sandbox compete for space. Reviewing request size previously meant leaving the conversation. On smaller screens the browser could fall below a long transcript. Exploration fixes also need a consistent way to inspect saved changes and the subset selected for a PR. No separate issue is linked.

## Milestone

Review covers Claude Code and Codex conversations, suggested evaluation fixes, checkout reviews and draft pull requests. Check keyboard and pointer resizing, independent scrolling, inspection of saved tool input and output, handoff, and small screens. No release milestone is assigned.

## Branch

`codex/session-workspace` starts from `fde88188a` of `activeagents/activeagent`. The engine includes its compiled dashboard assets. No migration, host configuration or new API is required.

## Pull request

[Draft PR #812](https://github.com/activeagents/activeagent/pull/812) targets `main`. The description includes seven screenshots of a synthetic library checkout. The screenshots live on `pr-assets/session-workspace` and stay outside the code diff.

## Review guide

- Open a code interaction. Drag the divider or focus it and use the arrow keys. Enter restores an even split. A narrow workspace switches between Chat, Context, Changes and Browser.
- Expand a group of tool calls. Compare its output with Context → Shell → a command. Raw includes only the recorded conversation parts the inspector can classify. It never requests a system prompt or private reasoning.
- The latest request uses reported input, cache reads and cache writes. The percentage requires a matching reported context limit. A request with no cache measurement gets no cache rate. Session totals can span many requests. The transcript breakdown estimates saved content separately using roughly four characters per token. Clipped events and omitted instructions can make that estimate much smaller.
- Open Browser and take control. Switching to Context keeps the viewer connected and shows a return control. Handing back preserves an existing draft. Closing the side panel while watching disconnects the viewer unless the person is driving.
- Check the shared diff in a session and in draft PR review. Check the same throughput chart in light and dark modes. The interaction and trace meters share peak selection and agent colors.

## Changes and full screen

- Select Changes or use View diff under a completed turn. The snapshot runs from the checkout base through that turn. Check the earlier turn in the picker. The session endpoint loads the patch on demand. A truncated snapshot is marked partial.
- From a finding's evaluation, open Draft PR or Track fix. Compare the saved checkout patch with the current files in the draft dialog. The draft viewer includes only selected, eligible files. Changing the filter, file or comparison mode leaves the submitted paths and digests alone.
- File search matches the path. Previous and next step through matches. Unified and side-by-side layouts show line numbers. Combined merge hunks stay unified. Binary files have no text preview.
- Once published, View PR changes on GitHub opens the current upstream comparison. The saved checkout may contain other files or predate later commits.
- The expand control fills the screen with the current panel. The button or Escape exits. Where the browser denies native full screen the panel fills the available viewport. Confirm a draft remains open and the browser handoff survives.

## Verification

The engine build and 845 frontend tests passed. Local Chromium checks used synthetic responses, including a simulated browser transport, nested fix and draft review, narrow-screen file selection and fullscreen fallback. Verify a live authenticated sandbox and actual provider usage events before rollout.
