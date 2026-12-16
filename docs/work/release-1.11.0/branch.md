# Release 1.11.0 branch

- Branch: `release/1.11.0`
- Base: main commit `79206119` (the #777 merge)
- Tag: `v1.11.0` on the merge commit of the release pull request
- Ships: `activeagent` 1.11.0, `actionagent` 1.11.0 and
  `@activeagents/browser-sidecar` 1.11.0 from one tag

## In this release

Already on main after 1.10.0: #769, #776, #777 and #784 (test only).

Merged on the branch, keeping each pull request's own commits:

| Pull request | Head |
|--------------|------|
| #763 daily analytics on the application's calendar day | `9bd46cd6` |
| #765 the calling action is restored after a tool call | `35c507a7` |
| #767 the scorecard uses the headline run | `9c5739bf` |

## Changes made on the branch

- `CHANGELOG.md`: #763, #765 and #767 each opened an `[Unreleased]`
  section, which conflicted. All entries are under `[1.11.0]`, with entries
  added for #769, #776 and #777, which had none.
- `docs/framework/feedback.md`: two lines that began with `<mount>` broke
  the VitePress build, so the docs site had not deployed since 2026-12-03.
  The fix is the one commit `b67065e7` makes on #788.
- Docs for the changed behaviour: tools (`strict`), OpenAI, Ollama
  (instructions role), callbacks (`only:` and tool calls) and dashboard
  (headline run).
- Version bumps in both gems and the browser sidecar. No new migrations.

## Moved to 1.12

Every other open pull request, including trace grading (#787), the prompt
caching helper (#774) and the host app's plan in the Billing tab (#790).

## After merge

Tag `v1.11.0` on the merge commit. `release.yml` runs the solid_agent
integration, then publishes both gems, the npm package and the sidecar
image. The push to main deploys the docs site.
