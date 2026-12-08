# Release 1.9.10 branch

- Branch: `release/1.9.10`
- Pull request: [#746](https://github.com/activeagents/activeagent/pull/746)
- Milestone: `1.9.10`
- Base: main commit `897b8b41` (the #745 merge)
- Tag: `v1.9.10` on the merge commit of #746
- Ships: `activeagent` 1.9.10, `actionagent` 1.9.10 and
  `@activeagents/browser-sidecar` 1.9.10 from one tag

## Commits

| Commit | Purpose |
|--------|---------|
| `a083aec0` | Version bumps and the dated 1.9.10 changelog heading |
| _(next)_ | Run lease migration renumbered 033 -> 036; `activeagents-telemetry` floor raised to 0.4; these notes |

## Two changes made on the branch before the tag

### The run lease migration is 036, not 033

1.9.9 shipped migrations 034 and 035 and left 033 free. The run leases
(#674) then took 033. The install generator emits numbered templates in
number order and skips any whose name `db/migrate` already holds, so:

- a fresh 1.9.10 install would have run 033, 034, 035;
- an install upgraded from 1.9.9 already ran 034 and 035, and runs the
  leases after them.

The three migrations touch different tables, so both orders reach the same
schema, but two installs of one version should not migrate in different
orders. The template (and the dummy app's copy) is now
`036_add_agent_run_execution_leases`. The generator matches by migration
name, never by number, so an app that installed the migration from `main`
while it was 033 is not given a second copy. 033 stays unused.

`install_generator_test.rb` gains a test that a fresh install emits the
leases after `add_catalog_pass_bars`.

### `activeagents-telemetry` is `~> 0.4`

The gemspec allowed `~> 0.1`. OTLP ingest, this release's headline, needs
0.4 (published 2026-12-02); under an older telemetry gem the endpoint
answered 415. A host whose lock held 0.3.x would have upgraded to 1.9.10
and kept that 415 until someone also updated telemetry. With the floor at
0.4, `bundle update activeagent` brings it in.

Nothing published conflicts: the only other dependent is
`activeagents-telemetry-ruby_llm` 0.4.0, which asks for `~> 0.3`.

The 415 guard in `Api::TracesController#create_from_otlp` and the matching
skip in `otlp_ingest_test.rb` are left in place. They can no longer be
reached through a resolved bundle and can go in a later cleanup.

## Not changed, but seen

Re-running `action_agent:install --skip` on an app that was installed fresh
emits `add_agent_id_to_active_agent_telemetry_traces`, because the
generator reads an existing `create_active_agent_telemetry_traces` as a
pre-engine install. The migration is guarded and changes nothing on such an
app. It predates this release (the same happens re-running 1.9.9's
generator) and is left for a follow-up.

## After merge

Tag `v1.9.10` on the merge commit. `release.yml` runs the solid_agent
integration, then publishes both gems, the npm package and the sidecar
image.
