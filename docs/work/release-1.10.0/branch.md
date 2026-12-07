# Release 1.10.0 branch

- Branch: `release/1.10.0`
- Pull request: [#759](https://github.com/activeagents/activeagent/pull/759)
- Base: main commit `b1927fc9` (the #746 merge, tagged `v1.9.10`)
- Tag: `v1.10.0` on the merge commit of #759
- Ships: `activeagent` 1.10.0, `actionagent` 1.10.0 and
  `@activeagents/browser-sidecar` 1.10.0 from one tag

## What the branch merges

| Merge | Pull request | Head |
|-------|--------------|------|
| `48294a18` | #753 `delegation_budget` rates, timeout and policy | fork branch |
| `3e01f501` | #754 `anthropic_beta` sent to Anthropic and Bedrock | fork branch |
| `c8a5c56a` | #755 rule criteria scores between 0 and 1 | fork branch |
| `37ff6b89` | #756 `embed_with` switch starts from the new provider | fork branch |
| `1b961f4e` | #747 evaluation reports, scenario pages, suggested fixes to draft PR | `97ed9dd7` |
| `493afb71` | #748 feedback as a review signal, and #757 judge checked against people | `808bfc8e` |
| `386d761b` | #758 streamed parallel tool calls with a repeated `index` | fork branch |

Each pull request's own commits are kept, so merging this branch marks
them merged.

## Changes made on the branch

### Conflicts resolved in the merges

- `actionagent/test/evaluation_runner_service_test.rb` (#755 with #747):
  both added tests at the same place; both sets are kept.
- `actionagent/frontend/components/dashboard/EvaluationsView.jsx` (#747
  with #757): #747 dropped the `CopyMarkdownButton` import, #757 added
  `JudgeCalibration` next to it. Only `JudgeCalibration` is imported.
- `actionagent/app/assets/builds/action_agent.js` and `.css`: rebuilt from
  the merged source with `npm run build`.
- `test/dummy/db/schema.rb`: version 39, with the tables and columns of
  037, 038 and 039.

### Migration numbers

1.9.10 shipped the run leases as 036. #747 adds 037
`create_active_agent_evaluation_annotations` and 038
`link_draft_pull_requests_to_code_sessions`. #748's
`add_interaction_feedback_sources` was written as 036 and is 039 here; it
was renumbered on #748's own branch before this merge.

### Changelog

#758 had no changelog entry; one is added under `[1.10.0]`. Four of the
other fixes wrote their entries into the `[1.9.10]` section, which had
shipped. They are under `[1.10.0]`, and the `[1.9.10]` section is
byte-for-byte what `v1.9.10` carries.

### A test that assumed no provider credentials

`McpDashboardToolsTest` expected `evaluations_calibrate` to be refused for
lack of credentials. The dummy app's provider configuration has tokens
wherever its Rails credentials can be read, as in CI, so it was not
refused there. The assertion now runs under an empty provider
configuration, as `JudgeCalibrationTest` does. Fixed on #757's branch.

## Not in this release

- #741 (LiteLLM provider) and #738 (Morse provider): not yet reviewed.
- #708 (minitest 6.1): fails on Ruby 3.2 with Rails 7.

## Calibration and feedback review fixes

Branch `fix/1.10.0-calibration-and-feedback` targets `release/1.10.0` in
[#759](https://github.com/activeagents/activeagent/pull/759). It addresses
findings in [#757](https://github.com/activeagents/activeagent/pull/757)
and [#748](https://github.com/activeagents/activeagent/pull/748). The
release has no assigned GitHub milestone.

Calibration checks framework support and host judge routing before enqueue
and again on the worker. It pairs the current user input with the captured
completion and exposes an expired check for retry. The attention report ranks
and groups eligible traces before applying the display limit.

## After merge

Tag `v1.10.0` on the merge commit of #759. `release.yml` runs the
solid_agent integration, then publishes both gems, the npm package and the
sidecar image.
