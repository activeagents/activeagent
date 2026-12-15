# frozen_string_literal: true

require "test_helper"
require "rails/generators/test_case"
require "generators/action_agent/install_generator"

# The migrations action_agent:install emits. A fresh install gets every
# migration the engine's models need, with columns added after the dashboard
# tables shipped carried by the create-table migration. Re-running it on an
# install from before a table or column shipped adds just what is missing,
# as a guarded upgrade for a column.
class ActionAgentInstallGeneratorTest < Rails::Generators::TestCase
  tests ActionAgent::InstallGenerator
  destination Rails.root.join("tmp/generators/action_agent_install")
  setup :prepare_destination

  EARLIER_MIGRATIONS = %w[
    create_active_agent_telemetry_traces
    add_agent_id_to_active_agent_telemetry_traces
    add_agent_releases
    create_active_agent_dashboard_tables
    create_active_agent_evaluation_scenarios
  ].freeze

  # The numbered migration templates the engine ships, as
  # [template path, migration name] pairs.
  NUMBERED = ActionAgent::InstallGenerator.numbered_migrations.freeze

  test "a fresh install creates evaluation runs with the report identity and emits the upgrade after them" do
    run_generator [ "--skip-routes" ]

    assert_migration "db/migrate/create_active_agent_dashboard_tables.rb" do |content|
      assert_match(/t\.string :external_tenant, \*\*exact_collation\n\s+t\.string :external_run_id, \*\*exact_collation\n\s+t\.string :external_report_digest/, content)
      assert_match(/t\.index \[ :external_tenant, :external_run_id \], unique: true/, content)
    end
    assert_migration "db/migrate/add_evaluation_report_identity.rb"
    assert_operator migration_version("add_evaluation_report_identity"), :>, migration_version("create_active_agent_dashboard_tables"),
      "the upgrade must run after the table it alters exists"
  end

  # add_agent_releases is emitted before the dashboard tables, so on a fresh
  # install it finds none of them and the create-table migration has to carry
  # what it would have added.
  test "a fresh install creates the release columns with the dashboard tables" do
    run_generator [ "--skip-routes" ]

    assert_migration "db/migrate/create_active_agent_dashboard_tables.rb" do |content|
      tables = content.split(/^\s+create_table /).to_h { |block| [ block[/\A"\#\{prefix\}(\w+)"/, 1], block ] }
      assert_match(/t\.string :release_digest/, tables["agents"])
      assert_match(/t\.string :release_digest\n\s+t\.string :revision/, tables["agent_versions"])
      assert_match(/t\.index \[ :agent_id, :release_digest \]/, tables["agent_versions"])
      %w[agent_runs evaluation_runs].each do |table|
        assert_match(/t\.bigint :agent_version_id/, tables[table], "#{table} records the version it ran under")
        assert_match(/t\.index :agent_version_id/, tables[table])
      end
    end
  end

  test "an install whose tables predate published reports gets the release repair and the identity upgrade" do
    FileUtils.mkdir_p(File.join(destination_root, "db/migrate"))
    EARLIER_MIGRATIONS.each_with_index do |name, index|
      File.write(File.join(destination_root, "db/migrate/2025010100000#{index}_#{name}.rb"), "")
    end

    run_generator [ "--skip-routes" ]

    assert_migration "db/migrate/ensure_agent_release_columns.rb"
    assert_migration "db/migrate/add_evaluation_report_identity.rb"
    assert_migration "db/migrate/add_provider_key_api_key.rb"
    assert_migration "db/migrate/create_active_agent_github_connections.rb"
    assert_migration "db/migrate/create_active_agent_code_sessions.rb"
    assert_migration "db/migrate/add_code_session_runner.rb"
    assert_equal EARLIER_MIGRATIONS.size + 6 + NUMBERED.size, Dir[File.join(destination_root, "db/migrate/*.rb")].size
  end

  test "a fresh install emits the Claude Code sessions table with the dashboard's" do
    run_generator [ "--skip-routes" ]

    assert_migration "db/migrate/create_active_agent_dashboard_tables.rb"
    assert_migration "db/migrate/create_active_agent_github_connections.rb"
    assert_migration "db/migrate/create_active_agent_code_sessions.rb" do |migration|
      assert_match(/class CreateActiveAgentCodeSessions < ActiveRecord::Migration\[\d+\.\d+\]/, migration)
      assert_match(/create_table "\#{prefix}code_sessions"/, migration)
      assert_match(/t\.bigint :sandbox_session_id, null: false/, migration)
    end
  end

  test "an install that predates code sessions gets the table and runner upgrade" do
    migrate = File.join(destination_root, "db/migrate")
    FileUtils.mkdir_p(migrate)
    installed = EARLIER_MIGRATIONS + %w[
      ensure_agent_release_columns add_evaluation_report_identity add_provider_key_api_key
      create_active_agent_github_connections
    ]
    installed.each_with_index do |name, index|
      File.write(File.join(migrate, format("202501010000%02d_%s.rb", index, name)), "# already installed\n")
    end

    run_generator [ "--skip-routes" ]

    assert_migration "db/migrate/create_active_agent_code_sessions.rb"
    emitted = Dir.children(migrate).reject { |file| file.start_with?("202501010000") }
    assert_migration "db/migrate/add_code_session_runner.rb"
    assert_equal 2 + NUMBERED.size, emitted.size, "only the missing migrations are emitted: #{emitted.inspect}"
    assert_equal 1, Dir.glob(File.join(migrate, "*_create_active_agent_github_connections.rb")).size
  end

  test "an install that has the Claude Code sessions table is not given a second one" do
    run_generator [ "--skip-routes" ]

    run_generator [ "--skip-routes" ]

    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*_create_active_agent_code_sessions.rb")).size
    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*_add_code_session_runner.rb")).size
    assert_operator migration_version("add_code_session_runner"), :>, migration_version("create_active_agent_code_sessions")
  end

  test "a traces-only install has no evaluation runs to alter" do
    run_generator [ "--skip-routes", "--traces-only" ]

    assert_no_migration "db/migrate/add_evaluation_report_identity.rb"
    assert_no_migration "db/migrate/ensure_agent_release_columns.rb"
  end

  test "the upgrade is a no-op against a table that already has the identity" do
    run_generator [ "--skip-routes" ]
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/add_evaluation_report_identity.rb")))

    ActiveRecord::Migration.suppress_messages { namespace::AddEvaluationReportIdentity.new.migrate(:up) }

    connection = ActiveRecord::Base.connection
    table = ActionAgent::EvaluationRun.table_name
    assert connection.index_exists?(table, [ :external_tenant, :external_run_id ], unique: true)
    assert_equal %w[external_report_digest external_run_id external_tenant],
      connection.columns(table).map(&:name).grep(/\Aexternal_/).sort
  end

  test "a fresh install emits the release repair after the dashboard tables" do
    run_generator [ "--skip-routes" ]

    assert_operator migration_version("ensure_agent_release_columns"), :>, migration_version("create_active_agent_dashboard_tables")
  end

  # An install generated fresh while add_agent_releases ran ahead of its
  # tables, here also under a custom prefix: the tables exist without any
  # release column. Built under a probe prefix so the dummy's own tables are
  # left alone.
  test "the release repair adds every missing release column, under the configured table prefix" do
    run_generator [ "--skip-routes" ]
    with_bare_tables("release_repair_probe_") do |connection, prefix|
      run_migration("ensure_agent_release_columns", :EnsureAgentReleaseColumns)
      run_migration("ensure_agent_release_columns", :EnsureAgentReleaseColumns)

      assert_release_columns(connection, prefix)
    end
  end

  test "add_agent_releases reads the configured table prefix" do
    run_generator [ "--skip-routes" ]
    with_bare_tables("release_prefix_probe_") do |connection, prefix|
      run_migration("add_agent_releases", :AddAgentReleases)

      assert_release_columns(connection, prefix)
    end
  end

  test "a fresh install emits every shipped numbered template after the dashboard tables" do
    run_generator [ "--skip-routes" ]

    NUMBERED.each do |_template, name|
      assert_migration "db/migrate/#{name}.rb"
      assert_operator migration_version(name), :>, migration_version("add_code_session_runner"),
        "#{name} must run after every migration emitted before the numbered templates"
    end
    assert_equal NUMBERED.map(&:last).uniq.size, NUMBERED.size, "two numbered templates share a migration name"
    numbers = NUMBERED.map { |template, _name| File.basename(template)[0, 3] }
    assert_equal numbers.uniq.size, numbers.size, "two numbered templates share a number"
  end

  test "a fresh install emits the explorations table after the projects it refers to" do
    run_generator [ "--skip-routes" ]

    assert_migration "db/migrate/create_active_agent_explorations.rb" do |content|
      assert_match(/class CreateActiveAgentExplorations < ActiveRecord::Migration\[\d+\.\d+\]/, content)
      assert_match(/create_table "\#\{prefix\}explorations"/, content)
      %w[project_id evaluation_id agent_run_id sandbox_session_id session_recording_id account_id user_id].each do |column|
        assert_match(/t\.bigint :#{column}/, content)
      end
      %w[budget usage candidates].each { |column| assert_match(/t\.column :#{column}, json_type, \*\*json_default/, content) }
    end
    assert_operator migration_version("create_active_agent_explorations"), :>, migration_version("create_active_agent_projects")
  end

  test "every migration a fresh install emits is one a project's install pull request publishes, by name" do
    run_generator [ "--skip-routes" ]

    pattern = ActionAgent::ProjectInstallPullRequest.new(ActionAgent::Project.new(name: "Shop")).allowlist.grep(Regexp).sole
    emitted = Dir[File.join(destination_root, "db/migrate/*.rb")].map { |path| "db/migrate/#{File.basename(path)}" }
    assert_operator emitted.size, :>, NUMBERED.size
    emitted.each { |path| assert_match pattern, path }
  end

  test "numbered templates are emitted in number order, with their ERB rendered" do
    with_numbered_templates(
      "002_add_widget_color.rb.erb" => numbered_template("AddWidgetColor"),
      "001_create_widgets.rb.erb" => numbered_template("CreateWidgets"),
      "010_add_widget_size.rb.erb" => numbered_template("AddWidgetSize")
    ) do
      run_generator [ "--skip-routes" ]
    end

    assert_migration "db/migrate/create_widgets.rb" do |content|
      assert_match(/class CreateWidgets < ActiveRecord::Migration\[\d+\.\d+\]/, content)
    end
    versions = %w[create_widgets add_widget_color add_widget_size].map { |name| migration_version(name) }
    assert_equal versions.sort, versions, "emitted in NNN order"
    assert_operator versions.first, :>, migration_version("create_active_agent_dashboard_tables")
  end

  # Run under a probe prefix so the dummy's own tables are left alone.
  test "the recording events migration creates its table and recording columns under the configured prefix, and reverses" do
    run_generator [ "--skip-routes" ]
    connection = ActiveRecord::Base.connection
    prefix = "recording_events_probe_"
    connection.create_table("#{prefix}session_recordings", force: true) { |t| t.string :name }
    ActionAgent.table_name_prefix = prefix
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/create_active_agent_recording_events.rb")))
    migration = namespace::CreateActiveAgentRecordingEvents.new

    ActiveRecord::Migration.suppress_messages { migration.migrate(:up) }

    assert connection.index_exists?("#{prefix}recording_events", [ :session_recording_id, :occurred_from, :batch_index ])
    %i[agent_context_id source ingest_token_digest ingest_token_expires_at event_count event_bytes dropped_event_count].each do |column|
      assert connection.column_exists?("#{prefix}session_recordings", column), column
    end
    assert connection.index_exists?("#{prefix}session_recordings", :ingest_token_digest, unique: true)

    ActiveRecord::Migration.suppress_messages { migration.migrate(:down) }

    assert_not connection.table_exists?("#{prefix}recording_events")
    assert_not connection.column_exists?("#{prefix}session_recordings", :source)
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection&.drop_table("#{prefix}recording_events", if_exists: true)
    connection&.drop_table("#{prefix}session_recordings", if_exists: true)
  end

  test "the browser migration adds the browser columns to sandbox sessions under the configured prefix, and reverses" do
    run_generator [ "--skip-routes" ]
    connection = ActiveRecord::Base.connection
    prefix = "browser_probe_"
    connection.create_table("#{prefix}sandbox_sessions", force: true) { |t| t.string :session_id }
    ActionAgent.table_name_prefix = prefix
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/add_browser_to_active_agent_sandbox_sessions.rb")))
    migration = namespace::AddBrowserToActiveAgentSandboxSessions.new
    columns = %i[browser_mode browser_status browser_mcp_url browser_live_url browser_token browser_started_at]

    ActiveRecord::Migration.suppress_messages { migration.migrate(:up) }

    columns.each { |column| assert connection.column_exists?("#{prefix}sandbox_sessions", column), column }
    assert_equal :text, connection.columns("#{prefix}sandbox_sessions").find { |column| column.name == "browser_token" }.type

    ActiveRecord::Migration.suppress_messages { migration.migrate(:down) }

    columns.each { |column| assert_not connection.column_exists?("#{prefix}sandbox_sessions", column), column }
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection&.drop_table("#{prefix}sandbox_sessions", if_exists: true)
  end

  test "scoring lease columns install under a custom prefix and reverse" do
    run_generator [ "--skip-routes" ]
    connection = ActiveRecord::Base.connection
    prefix = "scoring_probe_"
    table = "#{prefix}evaluation_scenario_results"
    connection.create_table(table, force: true)
    ActionAgent.table_name_prefix = prefix
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/add_evaluation_scoring_leases.rb")))
    migration = namespace::AddEvaluationScoringLeases.new

    ActiveRecord::Migration.suppress_messages { migration.migrate(:up) }
    assert connection.column_exists?(table, :scoring_token, :string)
    assert connection.column_exists?(table, :scoring_expires_at, :datetime)
    ActiveRecord::Migration.suppress_messages { migration.migrate(:down) }
    assert_not connection.column_exists?(table, :scoring_token)
    assert_not connection.column_exists?(table, :scoring_expires_at)
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection&.drop_table(table, if_exists: true) if table
  end

  test "run lease columns and their index install under a custom prefix and reverse" do
    run_generator [ "--skip-routes" ]
    connection = ActiveRecord::Base.connection
    prefix = "lease_probe_"
    table = "#{prefix}agent_runs"
    connection.create_table(table, force: true) { |t| t.integer :status }
    ActionAgent.table_name_prefix = prefix
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/add_agent_run_execution_leases.rb")))
    migration = namespace::AddAgentRunExecutionLeases.new

    ActiveRecord::Migration.suppress_messages { migration.migrate(:up) }
    assert connection.column_exists?(table, :execution_token, :string)
    assert connection.column_exists?(table, :execution_expires_at, :datetime)
    assert connection.index_exists?(table, [ :status, :execution_expires_at ], name: "index_#{prefix}agent_runs_on_status_and_lease")
    ActiveRecord::Migration.suppress_messages { migration.migrate(:down) }
    assert_not connection.column_exists?(table, :execution_token)
    assert_not connection.column_exists?(table, :execution_expires_at)
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection&.drop_table(table, if_exists: true) if table
  end

  # 034 and 035 shipped in 1.9.9, before the run leases did. An install
  # upgraded from 1.9.9 therefore runs them first, and a fresh install must
  # too, or the two would migrate in different orders.
  test "a fresh install emits the run leases after the 1.9.9 migrations, as an upgrade from 1.9.9 does" do
    run_generator [ "--skip-routes" ]
    fresh = migration_version("add_agent_run_execution_leases")
    assert_operator fresh, :>, migration_version("add_catalog_pass_bars")

    FileUtils.rm(migration_file_name("db/migrate/add_agent_run_execution_leases.rb"))
    run_generator [ "--skip-routes" ]
    assert_operator migration_version("add_agent_run_execution_leases"), :>, migration_version("add_catalog_pass_bars")
  end

  test "files in the numbered template directory that break the naming convention are not emitted" do
    with_numbered_templates(
      "001_create_widgets.rb.erb" => numbered_template("CreateWidgets"),
      "7_misnumbered.rb.erb" => numbered_template("Misnumbered"),
      "002_Capitalized.rb.erb" => numbered_template("Capitalized"),
      "003_no_extension.rb" => numbered_template("NoExtension"),
      "README.md" => "notes\n"
    ) do
      run_generator [ "--skip-routes" ]
    end

    assert_migration "db/migrate/create_widgets.rb"
    emitted = Dir.children(File.join(destination_root, "db/migrate")).map { |file| file.sub(/\A\d+_/, "") }
    assert_empty emitted & %w[misnumbered.rb Capitalized.rb capitalized.rb no_extension.rb README.md]
  end

  test "a numbered migration the app already has is not emitted again" do
    migrate = File.join(destination_root, "db/migrate")
    FileUtils.mkdir_p(migrate)
    File.write(File.join(migrate, "20250101000000_create_widgets.rb"), "# already installed\n")

    with_numbered_templates(
      "001_create_widgets.rb.erb" => numbered_template("CreateWidgets"),
      "002_add_widget_color.rb.erb" => numbered_template("AddWidgetColor")
    ) do
      run_generator [ "--skip-routes" ]
      run_generator [ "--skip-routes" ]
    end

    assert_equal [ "20250101000000_create_widgets.rb" ], Dir.glob("*_create_widgets.rb", base: migrate)
    assert_equal 1, Dir.glob("*_add_widget_color.rb", base: migrate).size
  end

  test "a traces-only install emits no numbered template" do
    with_numbered_templates("001_create_widgets.rb.erb" => numbered_template("CreateWidgets")) do
      run_generator [ "--skip-routes", "--traces-only" ]
    end

    assert_no_migration "db/migrate/create_widgets.rb"
  end

  test "the provider key scope migration ships on a fresh install and on an upgrade" do
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/add_provider_key_scope.rb" do |content|
      assert_match(/class AddProviderKeyScope < ActiveRecord::Migration\[\d+\.\d+\]/, content)
    end
    assert_operator migration_version("add_provider_key_scope"), :>, migration_version("create_active_agent_dashboard_tables")

    prepare_destination
    migrate = File.join(destination_root, "db/migrate")
    FileUtils.mkdir_p(migrate)
    (EARLIER_MIGRATIONS + %w[add_provider_key_api_key create_active_agent_github_connections create_active_agent_code_sessions
                             add_code_session_runner ensure_agent_release_columns add_evaluation_report_identity])
      .each_with_index { |name, index| File.write(File.join(migrate, format("20250101%06d_%s.rb", index, name)), "# installed\n") }
    run_generator [ "--skip-routes" ]

    assert_equal 1, Dir.glob("*_add_provider_key_scope.rb", base: migrate).size
  end

  test "the provider key scope migration scopes existing keys to the organization and indexes the scope" do
    run_generator [ "--skip-routes" ]
    with_provider_keys_table("scope_probe_") do |connection, table|
      connection.execute("INSERT INTO #{table} (provider, credential, account_id) VALUES ('openai', 'x', 1), ('openai', 'y', 2)")

      run_migration("add_provider_key_scope", :AddProviderKeyScope)
      run_migration("add_provider_key_scope", :AddProviderKeyScope)

      assert_equal %w[organization organization], connection.select_values("SELECT scope_key FROM #{table}")
      assert connection.column_exists?(table, :set_by_id)
      assert connection.index_exists?(table, %i[account_id scope_key provider], unique: true)
    end
  end

  test "the provider key scope migration stops on duplicate keys and names them" do
    run_generator [ "--skip-routes" ]
    with_provider_keys_table("scope_duplicate_probe_") do |connection, table|
      connection.execute("INSERT INTO #{table} (id, provider, credential, account_id) VALUES " \
                         "(11, 'openai', 'x', 7), (12, 'openai', 'y', 7), (13, 'anthropic', 'z', 7), (14, 'openai', 'w', 8)")

      error = assert_raises(ActiveRecord::MigrationError) { run_migration("add_provider_key_scope", :AddProviderKeyScope) }

      assert_match(/account_id 7, provider openai, scope organization: ids 11, 12/, error.message)
      assert_no_match(/anthropic|account_id 8/, error.message)
      assert_not connection.column_exists?(table, :scope_key), "nothing changes until the duplicates are resolved"
    end
  end

  test "rolling the provider key scope migration back is refused while personal keys exist" do
    run_generator [ "--skip-routes" ]
    with_provider_keys_table("scope_rollback_probe_") do |connection, table|
      run_migration("add_provider_key_scope", :AddProviderKeyScope)
      connection.execute("INSERT INTO #{table} (id, provider, credential, account_id, scope_key) VALUES (21, 'openai', 'x', 1, 'user:5')")

      error = assert_raises(ActiveRecord::IrreversibleMigration) { run_migration("add_provider_key_scope", :AddProviderKeyScope, :down) }
      assert_match(/personal keys \(ids 21\)/, error.message)

      connection.execute("DELETE FROM #{table}")
      run_migration("add_provider_key_scope", :AddProviderKeyScope, :down)
      assert_not connection.column_exists?(table, :scope_key)
    end
  end

  test "the GitHub App installations migration makes installation_id unique and links sandbox sessions to a row" do
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/add_github_app_installations.rb"
    prefix = "github_app_probe_"
    connection = ActiveRecord::Base.connection
    connection.create_table("#{prefix}sandbox_sessions", force: true) { |t| t.string :session_id }
    ActionAgent.table_name_prefix = prefix

    run_migration("add_github_app_installations", :AddGithubAppInstallations)

    assert connection.index_exists?("#{prefix}github_installations", :installation_id, unique: true)
    %i[github_account_id github_account_login github_account_type repository_selection permissions repositories
       suspended_at removed_at user_id account_id].each do |column|
      assert connection.column_exists?("#{prefix}github_installations", column), column
    end
    assert connection.column_exists?("#{prefix}sandbox_sessions", :github_installation_id)
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    %w[github_installations sandbox_sessions].each { |name| connection&.drop_table("#{prefix}#{name}", if_exists: true) }
  end

  # Run under a probe prefix beside a bare agents table, so the dummy's own
  # tables are left alone and the result can be compared with them.
  test "the input requests migration builds the table and the agent column the dummy schema has" do
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/create_active_agent_input_requests.rb"
    connection = ActiveRecord::Base.connection
    prefix = "input_requests_probe_"
    connection.create_table("#{prefix}agents", force: true) { |t| t.string :name }
    ActionAgent.table_name_prefix = prefix

    run_migration("create_active_agent_input_requests", :CreateActiveAgentInputRequests)

    shape = ->(table) { connection.columns(table).to_h { |column| [ column.name, [ column.sql_type, column.null, column.default ] ] } }
    assert_equal shape.call("active_agent_input_requests"), shape.call("#{prefix}input_requests")
    indexes = ->(table) { connection.indexes(table).map(&:columns).sort }
    assert_equal indexes.call("active_agent_input_requests"), indexes.call("#{prefix}input_requests")
    assert_equal shape.call("active_agent_agents")["approval_required_tools"], shape.call("#{prefix}agents")["approval_required_tools"]

    run_migration("create_active_agent_input_requests", :CreateActiveAgentInputRequests, :down)
    assert_not connection.table_exists?("#{prefix}input_requests")
    assert_not connection.column_exists?("#{prefix}agents", :approval_required_tools), "rolling back removes the agent column"
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    %w[input_requests agents].each { |name| connection&.drop_table("#{prefix}#{name}", if_exists: true) }
  end

  # Run under a probe prefix beside a bare evaluations table. The probe's
  # tables share a database with the dummy's, where an index name is taken
  # once for all tables: an index named without the prefix would stop the
  # migration here.
  test "the trace evaluations migration builds the three tables the dummy schema has" do
    prefix = "trace_eval_probe_"
    tables = %w[trace_evaluation_policies trace_evaluation_results trace_evaluation_criterion_results]
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/create_active_agent_trace_evaluations.rb"
    connection = ActiveRecord::Base.connection
    connection.create_table("#{prefix}evaluations", force: true) { |t| t.string :name }
    ActionAgent.table_name_prefix = prefix

    run_migration("create_active_agent_trace_evaluations", :CreateActiveAgentTraceEvaluations)

    shape = ->(table) { connection.columns(table).to_h { |column| [ column.name, [ column.sql_type, column.null, column.default ] ] } }
    indexes = ->(table) { connection.indexes(table).map { |index| [ index.columns, index.unique ] }.sort_by(&:first) }
    tables.each do |name|
      assert_equal shape.call("active_agent_#{name}"), shape.call("#{prefix}#{name}"), name
      assert_equal indexes.call("active_agent_#{name}"), indexes.call("#{prefix}#{name}"), name
      connection.indexes("#{prefix}#{name}").each do |index|
        assert index.name.start_with?("index_trace_eval_probe_"), index.name
        assert_operator index.name.length, :<=, 63, index.name
      end
    end
    assert_equal 8, tables.sum { |name| connection.indexes("#{prefix}#{name}").size }

    keys = ->(table) { connection.foreign_keys(table).to_h { |key| [ key.to_table, [ key.column, key.on_delete ] ] } }
    assert_equal({
      "active_agent_telemetry_traces" => [ "telemetry_trace_id", :cascade ],
      "#{prefix}evaluations" => [ "evaluation_id", :cascade ],
      "#{prefix}trace_evaluation_policies" => [ "policy_id", :nullify ]
    }, keys.call("#{prefix}trace_evaluation_results"))
    assert_equal({ "#{prefix}evaluations" => [ "evaluation_id", :cascade ] }, keys.call("#{prefix}trace_evaluation_policies"))
    assert_equal({ "#{prefix}trace_evaluation_results" => [ "trace_evaluation_result_id", :cascade ] },
      keys.call("#{prefix}trace_evaluation_criterion_results"))
    tables.each { |name| assert_equal keys.call("#{prefix}#{name}").values.sort, keys.call("active_agent_#{name}").values.sort, name }

    run_migration("create_active_agent_trace_evaluations", :CreateActiveAgentTraceEvaluations, :down)
    tables.each { |name| assert_not connection.table_exists?("#{prefix}#{name}"), name }
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    [ *tables.reverse, "evaluations" ].each { |name| connection&.drop_table("#{prefix}#{name}", if_exists: true) }
  end

  test "the draft pull requests migration creates the table a publish is recorded in" do
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/create_active_agent_draft_pull_requests.rb"
    prefix = "draft_pr_probe_"
    connection = ActiveRecord::Base.connection
    ActionAgent.table_name_prefix = prefix

    run_migration("create_active_agent_draft_pull_requests", :CreateActiveAgentDraftPullRequests)

    %i[sandbox_session_id repository base_branch branch base_commit head_commit title body files operation status error_code
       error_message credential_kind number url compare_url state draft last_checked_at user_id account_id].each do |column|
      assert connection.column_exists?("#{prefix}draft_pull_requests", column), column
    end
    assert connection.index_exists?("#{prefix}draft_pull_requests", :sandbox_session_id)
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection&.drop_table("#{prefix}draft_pull_requests", if_exists: true)
  end

  test "upgrading links only identifiable old fix drafts to their original attempt" do
    run_generator [ "--skip-routes" ]
    prefix = "fix_drafts_probe_"
    connection = ActiveRecord::Base.connection
    ActionAgent.table_name_prefix = prefix
    connection.create_table("#{prefix}draft_pull_requests") do |t|
      t.integer :sandbox_session_id
      t.text :body
    end
    connection.create_table("#{prefix}evaluation_runs") { |t| t.integer :evaluation_id }
    connection.create_table("#{prefix}code_sessions") do |t|
      t.integer :sandbox_session_id, :evaluation_run_id, :verification_run_id, :previous_code_session_id
      t.json :fix_item
    end
    table = ->(name) { Class.new(ActiveRecord::Base).tap { |model| model.table_name = "#{prefix}#{name}" } }
    runs, sessions, requests = %w[evaluation_runs code_sessions draft_pull_requests].map(&table)
    original, verified = 2.times.map { runs.create!(evaluation_id: 42) }
    session = sessions.create!(sandbox_session_id: 1, evaluation_run_id: original.id, verification_run_id: verified.id, fix_item: { "fault" => "lookup" })
    retry_session = sessions.create!(session.attributes.except("id").merge(previous_code_session_id: session.id))
    dangling = sessions.create!(retry_session.attributes.except("id").merge(previous_code_session_id: 9999))
    draft = ->(body, sandbox = 1) { requests.create!(sandbox_session_id: sandbox, body: body) }

    # Historical format from EvaluationFixComparison, including a reviewer description.
    base = "https://dashboard.example/activeagents/evaluations/42/runs"
    body = <<~MARKDOWN.chomp
      Explain the change to the reviewer.

      ## Evaluation fix
      Look up the answer.

      [Original run](#{base}/#{original.id})
      [Verification run](#{base}/#{verified.id})

      | Scenario / model | Before | After | Score change | Fault |
      | --- | --- | --- | --- | --- |

      ## Session summary
      Updated the lookup.

      Code session ##{retry_session.id}. Review the diff and full-suite regressions before merging.
    MARKDOWN
    child = draft.call(body)
    direct = draft.call(body.sub("Code session ##{retry_session.id}.", "Code session ##{session.id}."))
    unrelated = [
      draft.call("General sandbox change mentioning code session ##{retry_session.id}."),
      draft.call(body.lines.last), draft.call(body, 2), draft.call(body.truncate(body.size - 25)),
      draft.call(body.sub("[Verification run](#{base}/#{verified.id})", "[Verification run](#{base}/999)")),
      draft.call(body.gsub("evaluations/42", "evaluations/999")),
      draft.call(body.sub("Code session ##{retry_session.id}.", "Code session ##{dangling.id}."))
    ]

    run_migration("link_draft_pull_requests_to_code_sessions", :LinkDraftPullRequestsToCodeSessions)
    requests.reset_column_information
    assert_equal [ session.id, session.id ], [ child.reload.code_session_id, direct.reload.code_session_id ]
    assert unrelated.all? { |pr| pr.reload.code_session_id.nil? }
    assert connection.index_exists?("#{prefix}draft_pull_requests", :code_session_id)

    run_migration("link_draft_pull_requests_to_code_sessions", :LinkDraftPullRequestsToCodeSessions, :down)
    assert_not connection.column_exists?("#{prefix}draft_pull_requests", :code_session_id)
    assert_equal body, child.reload.body
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    %w[draft_pull_requests code_sessions evaluation_runs].each { |name| connection&.drop_table("#{prefix}#{name}", if_exists: true) }
  end

  # Under a probe prefix, so the result can be compared with the dummy's own
  # table.
  test "the webhook deliveries migration builds the table the dummy schema has, with a unique delivery id" do
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/create_active_agent_github_webhook_deliveries.rb"
    connection = ActiveRecord::Base.connection
    prefix = "wh_probe_"
    ActionAgent.table_name_prefix = prefix

    run_migration("create_active_agent_github_webhook_deliveries", :CreateActiveAgentGithubWebhookDeliveries)

    shape = ->(table) { connection.columns(table).to_h { |column| [ column.name, [ column.sql_type, column.null, column.default ] ] } }
    assert_equal shape.call("active_agent_github_webhook_deliveries"), shape.call("#{prefix}github_webhook_deliveries")
    assert connection.index_exists?("#{prefix}github_webhook_deliveries", :delivery_id, unique: true)
    assert connection.index_exists?("#{prefix}github_webhook_deliveries", :created_at)

    run_migration("create_active_agent_github_webhook_deliveries", :CreateActiveAgentGithubWebhookDeliveries, :down)
    assert_not connection.table_exists?("#{prefix}github_webhook_deliveries")
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection&.drop_table("#{prefix}github_webhook_deliveries", if_exists: true)
  end

  test "a missing numbered template directory emits nothing" do
    ActionAgent::InstallGenerator.numbered_migrations_path = File.join(destination_root, "no-such-directory")

    assert_equal [], ActionAgent::InstallGenerator.numbered_migrations
  ensure
    ActionAgent::InstallGenerator.numbered_migrations_path = nil
  end

  test "the scenario metadata upgrade follows catalog creation and is emitted again only when missing" do
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/add_catalog_scenario_metadata.rb"
    assert_operator migration_version("add_catalog_scenario_metadata"), :>, migration_version("create_active_agent_scenario_catalogs")
    FileUtils.rm(migration_file_name("db/migrate/add_catalog_scenario_metadata.rb"))
    before = Dir.children(File.join(destination_root, "db/migrate"))

    run_generator [ "--skip-routes" ]
    emitted = Dir.children(File.join(destination_root, "db/migrate")) - before
    assert_equal 1, emitted.grep(/_add_catalog_scenario_metadata\.rb\z/).size
    run_generator [ "--skip-routes" ]
    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*_add_catalog_scenario_metadata.rb")).size
  end

  test "the scenario metadata upgrade preserves old rows under a custom prefix and reverses idempotently" do
    run_generator [ "--skip-routes" ]
    connection = ActiveRecord::Base.connection
    prefix = "scenario_metadata_probe_"
    table = "#{prefix}catalog_scenarios"
    connection.create_table(table, force: true) { |t| t.string :key }
    connection.execute("INSERT INTO #{table} (key) VALUES ('existing')")
    ActionAgent.table_name_prefix = prefix

    2.times { run_migration("add_catalog_scenario_metadata", :AddCatalogScenarioMetadata) }
    assert connection.column_exists?(table, :metadata)
    assert_equal [ "existing" ], connection.select_values("SELECT key FROM #{table}")
    assert_nil connection.select_value("SELECT metadata FROM #{table}")
    2.times { run_migration("add_catalog_scenario_metadata", :AddCatalogScenarioMetadata, :down) }
    assert_not connection.column_exists?(table, :metadata)
    assert_equal [ "existing" ], connection.select_values("SELECT key FROM #{table}")
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection&.drop_table(table, if_exists: true) if table
  end

  test "the scenario metadata upgrade is safe without catalog tables" do
    run_generator [ "--skip-routes" ]
    ActionAgent.table_name_prefix = "missing_catalog_probe_"

    run_migration("add_catalog_scenario_metadata", :AddCatalogScenarioMetadata)
    run_migration("add_catalog_scenario_metadata", :AddCatalogScenarioMetadata, :down)
    assert_not ActiveRecord::Base.connection.table_exists?("missing_catalog_probe_catalog_scenarios")
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
  end

  test "the scenario metadata upgrade uses each adapter's JSON type without a JSON default" do
    run_generator [ "--skip-routes" ]
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/add_catalog_scenario_metadata.rb")))
    { "PostgreSQL" => :jsonb, "Mysql2" => :json, "Trilogy" => :json, "SQLite" => :json }.each do |adapter, type|
      migration = namespace::AddCatalogScenarioMetadata.new
      added = []
      connection = connection_without_metadata_column(adapter, added)
      ActiveRecord::Migration.suppress_messages { migration.stub(:connection, connection) { migration.up } }
      assert_equal [ [ "active_agent_catalog_scenarios", :metadata, type, {} ] ], added, adapter
    end
  end

  test "the product criteria upgrade follows catalog creation and is emitted again only when missing" do
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/add_catalog_product_criteria.rb"
    assert_operator migration_version("add_catalog_product_criteria"), :>, migration_version("create_active_agent_scenario_catalogs")
    FileUtils.rm(migration_file_name("db/migrate/add_catalog_product_criteria.rb"))
    before = Dir.children(File.join(destination_root, "db/migrate"))

    run_generator [ "--skip-routes" ]
    emitted = Dir.children(File.join(destination_root, "db/migrate")) - before
    assert_equal 1, emitted.grep(/_add_catalog_product_criteria\.rb\z/).size
    run_generator [ "--skip-routes" ]
    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*_add_catalog_product_criteria.rb")).size
  end

  test "the product criteria upgrade preserves old rows under a custom prefix, reverses idempotently and skips a missing table" do
    run_generator [ "--skip-routes" ]
    connection = ActiveRecord::Base.connection
    prefix = "product_criteria_probe_"
    table = "#{prefix}scenario_products"
    connection.create_table(table, force: true) { |t| t.string :key }
    connection.execute("INSERT INTO #{table} (key) VALUES ('existing')")
    ActionAgent.table_name_prefix = prefix

    2.times { run_migration("add_catalog_product_criteria", :AddCatalogProductCriteria) }
    assert connection.column_exists?(table, :criteria)
    assert_equal [ "existing" ], connection.select_values("SELECT key FROM #{table}")
    assert_nil connection.select_value("SELECT criteria FROM #{table}")
    2.times { run_migration("add_catalog_product_criteria", :AddCatalogProductCriteria, :down) }
    assert_not connection.column_exists?(table, :criteria)
    assert_equal [ "existing" ], connection.select_values("SELECT key FROM #{table}")

    ActionAgent.table_name_prefix = "missing_product_probe_"
    run_migration("add_catalog_product_criteria", :AddCatalogProductCriteria)
    run_migration("add_catalog_product_criteria", :AddCatalogProductCriteria, :down)
    assert_not connection.table_exists?("missing_product_probe_scenario_products")
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection&.drop_table(table, if_exists: true) if table
  end

  test "the product criteria upgrade uses each adapter's JSON type without a JSON default" do
    run_generator [ "--skip-routes" ]
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/add_catalog_product_criteria.rb")))
    { "PostgreSQL" => :jsonb, "Mysql2" => :json, "Trilogy" => :json, "SQLite" => :json }.each do |adapter, type|
      migration = namespace::AddCatalogProductCriteria.new
      added = []
      connection = connection_without_metadata_column(adapter, added)
      ActiveRecord::Migration.suppress_messages { migration.stub(:connection, connection) { migration.up } }
      assert_equal [ [ "active_agent_scenario_products", :criteria, type, {} ] ], added, adapter
    end
  end

  test "the pass bars upgrade follows catalog creation and is emitted again only when missing" do
    run_generator [ "--skip-routes" ]
    assert_migration "db/migrate/add_catalog_pass_bars.rb"
    assert_operator migration_version("add_catalog_pass_bars"), :>, migration_version("create_active_agent_scenario_catalogs")
    FileUtils.rm(migration_file_name("db/migrate/add_catalog_pass_bars.rb"))
    before = Dir.children(File.join(destination_root, "db/migrate"))

    run_generator [ "--skip-routes" ]
    emitted = Dir.children(File.join(destination_root, "db/migrate")) - before
    assert_equal 1, emitted.grep(/_add_catalog_pass_bars\.rb\z/).size
    run_generator [ "--skip-routes" ]
    assert_equal 1, Dir.glob(File.join(destination_root, "db/migrate/*_add_catalog_pass_bars.rb")).size
  end

  test "the pass bars upgrade preserves old rows under a custom prefix, reverses idempotently and skips a missing table" do
    run_generator [ "--skip-routes" ]
    connection = ActiveRecord::Base.connection
    prefix = "pass_bars_probe_"
    tables = %w[scenario_products scenario_sets].map { |name| "#{prefix}#{name}" }
    tables.each do |table|
      connection.create_table(table, force: true) { |t| t.string :key }
      connection.execute("INSERT INTO #{table} (key) VALUES ('existing')")
    end
    ActionAgent.table_name_prefix = prefix

    2.times { run_migration("add_catalog_pass_bars", :AddCatalogPassBars) }
    tables.each do |table|
      assert connection.column_exists?(table, :pass), table
      assert_equal [ "existing" ], connection.select_values("SELECT key FROM #{table}")
      assert_nil connection.select_value("SELECT pass FROM #{table}")
    end
    2.times { run_migration("add_catalog_pass_bars", :AddCatalogPassBars, :down) }
    tables.each do |table|
      assert_not connection.column_exists?(table, :pass), table
      assert_equal [ "existing" ], connection.select_values("SELECT key FROM #{table}")
    end

    connection.drop_table(tables.last)
    2.times { run_migration("add_catalog_pass_bars", :AddCatalogPassBars) }
    assert connection.column_exists?(tables.first, :pass), "a missing sets table does not stop the products column"
    run_migration("add_catalog_pass_bars", :AddCatalogPassBars, :down)
    assert_not connection.table_exists?(tables.last)
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    tables&.each { |table| connection&.drop_table(table, if_exists: true) }
  end

  test "the pass bars upgrade uses each adapter's JSON type without a JSON default" do
    run_generator [ "--skip-routes" ]
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/add_catalog_pass_bars.rb")))
    { "PostgreSQL" => :jsonb, "Mysql2" => :json, "Trilogy" => :json, "SQLite" => :json }.each do |adapter, type|
      migration = namespace::AddCatalogPassBars.new
      added = []
      connection = connection_without_metadata_column(adapter, added)
      ActiveRecord::Migration.suppress_messages { migration.stub(:connection, connection) { migration.up } }
      expected = %w[active_agent_scenario_products active_agent_scenario_sets].map { |table| [ table, :pass, type, {} ] }
      assert_equal expected, added, adapter
    end
  end

  private

  # The real connection, reporting +adapter+ and a table without the column,
  # and recording add_column calls in +added+ instead of running them.
  # Everything else reaches the real adapter, so Rails' own migration
  # plumbing (such as Rails 8.2's per-adapter migration_strategy) keeps working.
  def connection_without_metadata_column(adapter, added)
    Class.new(SimpleDelegator) do
      define_method(:adapter_name) { adapter }
      define_method(:table_exists?) { |_table| true }
      define_method(:column_exists?) { |*_arguments, **_options| false }
      define_method(:add_column) { |*arguments, **options| added << [ *arguments, options ] }
    end.new(ActiveRecord::Base.connection)
  end

  # Points the generator at a directory holding +files+ (name => content)
  # for the block.
  def with_numbered_templates(files)
    Dir.mktmpdir("numbered-migrations") do |dir|
      files.each { |name, content| File.write(File.join(dir, name), content) }
      ActionAgent::InstallGenerator.numbered_migrations_path = dir
      yield
    ensure
      ActionAgent::InstallGenerator.numbered_migrations_path = nil
    end
  end

  def numbered_template(class_name)
    <<~ERB
      class #{class_name} < ActiveRecord::Migration<%= migration_version %>
        def change
        end
      end
    ERB
  end

  def migration_version(name)
    File.basename(migration_file_name("db/migrate/#{name}.rb")).to_i
  end

  def run_migration(name, class_name, direction = :up)
    namespace = Module.new
    namespace.module_eval(File.read(migration_file_name("db/migrate/#{name}.rb")))
    ActiveRecord::Migration.suppress_messages { namespace.const_get(class_name).new.migrate(direction) }
  end

  # Creates a provider_keys table as the dashboard tables shipped it, before
  # keys had a scope, under +prefix+, and makes it the configured prefix for
  # the block.
  def with_provider_keys_table(prefix)
    connection = ActiveRecord::Base.connection
    table = "#{prefix}provider_keys"
    connection.create_table(table, force: true) do |t|
      t.string :provider, null: false
      t.string :credential, null: false
      t.bigint :account_id
      t.bigint :user_id
      t.timestamps default: -> { "CURRENT_TIMESTAMP" }
    end
    ActionAgent.table_name_prefix = prefix
    yield connection, table
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    connection.drop_table(table, if_exists: true)
  end

  BARE_TABLES = %w[agents agent_versions agent_runs evaluation_runs].freeze

  # Creates the four tables the release columns live on, with none of those
  # columns, under +prefix+, and makes it the configured prefix for the block.
  def with_bare_tables(prefix)
    connection = ActiveRecord::Base.connection
    BARE_TABLES.each do |name|
      connection.create_table("#{prefix}#{name}", force: true) { |t| t.bigint :agent_id }
    end
    ActionAgent.table_name_prefix = prefix
    yield connection, prefix
  ensure
    ActionAgent.table_name_prefix = "active_agent_"
    BARE_TABLES.each { |name| connection.drop_table("#{prefix}#{name}", if_exists: true) }
  end

  def assert_release_columns(connection, prefix)
    assert connection.column_exists?("#{prefix}agents", :release_digest)
    assert connection.column_exists?("#{prefix}agent_versions", :release_digest)
    assert connection.column_exists?("#{prefix}agent_versions", :revision)
    assert connection.index_exists?("#{prefix}agent_versions", [ :agent_id, :release_digest ])
    %w[agent_runs evaluation_runs].each do |name|
      assert connection.column_exists?("#{prefix}#{name}", :agent_version_id), "#{name} records the version it ran under"
      assert connection.index_exists?("#{prefix}#{name}", :agent_version_id)
    end
  end
end
