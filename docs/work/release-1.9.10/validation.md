# Release 1.9.10 validation

## CI

All 19 checks passed on `a083aec0`, the version-bump commit: the Ruby and
Rails matrix, the `openai` 0.34 to 1.x and `anthropic` 1.12 to 2 gemfiles,
RubyLLM 1 and 2, both solid_agent integration jobs, the dashboard frontend,
the browser sidecar and lint. The commit that renumbers the lease migration
and raises the telemetry floor is gated on the same checks before the tag.

## Local suite

Ruby 4.0.10, `gemfiles/rails8.gemfile` (Rails 8.1.4.1,
activeagents-telemetry 0.4.0), with the placeholder keys from `.env.test`:

    4735 runs, 24134 assertions, 0 failures, 5 errors, 30 skips

The 5 errors are `RubyLLMIntegrationTest`, which reaches the live OpenAI
API and is refused the placeholder key (`Incorrect API key provided:
test-ope***-key`). None is release content. Without `.env.test` (a fresh
worktree has none, the file is untracked) the same run reports 254 errors,
every one `Missing credentials ... OPENAI_API_KEY`.

`install_generator_test.rb`, `run_lease_test.rb` and `otlp_ingest_test.rb`:
0 failures, 0 errors, 0 skips. The OTLP tests no longer skip, since the
bundle now resolves telemetry 0.4.0.

RuboCop on the changed Ruby files: no offenses.

## Upgrade path: a 1.9.9 host to this branch

Run by hand against throwaway Rails 8.1.4.1 apps on SQLite.

1. **A host on the published 1.9.9 gems.** `activeagent` and `actionagent`
   1.9.9 from RubyGems, lock pinned to activeagents-telemetry 0.3.2 (what a
   1.9.9 install resolved before 0.4.0 was published).
   `action_agent:install` and `db:migrate` ran 29 migrations, the last two
   `add_catalog_product_criteria` and `add_catalog_pass_bars`. One agent
   run was left `running`.
2. **Gems upgraded, migration not yet run.** Gemfile pointed at this
   branch, `bundle update activeagent actionagent`: both at 1.9.10 and
   telemetry moved 0.3.2 -> 0.4.0 without being named. The app boots;
   `AgentRun.execution_leases?` is false, `lease_attributes` is `{}`,
   `expire_lost!` returns 0, and the running run reads as before.
3. **`action_agent:install --skip`, then `db:migrate`.** The generator
   emitted `add_agent_run_execution_leases` (and the guarded
   `add_agent_id_to_active_agent_telemetry_traces`, see branch.md), both
   migrated, none left down. `db:rollback` and `db:migrate` reverse and
   reapply the lease migration.
4. **Leases after the migration.** `execution_leases?` is true and
   `ActiveAgents::Telemetry::OTLP` is defined. The run started before the
   upgrade has no token and is still `running` after `expire_lost!` with
   the clock ten years on. A newly leased run expires in 30 minutes, renews,
   is not lost now, and is failed as lost once its lease has run out, with
   the worker-lost message in `error_message`.
5. **Against a fresh install.** A new app installed from this branch runs
   30 migrations ending `add_catalog_product_criteria`,
   `add_catalog_pass_bars`, `add_agent_run_execution_leases`: the order the
   upgraded host ran them in. The two `db/schema.rb` files are identical
   apart from the version line.

Not covered: PostgreSQL and MySQL hosts (the migration is two `add_column`
calls and one `add_index`, with no adapter-specific code), and a
multi-tenant install.
