# Code session workspace

## Issue

Chat and a live sandbox compete for space. Reviewing request size previously meant leaving the conversation. On smaller screens the browser could fall below a long transcript. Exploration fixes also need a consistent way to inspect saved changes and the subset selected for a PR. No separate issue is linked.

## Milestone

Review covers Claude Code and Codex conversations, suggested evaluation fixes, checkout reviews and draft pull requests. Check keyboard and pointer resizing, independent scrolling, inspection of saved tool input and output, handoff, and small screens. No release milestone is assigned.

## Branch

`codex/session-workspace` starts from `fde88188a` of `activeagents/activeagent`. The engine includes its compiled dashboard assets. No migration, host configuration or new API is required.

## Pull request

[Draft PR #812](https://github.com/activeagents/activeagent/pull/812) targets `main`. The description includes seven screenshots of a synthetic library checkout. The screenshots live on `pr-assets/session-workspace` and stay outside the code diff. The description links them by commit, so keep that branch until the pull request is merged or closed: deleting it lets the commit be collected and the images stop loading.

## Review guide

- Open a code interaction. It opens on the chat alone; the side panel is opt-in, and the last view chosen is remembered. Drag the divider or focus it and use the arrow keys. Enter restores an even split. A narrow workspace switches between Chat, Context, Changes and Browser.
- Expand a group of tool calls. Compare its output with Context → Shell → a command. Raw includes only the recorded conversation parts the inspector can classify. It never requests a system prompt or private reasoning.
- The latest request uses reported input, cache reads and cache writes. The percentage requires a context limit the runner reported for that model, in this turn or an earlier one, so it shows while a turn is running. A running turn that has not reported a request yet keeps showing the last one. After a compaction, dropped events or a turn that reported no usage the current size is unknown: the meter then shows the last known request, dimmed, headed "Last known request", with the reason. A request with no cache measurement gets no cache rate. Session totals can span many requests. The transcript breakdown estimates saved content separately using roughly four characters per token. Clipped events and omitted instructions can make that estimate much smaller.
- Open Browser and take control. The viewer is connected only while the Browser view is shown, or while the person is driving: switching to Context mid-handoff keeps it connected and shows a return control, and leaving the Browser view while only watching disconnects it, on any width. Handing back preserves an existing draft.
- Check the shared diff in a session and in draft PR review. Check the same throughput chart in light and dark modes. The interaction and trace meters share peak selection and agent colors.

## Changes and full screen

- Select Changes or use View diff under a completed turn. The snapshot runs from the checkout base through that turn. Check the earlier turn in the picker. The session endpoint loads the patch on demand. A truncated snapshot is marked partial.
- From a finding's evaluation, open Draft PR or Track fix. Compare the saved checkout patch with the current files in the draft dialog. The draft viewer includes only selected, eligible files, and shows all of them one under another; choosing a file scrolls to it. A binary file says its size and that it is published as it is. Changing the filter, file or comparison mode leaves the submitted paths and digests alone.
- File search matches the path. Previous and next step through matches. Unified and side-by-side layouts show line numbers. Combined merge hunks stay unified. Binary files have no text preview. A rename is marked R, and a path git quoted (a non-ASCII name, say) is shown as it is on disk.
- Once published, View PR changes on GitHub opens the current upstream comparison. The saved checkout may contain other files or predate later commits.
- The expand control fills the screen with the current panel. The button or Escape exits. Where the browser denies native full screen the panel fills the available viewport. Full screen from the one-view layout keeps that layout while expanded, in a narrow window on a wide screen too. Confirm a draft remains open and the browser handoff survives.

## Review round 1

Findings from the first review of the draft, and what changed for each:

| Finding | Change |
|---|---|
| Full screen left at once in a narrow window on a wide screen | The one-view layout is kept while its full-screen control is expanded |
| The context meter went blank at the start of every turn | The last reported request and context limit carry into a running turn |
| The meter still went blank after a compaction, dropped events or an unreported turn | It shows the last known request, marked as such, with why the current size is unknown |
| The hidden browser viewer stayed connected | It is mounted only while shown or while the person is driving |
| Shared button styles changed outside the workspace | Take over / Hand back are blue again; Integrations buttons keep their size and corners |
| The draft dialog showed one file at a time | Every selected file is stacked; the binary note has its size and wording back |
| Renames read as M; quoted paths were not unquoted | `renamed` status (R) and git's path quoting are parsed |
| Request history was hover-only | The bars are a slider: arrow keys, Home/End, and tap |
| A non-JSON error in Changes showed the parser's message | It says "Could not load changes." |
| The side panel opened by default on wide screens | It is opt-in again |

The rebuilt `action_agent.js` and `action_agent.css` will conflict with any other open dashboard pull request: whichever merges second rebuilds them.

## Review round 2

After scrolling down a stacked draft, selecting the same file again left the viewer at a different patch. File navigation now jumps directly to the selected header, even on repeat clicks. Scrolling updates the current file without changing which paths will be published. Filtering starts the stack at the first match. Check this with several patches taller than the review pane, then repeat in full screen.

## Verification

The engine build and 857 frontend tests passed, including a workspace mounted in jsdom (`test/codeWorkspace.test.mjs`). Local Chromium checks used synthetic responses, including a simulated browser transport, nested fix and draft review, narrow-screen file selection and fullscreen fallback. Verify a live authenticated sandbox and actual provider usage events before rollout.
