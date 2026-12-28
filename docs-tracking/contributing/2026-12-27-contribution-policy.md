# Contribution policy: no new providers

Branch: `contribution-policy`

## What changed

- `AGENTS.md`: new "What this repository accepts" section (no new provider
  classes, no vendor-specific MCP catalog entries, what a bug fix needs) and
  "Working conventions" (live trials on OpenRouter or Ollama Cloud, provider
  keys, tracking notes, where run output goes). A note on "Adding a New
  Provider" says it is for maintainers.
- `AGENTS.md`: "Reviewing and merging pull requests", written from the
  community review rounds of 2026-12-25 and 2026-12-27: existing fixes,
  pull requests with no checks, dependency breakage, the changelog conflict,
  the dashboard bundle, and unreadable tool arguments.
- `CONTRIBUTING.md`: "What we accept", with the custom-host snippet, and the
  changelog step. Also fixes a heading that had run into the linting list.
- `README.md`: one sentence on the provider feature line.

## Why

Provider pull requests for OpenAI-compatible services keep arriving (#741,
#782, #817, #829) and each got the same answer. Writing it down means
contributors see it before they do the work.

## Pull requests closed under it

#741, #782, #817 and #829 for providers, and #803 for the MCP catalog.

## Not covered

Providers of this kind that already ship (`atlas_cloud`, `cheaper_inference`,
`opper`, `requesty`, `runcrate`) and the `parallel` entry already in
`MCPCatalog` are left as they are.

## Checked

Documentation only; no code or tests changed. The new text was read against
the code by three reviewers (facts, consistency with the other docs, public
suitability); eight confirmed findings were fixed, among them the config
snippet's missing environment key and a README link with the wrong case.
