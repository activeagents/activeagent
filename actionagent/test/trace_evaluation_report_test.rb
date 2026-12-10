# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# The report of trace grades over a range of days: results counted by
# source and outcome, criterion by criterion, the judge's cost, each
# policy's coverage against a stated denominator, the versions graded, and
# a page of rows that lead to each result and its trace. Rows are built
# directly; the scope is checked through the endpoint.
class TraceEvaluationReportTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include TraceEvaluationHelpers

  Report = ActionAgent::TraceEvaluationReport
  Grading = ActionAgent::TraceGrading
  Result = ActionAgent::TraceEvaluationResult
  CriterionResult = ActionAgent::TraceEvaluationCriterionResult
  Policy = ActionAgent::TraceEvaluationPolicy
  Trace = ActionAgent::TelemetryTrace
  Evaluation = ActionAgent::Evaluation

  # A trace model whose tenant is its service name, so a multi-tenant scope
  # can be exercised without an account column on the dummy app's table.
  class TenantTrace < ActionAgent::TelemetryTrace
    def self.for_account(account)
      where(service_name: "tenant-#{account&.id}")
    end
  end

  API = "/activeagents/api"
  NOW = Time.utc(2026, 12, 3, 12, 0, 0)

  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  CALLS_LOOKUP = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order" } }.freeze
  CORRECT = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "Is the answer correct?" } }.freeze
  POLITE = { "key" => "polite", "type" => "llm_judge", "config" => { "prompt" => "Is the answer polite?" } }.freeze

  SOURCE_KEYS = %w[total passed failed unscorable error pending].freeze

  setup do
    Result.delete_all
    Policy.delete_all
    Trace.delete_all
    Evaluation.delete_all
    ActionAgent::Agent.delete_all
    Grading::Trigger.reset!
    travel_to NOW
  end

  teardown do
    Grading::Trigger.reset!
    ActionAgent.multi_tenant = false
    ActionAgent.user_class = nil
    ActionAgent.account_class = nil
    ActionAgent.trace_model_class = nil
    ActionAgent.current_account_resolver = nil
  end

  # --- helpers -----------------------------------------------------------------

  # A result of +evaluation+ for +trace+ (a new reply trace by default),
  # with the columns given. +received_at+ moves the trace's arrival, which
  # the result copies.
  def result(evaluation, source: "manual", status: "complete", outcome: "passed", policy: nil, trace: nil, received_at: nil, **columns)
    trace ||= reply_trace
    trace.update_columns(created_at: received_at) if received_at
    row = Result.claim!(trace: Trace.find(trace.id), evaluation: evaluation, source: source, policy: policy).first
    row.update_columns(status: status, outcome: status == "complete" ? outcome : nil, **columns)
    row
  end

  # A criterion row of +result+ for +criterion+, at +position+ in its
  # evaluation, in +state+.
  def criterion(result, position, criterion, state, reason: nil)
    score = { "passed" => 0.9, "failed" => 0.2 }[state]
    CriterionResult.create!(result: result, position: position, criterion_key: criterion["key"], criterion_type: criterion["type"],
                            state: state, reason: reason, score: score)
  end

  # A run of the suite +evaluation+ with one scenario result per status.
  def suite_run(evaluation, statuses, external_run_id: nil)
    scenario = evaluation.scenarios.first
    evaluation.evaluation_runs.create!(status: :complete, completed_at: Time.current, external_run_id: external_run_id).tap do |run|
      statuses.each { |status| run.scenario_results.create!(scenario: scenario, model: "gpt-4o-mini", status: status) }
    end
  end

  def suite_evaluation(agent)
    support_evaluation(agent, [ ANSWERS ]).tap do |suite|
      suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])
    end
  end

  # The report as the query builds it for a single-tenant install, every
  # row visible.
  def build(from: Date.current, to: from, **options)
    Report.new(results: Result.all, evaluations: Evaluation.all, traces: Trace.all, from: from, to: to, **options).as_json
  end

  def report(**params)
    get "#{API}/trace_evaluations", params: { from: Date.current.iso8601, to: Date.current.iso8601 }.merge(params)
    response.parsed_body
  end

  def counts(body, source)
    body.dig("sources", source).slice(*SOURCE_KEYS)
  end

  def coverage_of(body, policy)
    body["coverage"].find { |entry| entry["policy_id"] == policy.id }
  end

  # The SQL statements the block sent, without schema reads and
  # transaction statements, with the query cache off.
  def statements
    sql = []
    callback = ->(*, payload) { sql << payload[:sql] unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    ActiveRecord::Base.uncached { ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield } }
    sql
  end

  def two_tenants
    ActionAgent.user_class = "User"
    ActionAgent.account_class = "User"
    ActionAgent.multi_tenant = true
    ActionAgent.trace_model_class = "TraceEvaluationReportTest::TenantTrace"
    mine = User.create!(email: "mine-#{SecureRandom.hex(3)}@example.com", name: "Mine", age: 30)
    theirs = User.create!(email: "theirs-#{SecureRandom.hex(3)}@example.com", name: "Theirs", age: 30)
    ActionAgent.current_account_resolver = ->(_controller) { mine }
    [ mine, theirs ]
  end

  def tenant_agent(user)
    ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai", model: "gpt-4o-mini", user_id: user.id)
  end

  # --- sources -------------------------------------------------------------------

  test "three sources, counted apart" do
    agent = support_agent
    graded = support_evaluation(agent, [ ANSWERS ])
    policy = Policy.create!(evaluation: graded)
    result(graded, source: "manual")
    2.times { result(graded, source: "auto", policy: policy) }

    suite = suite_evaluation(agent)
    suite_run(suite, %w[passed failed pending])
    suite_run(suite, %w[passed passed], external_run_id: "published-run-1")
    sampling = support_evaluation(agent, [ ANSWERS ])
    sampling.evaluation_runs.create!(status: :complete, completed_at: Time.current)

    body = build
    assert_equal [ 1, 2, 3 ], %w[manual auto scenario_replay].map { |source| body.dig("sources", source, "total") }
    assert_equal 1, body.dig("sources", "scenario_replay", "pending")
    assert_equal({ "generation_sampling_runs" => 1, "imported_runs" => 1 }, body["not_included"])
  end

  test "pass, fail and unscorable are counted per source" do
    agent = support_agent
    evaluation = support_evaluation(agent, [ ANSWERS ])
    policy = Policy.create!(evaluation: evaluation)
    { "passed" => 2, "failed" => 1, "unscorable" => 1, "error" => 1 }.each do |outcome, count|
      count.times { result(evaluation, outcome: outcome) }
    end
    result(evaluation, status: "pending")
    { "passed" => 1, "failed" => 2, "unscorable" => 1 }.each do |outcome, count|
      count.times { result(evaluation, source: "auto", policy: policy, outcome: outcome) }
    end
    result(evaluation, source: "auto", policy: policy, status: "pending")
    result(evaluation, source: "auto", policy: policy, status: "running")
    suite = suite_evaluation(agent)
    suite_run(suite, %w[passed failed errored errored pending])

    body = build
    assert_equal({ "total" => 6, "passed" => 2, "failed" => 1, "unscorable" => 1, "error" => 1, "pending" => 1 }, counts(body, "manual"))
    assert_equal({ "total" => 6, "passed" => 1, "failed" => 2, "unscorable" => 1, "error" => 0, "pending" => 2 }, counts(body, "auto"))
    assert_equal({ "total" => 5, "passed" => 1, "failed" => 1, "unscorable" => 0, "error" => 2, "pending" => 1 },
                 counts(body, "scenario_replay"), "an errored scenario counts as an error")
    %w[manual auto scenario_replay].each do |source|
      tally = counts(body, source)
      assert_equal tally["total"], tally.except("total").values.sum, source
    end
  end

  # --- coverage ------------------------------------------------------------------

  test "coverage has a stated denominator" do
    travel_back
    travel_to Time.utc(2026, 12, 3, 8, 0, 0)
    observed = support_agent
    mirrored = mirrored_support_agent
    evaluation = support_evaluation(mirrored, [ CALLS_LOOKUP ])
    policy = Policy.create!(evaluation: evaluation, grade_fraction: 1, agent_action: "reply")
    2.times { reply_trace }

    travel 1.hour
    policy.transition!("active", open_ingest_acknowledged: true)
    activated = policy.activated_at
    travel 1.minute
    candidates = Array.new(6) { reply_trace }
    reply_trace(action: "title")
    reply_trace(service: ActionAgent::AgentExecutionService::SERVICE_NAME)
    reply_trace(status: "ERROR")

    policy.transition!("paused")
    travel 1.minute
    candidates += Array.new(2) { reply_trace }
    policy.transition!("active")
    assert_equal activated, policy.activated_at, "resuming keeps the activation"
    travel 1.minute
    candidates += Array.new(2) { reply_trace }
    assert_equal observed.id, Trace.find(candidates.first.id).agent_id, "a trace attributed to the observed SupportAgent.reply record"

    candidates.first(4).each { |trace| result(evaluation, source: "auto", policy: policy, trace: trace) }
    result(evaluation, source: "auto", policy: policy, trace: candidates[4], status: "pending")
    travel 1.minute
    policy.transition!("disabled")
    deactivated = policy.deactivated_at
    travel 1.minute
    2.times { reply_trace }
    never = Policy.create!(evaluation: support_evaluation(observed, [ ANSWERS ]))
    travel 1.minute

    body = build
    entry = coverage_of(body, policy)
    assert_equal [ 10, 4, 1, 0.4, false ], entry.values_at("candidates", "graded", "pending", "ratio", "skipped")
    assert_equal({ "not_ok" => 1, "dashboard_service" => 1 }, entry["excluded"])
    assert_equal({ "from" => activated.utc.iso8601, "to" => deactivated.utc.iso8601 }, entry["window"])
    assert_equal [ policy.evaluation_id, "disabled", "1.0" ], entry.values_at("evaluation_id", "state", "grade_fraction")
    assert_includes entry["denominator"], activated.utc.strftime("%Y-%m-%d %H:%M:%S UTC"), "it names the latest activation"
    assert_includes entry["denominator"], "SupportAgent.reply"

    assert_equal [ nil, nil, false ], coverage_of(body, never).values_at("candidates", "ratio", "skipped"), "never enabled"
    assert coverage_of(body, never)["denominator"].present?
    assert_equal [ nil, nil ], coverage_of(build(from: Date.current - 1), policy).values_at("candidates", "ratio"),
                 "a range that ends before the activation"

    project = ActionAgent::Project.create!(name: "Support desk", repository: "acme/support", target_agent: mirrored)
    assert_equal [ never.id, policy.id ].sort, report["coverage"].map { |row| row["policy_id"] }.sort
    assert_equal [ policy.id ], report(project_id: project.id)["coverage"].map { |row| row["policy_id"] }

    19.times { Policy.create!(evaluation: support_evaluation(mirrored, [ ANSWERS ])) }
    coverage = build["coverage"]
    assert_equal 21, coverage.size
    computed, skipped = coverage.partition { |row| row["skipped"] == false }
    assert_equal 20, computed.size
    assert_equal [ policy.id ], skipped.map { |row| row["policy_id"] }, "the least recently updated policy is the one left out"
    assert_equal [ nil, nil, nil, nil ], skipped.sole.values_at("candidates", "graded", "pending", "ratio")
    computed.each { |row| assert row["denominator"].present?, row.inspect }
  end

  # --- the range -----------------------------------------------------------------

  test "the range is on the trace's arrival" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    early = result(evaluation, received_at: Time.utc(2026, 12, 1, 23, 59, 0), completed_at: Time.utc(2026, 12, 2, 9, 0, 0))
    first = result(evaluation, received_at: Time.utc(2026, 12, 2, 0, 0, 0))
    last = result(evaluation, received_at: Time.utc(2026, 12, 3, 23, 59, 0))
    result(evaluation, received_at: Time.utc(2026, 12, 4, 0, 0, 0))

    body = build(from: Date.new(2026, 12, 2), to: Date.new(2026, 12, 3))
    assert_equal 2, body.dig("sources", "manual", "total")
    assert_equal [ last.id, first.id ], body["rows"].map { |row| row["id"] }
    assert_not_includes body["rows"].map { |row| row["id"] }, early.id, "graded inside the range, but its trace arrived before it"
    assert_equal %w[2026-12-02 2026-12-03], body.values_at("from", "to")
  end

  test "a range that is missing, not two dates, reversed or too long is refused" do
    [ [ nil, "2026-12-03" ], [ "2026-12-03", "" ], [ "yesterday", "2026-12-03" ], [ "2026-12-3", "2026-12-04" ],
      [ "2026-02-30", "2026-03-02" ], [ "2026-12-03", "2026-12-02" ], [ "2026-09-01", "2026-12-03" ] ].each do |from, to|
      assert_raises(Report::InvalidRange, [ from, to ].inspect) { build(from: from, to: to) }
    end
    assert_equal %w[2026-09-01 2026-12-02], build(from: "2026-09-01", to: "2026-12-02").values_at("from", "to"), "92 days"
  end

  # --- criteria and the judge ----------------------------------------------------

  test "criteria are broken down" do
    evaluation = support_evaluation(support_agent, [ CALLS_LOOKUP, CORRECT ])
    policy = Policy.create!(evaluation: evaluation)
    rows = {
      [ "manual", "passed", nil, "passed", nil ] => 1,
      [ "manual", "failed", nil, "unscorable", "content_not_captured" ] => 1,
      [ "auto", "passed", nil, "unscorable", "budget_exhausted" ] => 1,
      [ "auto", "passed", nil, "judge_error", "judge_call_failed" ] => 1,
      [ "auto", "passed", nil, "unscorable", "content_not_captured" ] => 2
    }
    rows.each do |(source, calls, calls_reason, correct, correct_reason), count|
      count.times do
        row = result(evaluation, source: source, policy: source == "auto" ? policy : nil)
        criterion(row, 0, CALLS_LOOKUP, calls, reason: calls_reason)
        criterion(row, 1, CORRECT, correct, reason: correct_reason)
      end
    end
    outside = result(evaluation, received_at: 3.days.ago)
    criterion(outside, 0, CALLS_LOOKUP, "failed")
    criterion(outside, 1, CORRECT, "unscorable", reason: "judge_unavailable")

    zero = CriterionResult::STATES.index_with(0)
    entry = ->(criterion, source, states, reasons) do
      { "evaluation_id" => evaluation.id, "evaluation_name" => evaluation.name, "key" => criterion["key"], "type" => criterion["type"],
        "source" => source,
        **zero, **states, "reasons" => reasons }
    end
    assert_equal [
      entry.call(CALLS_LOOKUP, "manual", { "passed" => 1, "failed" => 1 }, {}),
      entry.call(CALLS_LOOKUP, "auto", { "passed" => 4 }, {}),
      entry.call(CORRECT, "manual", { "passed" => 1, "unscorable" => 1 }, { "content_not_captured" => 1 }),
      entry.call(CORRECT, "auto", { "unscorable" => 3, "judge_error" => 1 },
                 { "budget_exhausted" => 1, "content_not_captured" => 2, "judge_call_failed" => 1 })
    ], build["criteria"]
  end

  test "judge cost is summed" do
    evaluation = support_evaluation(support_agent, [ CORRECT ])
    result(evaluation, judge_calls: 2, judge_unpriced_calls: 0, judge_input_tokens: 240, judge_output_tokens: 16, judge_cost_usd: "0.000312")
    result(evaluation, judge_calls: 1, judge_unpriced_calls: 1, judge_input_tokens: 120, judge_output_tokens: 8, judge_cost_usd: nil)
    result(evaluation, judge_calls: 3, judge_unpriced_calls: 0, judge_input_tokens: 360, judge_output_tokens: 24, judge_cost_usd: "0.0005")
    result(evaluation, received_at: 3.days.ago, judge_calls: 7, judge_unpriced_calls: 2, judge_input_tokens: 9, judge_output_tokens: 9,
                       judge_cost_usd: "1.5")

    counted = Result.where(trace_received_at: Date.current.beginning_of_day..)
    judge = build["judge"]
    assert_equal [ counted.sum(:judge_calls), counted.sum(:judge_input_tokens), counted.sum(:judge_output_tokens) ],
                 judge.values_at("calls", "input_tokens", "output_tokens")
    assert_equal [ 6, 720, 48 ], judge.values_at("calls", "input_tokens", "output_tokens")
    assert_equal counted.sum(:judge_unpriced_calls), judge["unpriced_calls"]
    assert_equal 1, judge["unpriced_calls"]
    assert_equal counted.sum(:judge_cost_usd), BigDecimal(judge["cost_usd"])
    assert_equal BigDecimal("0.000812"), BigDecimal(judge["cost_usd"])
  end

  # --- rows ----------------------------------------------------------------------

  test "each row leads to its result and trace" do
    agent = support_agent
    evaluation = support_evaluation(agent, [ ANSWERS ])
    policy = active_policy(evaluation, grade_fraction: 1)
    autos = Array.new(20) { |index| result(evaluation, source: "auto", policy: policy, outcome: index.even? ? "passed" : "failed") }
    manuals = Array.new(31) { |index| result(evaluation, outcome: index < 3 ? "unscorable" : "passed") }
    external = Trace.where(id: Result.select(:telemetry_trace_id)).pluck(:id, :trace_id).to_h

    sql = nil
    body = nil
    sql = statements { body = build }
    assert_equal 51, body["total_rows"]
    assert_equal [ 51, 20 ], body["coverage"].first.values_at("candidates", "graded"), "coverage counted the traces"
    assert_equal [ 1, 50, 50 ], body.values_at("page", "per_page").push(body["rows"].size)
    assert_equal Result.order(trace_received_at: :desc, id: :desc).limit(50).pluck(:id), body["rows"].map { |row| row["id"] }
    body["rows"].each do |row|
      stored = Result.find(row["id"])
      assert_equal [ stored.source, stored.outcome, stored.evaluation_digest, external.fetch(stored.telemetry_trace_id) ],
                   [ row["source"], row["outcome"], row.dig("evaluation", "version"), row.dig("trace", "trace_id") ]
      assert_equal [ row["source"], row["source"] == "auto" ? policy.id : nil ], [ stored.source, row["policy_id"] ]
      assert_equal stored.telemetry_trace_id, row.dig("trace", "id")
    end
    assert_equal 1, build(page: 2)["rows"].size

    by_source = build(source: "auto")
    assert_equal 20, by_source["total_rows"]
    assert_equal autos.map(&:id).sort, by_source["rows"].map { |row| row["id"] }.sort
    assert_equal [ 31, 20 ], [ by_source.dig("sources", "manual", "total"), by_source.dig("sources", "auto", "total") ],
                 "the row filters leave the totals alone"
    by_outcome = build(outcome: "unscorable")
    assert_equal manuals.first(3).map(&:id).sort, by_outcome["rows"].map { |row| row["id"] }.sort
    assert_equal 3, by_outcome["total_rows"]
    assert_equal 10, build(source: "auto", outcome: "failed")["total_rows"]

    traces_table = Trace.quoted_table_name
    against_traces = sql.select { |statement| statement.include?(Trace.table_name) }
    assert against_traces.any?, "the report reads the traces table"
    assert against_traces.any? { |statement| statement.include?("COUNT") && statement.include?("GROUP BY") },
           "the statements include coverage's grouped count over the traces"
    against_traces.each do |statement|
      assert_not_includes statement, "spans"
      assert_not_includes statement, "SELECT #{traces_table}.*"
    end
  end

  test "the number of statements does not grow with the results" do
    agent = support_agent
    evaluation = support_evaluation(agent, [ CALLS_LOOKUP, CORRECT ])
    policy = active_policy(support_evaluation(agent, [ CALLS_LOOKUP ]), grade_fraction: 1)
    add = lambda do |count|
      count.times do |index|
        row = index.even? ? result(evaluation) : result(policy.evaluation, source: "auto", policy: policy, outcome: "failed")
        criterion(row, 0, CALLS_LOOKUP, index.even? ? "passed" : "failed")
      end
    end

    add.call(5)
    few = statements { build }
    add.call(50)
    many = statements { build }
    assert_equal 55, Result.count
    assert_equal few.size, many.size, "5 results: #{few.size} statements; 55 results: #{many.size}"
  end

  test "the report starts from the results in its range, not from every trace" do
    connection = Result.connection
    skip "query plans are read from SQLite" unless connection.adapter_name.match?(/sqlite/i)

    agent = support_agent
    evaluation = support_evaluation(agent, [ CALLS_LOOKUP ])
    policy = active_policy(support_evaluation(agent, [ CALLS_LOOKUP ]), grade_fraction: 1)
    criterion(result(evaluation), 0, CALLS_LOOKUP, "passed")
    criterion(result(policy.evaluation, source: "auto", policy: policy), 0, CALLS_LOOKUP, "passed")
    3.times { reply_trace }

    sent = []
    callback = ->(*, payload) { sent << payload unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    ActiveRecord::Base.uncached { ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { report } }
    assert_response :ok

    tables = [ Result.table_name, CriterionResult.table_name ].join("|")
    planned = sent.filter_map do |payload|
      next unless payload[:sql].match?(/\ASELECT .* FROM "(#{tables})"/m)

      plan = connection.exec_query("EXPLAIN QUERY PLAN #{payload[:sql]}", "SQL", payload[:binds]).rows.map(&:last)
      [ payload[:sql], plan ]
    end
    assert planned.size >= 7, "the report reads the results in several statements"
    planned.each do |sql, plan|
      plan.grep(/#{Trace.table_name}/).each do |line|
        assert_match(/\ASEARCH #{Trace.table_name} .*USING INTEGER PRIMARY KEY/, line, "a trace is looked up by its id:\n#{sql}")
      end
    end
    sources = planned.find { |sql, _plan| sql.match?(/GROUP BY .*\."source", .*\."outcome", .*\."status"\z/) }
    assert sources, "the report counts results by source"
    assert sources.last.any? { |line| line.include?("index_active_agent_trace_eval_results_report") },
           "the count reads the results through their report index:\n#{sources.last.join("\n")}"
  end

  test "versions and the start of history" do
    agent = support_agent
    evaluation = support_evaluation(agent, [ ANSWERS, CORRECT ])
    old_version = Grading.digest(evaluation)
    oldest = reply_trace
    oldest.update_columns(created_at: Time.utc(2026, 11, 20, 8, 2, 11))
    2.times { result(evaluation, judge_model: "claude-haiku-4-5") }
    result(evaluation, judge_model: "claude-sonnet-4-5")
    evaluation.update!(criteria: [ ANSWERS, POLITE ])
    new_version = Grading.digest(evaluation)
    result(evaluation, judge_model: "claude-haiku-4-5")
    result(evaluation, judge_model: nil)

    body = build
    assert_equal [
      { "evaluation_id" => evaluation.id, "evaluation_name" => evaluation.name, "version" => new_version, "results" => 2, "current" => true,
        "judge_models" => [ "claude-haiku-4-5" ] },
      { "evaluation_id" => evaluation.id, "evaluation_name" => evaluation.name, "version" => old_version, "results" => 3, "current" => false,
        "judge_models" => %w[claude-haiku-4-5 claude-sonnet-4-5] }
    ], body["versions"]
    assert_equal "2026-11-20T08:02:11Z", body["history_starts_at"]
  end

  test "coverage, criteria and versions name their evaluation" do
    agent = support_agent
    graded = support_evaluation(agent, [ CALLS_LOOKUP ], name: "Reply tool use")
    archived = support_evaluation(agent, [ ANSWERS ], name: "Old reply check")
    policy = active_policy(graded, grade_fraction: 1)
    criterion(result(graded, source: "auto", policy: policy), 0, CALLS_LOOKUP, "passed")
    criterion(result(archived), 0, ANSWERS, "passed")
    archived.update!(config: (archived.config || {}).merge("archived_at" => Time.current.iso8601))

    body = report
    assert_response :ok
    names = { graded.id => "Reply tool use", archived.id => "Old reply check" }
    entries = body["coverage"] + body["criteria"] + body["versions"]
    assert_equal [ graded.id, archived.id ].sort, entries.map { |entry| entry["evaluation_id"] }.uniq.sort
    entries.each { |entry| assert_equal names.fetch(entry["evaluation_id"]), entry["evaluation_name"], entry.inspect }
  end

  # --- scope ---------------------------------------------------------------------

  test "the report shows only the caller's rows" do
    mine, theirs = two_tenants
    my_agent = tenant_agent(mine)
    their_agent = tenant_agent(theirs)
    my_evaluation = support_evaluation(my_agent, [ CALLS_LOOKUP, ANSWERS ])
    their_evaluation = support_evaluation(their_agent, [ CALLS_LOOKUP, ANSWERS ])
    my_policy = active_policy(my_evaluation, grade_fraction: 1)
    their_policy = active_policy(their_evaluation, grade_fraction: 1)

    my_trace = reply_trace(service: "tenant-#{mine.id}")
    my_trace.update_columns(created_at: 1.hour.ago)
    their_trace = reply_trace(service: "tenant-#{theirs.id}")
    their_trace.update_columns(created_at: 2.days.ago)

    mine_manual = result(my_evaluation, trace: reply_trace(service: "tenant-#{mine.id}"), judge_calls: 1, judge_input_tokens: 10)
    criterion(mine_manual, 0, CALLS_LOOKUP, "passed")
    mine_auto = result(my_evaluation, source: "auto", policy: my_policy, trace: my_trace, outcome: "failed")
    criterion(mine_auto, 0, CALLS_LOOKUP, "failed")
    my_suite = suite_evaluation(my_agent)
    suite_run(my_suite, %w[passed])

    [ their_trace, reply_trace(service: "tenant-#{theirs.id}") ].each do |trace|
      row = result(their_evaluation, source: "auto", policy: their_policy, trace: trace, outcome: "unscorable", judge_calls: 5,
                                     judge_unpriced_calls: 5, judge_input_tokens: 500, judge_output_tokens: 50, judge_cost_usd: "2.5")
      criterion(row, 0, CALLS_LOOKUP, "unscorable", reason: "content_not_captured")
    end
    their_suite = suite_evaluation(their_agent)
    suite_run(their_suite, %w[failed errored])
    suite_run(their_suite, %w[passed], external_run_id: "their-published-run")
    their_evaluation.evaluation_runs.create!(status: :complete, completed_at: Time.current)
    their_project = ActionAgent::Project.create!(name: "Theirs", repository: "acme/theirs", target_agent: their_agent, account_id: theirs.id)
    crossed = result(their_evaluation, trace: reply_trace(service: "tenant-#{mine.id}"))
    reversed = result(my_evaluation, trace: reply_trace(service: "tenant-#{theirs.id}"))

    body = report
    assert_response :ok
    assert_equal({ "total" => 1, "passed" => 1, "failed" => 0, "unscorable" => 0, "error" => 0, "pending" => 0 }, counts(body, "manual"))
    assert_equal({ "total" => 1, "passed" => 0, "failed" => 1, "unscorable" => 0, "error" => 0, "pending" => 0 }, counts(body, "auto"))
    assert_equal 1, body.dig("sources", "scenario_replay", "total")
    assert_equal({ "generation_sampling_runs" => 0, "imported_runs" => 0 }, body["not_included"])
    assert_equal [ my_evaluation.id ], body["criteria"].map { |row| row["evaluation_id"] }.uniq
    assert_equal [ 1, 0, 10, 0, "0.0" ], body["judge"].values_at("calls", "unpriced_calls", "input_tokens", "output_tokens", "cost_usd")
    assert_equal [ my_policy.id ], body["coverage"].map { |row| row["policy_id"] }
    assert_equal 2, coverage_of(body, my_policy)["candidates"], "only the caller's traces that arrived since the activation"
    assert_equal [ my_evaluation.id ], body["versions"].map { |row| row["evaluation_id"] }
    assert_equal [ mine_auto.id, mine_manual.id ].sort, body["rows"].map { |row| row["id"] }.sort
    assert_not_includes body["rows"].map { |row| row["id"] }, crossed.id
    assert_not_includes body["rows"].map { |row| row["id"] }, reversed.id
    assert_equal my_trace.reload.created_at.utc.iso8601, body["history_starts_at"]

    { agent_id: their_agent.id, evaluation_id: their_evaluation.id, project_id: their_project.id }.each do |name, id|
      report(name => id)
      assert_response :not_found, name.to_s
    end
    assert_equal [ mine_auto.id, mine_manual.id ].sort, report(agent_id: my_agent.id)["rows"].map { |row| row["id"] }.sort
    assert_response :ok
  end
end
