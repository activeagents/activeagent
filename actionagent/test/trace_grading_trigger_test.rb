# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# A stored trace that an active policy covers is graded in the background,
# once: storing it only enqueues an AutoTraceEvaluationJob, and the job
# checks everything again before it grades. Ingest is never slowed or made
# to fail by any of it.
class TraceGradingTriggerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include TraceEvaluationHelpers

  Trigger = ActionAgent::TraceGrading::Trigger
  Grading = ActionAgent::TraceGrading
  Budget = ActionAgent::TraceGrading::Budget
  AutoJob = ActionAgent::AutoTraceEvaluationJob
  Job = ActionAgent::TraceEvaluationJob
  Policy = ActionAgent::TraceEvaluationPolicy
  Result = ActionAgent::TraceEvaluationResult
  CriterionResult = ActionAgent::TraceEvaluationCriterionResult
  Trace = ActionAgent::TelemetryTrace

  # A trace model whose tenant is its service name, so a multi-tenant scope
  # can be exercised without an account column on the dummy app's table.
  class TenantTrace < ActionAgent::TelemetryTrace
    def self.for_account(account)
      where(service_name: "tenant-#{account&.id}")
    end
  end

  # A host's own trace model, built on the dashboard's.
  class HostTrace < ActionAgent::TelemetryTrace
  end

  # A host trace model that does not inherit from the dashboard's, so its
  # traces never pass the dashboard's ingest.
  class ForeignTrace < ActiveRecord::Base
    self.table_name = ActionAgent::TelemetryTrace.table_name

    def self.for_account(_account)
      all
    end
  end

  JudgeDown = Class.new(StandardError)

  # A queue adapter whose backend is down: every enqueue raises.
  class RefusingQueue
    attr_reader :calls

    def enqueue(*)
      @calls = @calls.to_i + 1
      raise "queue down"
    end

    def enqueue_at(*) = enqueue
    # Asked when the job leaves the choice to its adapter.
    def enqueue_after_transaction_commit? = true
  end

  # A queue adapter whose backend is down and says so the way ActiveJob
  # expects: it raises ActiveJob::EnqueueError, which ActiveJob rescues, so
  # perform_later answers false instead of raising.
  class FailingQueue
    attr_reader :calls

    def enqueue(*)
      @calls = @calls.to_i + 1
      raise ActiveJob::EnqueueError, "queue database unreachable"
    end

    def enqueue_at(*) = enqueue
    def enqueue_after_transaction_commit? = false
  end

  API = "/activeagents/api"

  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  CALLS_LOOKUP = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order" } }.freeze
  CORRECT = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "Is the answer correct?" } }.freeze
  POLITE = { "key" => "polite", "type" => "llm_judge", "config" => { "prompt" => "Is the answer polite?" } }.freeze

  CONSENT = { acknowledge_provider_processing: true, acknowledge_open_ingest: true }.freeze

  setup do
    Result.delete_all
    Policy.delete_all
    Trace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
    ActionAgent::ProviderKey.delete_all
    Trigger.reset!
  end

  teardown do
    Trigger.reset!
    ActionAgent.multi_tenant = false
    ActionAgent.user_class = nil
    ActionAgent.account_class = nil
    ActionAgent.trace_model_class = nil
    ActionAgent.current_account_resolver = nil
  end

  # --- helpers -----------------------------------------------------------------

  def loaded(trace)
    Trace.find(trace.id)
  end

  def rows(result)
    CriterionResult.where(trace_evaluation_result_id: result.id).order(:position).index_by(&:criterion_key)
  end

  # [trace id, policy id] of every AutoTraceEvaluationJob enqueued so far.
  def auto_job_args
    enqueued_jobs.select { |job| job["job_class"] == AutoJob.name }.map { |job| job["arguments"] }
  end

  # The AutoTraceEvaluationJobs the block enqueued.
  def auto_jobs_during
    before = auto_job_args.size
    yield
    auto_job_args.drop(before)
  end

  def grading_job_ids
    enqueued_jobs.select { |job| job["job_class"] == Job.name }.map { |job| job["arguments"].first }
  end

  def post_traces(*payloads)
    post "#{API}/traces", params: { traces: payloads }, as: :json
  end

  # The SQL statements the block sent to the database, leaving out the
  # schema reads and, unless +internal+, the transaction statements (BEGIN,
  # SAVEPOINT and the like). The query cache is off meanwhile, so a lookup
  # an earlier statement already made is sent again and counted.
  def statements(internal: false)
    sql = []
    ignored = internal ? %w[SCHEMA] : %w[SCHEMA TRANSACTION]
    callback = ->(*, payload) { sql << payload[:sql] unless ignored.include?(payload[:name]) }
    Trace.uncached { ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield } }
    sql
  end

  # What the block logged, one "SEVERITY message" line per entry.
  def logged
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io).tap do |logger|
      logger.formatter = ->(severity, _time, _program, message) { "#{severity} #{message}\n" }
    end
    yield
    io.string
  ensure
    Rails.logger = original
  end

  # An active rules-only policy grading every trace of +agent+.
  def rules_policy(agent = support_agent, criteria = [ ANSWERS ], **settings)
    active_policy(support_evaluation(agent, criteria), grade_fraction: 1, **settings)
  end

  # An active policy whose evaluation asks the judge, grading every trace.
  def judged_policy(agent = support_agent, criteria = [ ANSWERS, CORRECT ], **settings)
    evaluation = support_evaluation(agent, criteria)
    with_judge(counting_judge) { active_policy(evaluation, grade_fraction: 1, judge_call_cap: 10, **settings) }
  end

  def auto_results(trace)
    Result.where(telemetry_trace_id: trace.id, source: "auto")
  end

  # A multi-tenant install with two tenants, signed in as the first.
  def two_tenants
    ActionAgent.user_class = "User"
    ActionAgent.account_class = "User"
    ActionAgent.multi_tenant = true
    ActionAgent.trace_model_class = "TraceGradingTriggerTest::TenantTrace"
    mine = User.create!(email: "mine-#{SecureRandom.hex(3)}@example.com", name: "Mine", age: 30)
    theirs = User.create!(email: "theirs-#{SecureRandom.hex(3)}@example.com", name: "Theirs", age: 30)
    ActionAgent.current_account_resolver = ->(_controller) { mine }
    [ mine, theirs ]
  end

  def tenant_agent(user)
    ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai", model: "gpt-4o-mini", user_id: user.id)
  end

  # --- storing a trace ---------------------------------------------------------

  test "an eligible trace is graded in the background" do
    post_traces(reply_payload)
    plain = [ response.status, response.body ]
    assert_empty auto_job_args

    policy = judged_policy
    judge = counting_judge
    trace = nil
    with_judge(judge) do
      assert_difference -> { Trace.count } do
        post_traces(reply_payload)
      end
      trace = Trace.order(:id).last
    end

    assert_equal plain, [ response.status, response.body ], "the response is the one without a policy"
    assert_equal [ [ trace.id, policy.id ] ], auto_job_args
    assert_equal 0, Result.count, "nothing is written before the job runs"
    assert_empty judge.prompts, "the judge is not asked during ingest"

    with_judge(judge) { perform_enqueued_jobs(only: AutoJob) }
    assert_equal [ "complete", "passed" ], auto_results(trace).sole.then { |result| [ result.status, result.outcome ] }
    assert_equal 1, judge.prompts.size
  end

  test "no policy costs one lookup" do
    trace = loaded(reply_trace)

    sql = statements { assert_nil Trigger.call(trace) }
    assert_equal 1, sql.size, sql.inspect
    assert_includes sql.first, Policy.table_name

    trace.agent_class = nil
    assert_empty statements { assert_nil Trigger.call(trace) }, "no query for a trace with no agent class"

    trace.agent_class = "SupportAgent"
    without_trace_evaluation_tables do
      assert_empty statements { assert_nil Trigger.call(trace) }
    end
  end

  test "the trigger works in a savepoint inside a caller's transaction" do
    trace = loaded(reply_trace)
    assert Trace.connection.transaction_open?, "a transactional test holds a transaction open"

    sql = statements(internal: true) { Trigger.call(trace) }
    assert_equal 1, sql.count { |statement| statement.start_with?("SAVEPOINT") }, sql.inspect
  end

  test "ineligible traces are not enqueued" do
    agent = mirrored_support_agent
    policy = rules_policy(agent)

    assert_equal [ policy.id ], auto_jobs_during { reply_trace }.map(&:last), "an eligible trace is enqueued"
    assert_empty auto_jobs_during { reply_trace(status: "ERROR") }, "status ERROR"
    assert_empty auto_jobs_during { reply_trace(status: "UNSET") }, "status UNSET"
    assert_empty auto_jobs_during { Trace.ingest_otlp(reply_payload, { "protocol" => "otlp" }) }, "an OTLP first batch"
    assert_empty auto_jobs_during { reply_trace(awaiting_input: true) }, "awaiting input"
    tagged = trace_span(SecureRandom.hex(16), "eval.replay", "span", parent: { "span_id" => SecureRandom.hex(8) }, at: Time.current,
                        attributes: { "eval.run_id" => "run-1" })
    assert_empty auto_jobs_during { reply_trace(extra_spans: [ tagged ]) }, "eval.run_id on a child span"
    assert_empty auto_jobs_during { reply_trace(timestamp: 25.hours.ago) }, "25 hours old"
    assert_empty auto_jobs_during { dashboard_run_trace(agent: agent) }, "a dashboard run"

    control = nil
    assert_equal 1, auto_jobs_during { control = dashboard_run_trace(agent: agent, service: SUPPORT_SERVICE) }.size,
                 "the same trace under the application's service name is enqueued"
    assert_equal [ agent.id, SUPPORT_SERVICE ], [ control.agent_id, control.service_name ]
  end

  test "a policy grades its own agent's traces only" do
    observed = support_agent
    own = rules_policy(observed)
    assert_empty auto_jobs_during { reply_trace(agent_class: "BillingAgent") }, "a trace of another class"
    assert_empty auto_jobs_during { reply_trace(action: "title") }, "an observed reply agent does not grade a title trace"
    assert_equal [ own.id ], auto_jobs_during { reply_trace }.map(&:last)
    own.transition!("disabled")

    mirrored = rules_policy(mirrored_support_agent, agent_action: "reply")
    reply = nil
    assert_equal [ mirrored.id ], auto_jobs_during { reply = reply_trace }.map(&:last)
    assert_equal observed.id, reply.agent_id, "the registrar attributed the reply trace to the observed record"
    assert_empty auto_jobs_during { reply_trace(action: "title") }, "the policy names the reply action"
    mirrored.transition!("disabled")

    named = rules_policy(ActionAgent::Agent.create!(name: "Support", provider: "openai", model: "gpt-4o-mini"))
    assert_equal [ named.id ], auto_jobs_during { reply_trace }.map(&:last), "an agent named Support owns SupportAgent's traces"
  end

  test "the sample is applied at the trigger" do
    policy = rules_policy(mirrored_support_agent, grade_fraction: 0)
    assert_empty auto_jobs_during { 20.times { reply_trace } }

    policy.update_settings!({ grade_fraction: 1 })
    assert_equal 20, auto_jobs_during { 20.times { reply_trace } }.size

    policy.update_settings!({ grade_fraction: 0.5 })
    traces = []
    enqueued = auto_jobs_during { 40.times { traces << reply_trace } }
    sampled = traces.select { |trace| policy.samples?(trace) }.map(&:id)
    assert_equal sampled, enqueued.map(&:first)
    assert_includes 1..39, sampled.size, "the sample is neither empty nor every trace"
  end

  test "disabling and pausing stop new grading jobs" do
    policy = rules_policy
    policy.transition!("paused")
    assert_empty auto_jobs_during { reply_trace }, "paused"
    policy.transition!("disabled")
    assert_empty auto_jobs_during { reply_trace }, "disabled"

    queued = rules_policy(mirrored_support_agent)
    trace = reply_trace
    assert_equal [ [ trace.id, queued.id ] ], auto_job_args.last(1)
    queued.transition!("disabled")
    perform_enqueued_jobs(only: AutoJob)
    assert_equal 0, Result.count, "a job queued while the policy was active writes nothing once it is disabled"

    judged = judged_policy(support_agent, [ CORRECT ])
    pending = 2.times.map { Result.claim!(trace: loaded(reply_trace), evaluation: judged.evaluation, source: "auto", policy: judged).first }
    clear_enqueued_jobs
    judge = counting_judge
    put "#{API}/evaluations/#{judged.evaluation_id}/trace_policy", params: { policy: { state: "disabled" } }, as: :json
    assert_response :ok
    assert_equal pending.map(&:id).sort, grading_job_ids.sort

    with_judge(judge) { perform_enqueued_jobs(only: Job) }
    assert_equal %w[complete complete], pending.map { |result| result.reload.status }
    assert_equal %w[policy_inactive policy_inactive], pending.map { |result| rows(result)["correct"].reason }
    assert_empty judge.prompts, "no judge call after the policy was disabled"
  end

  test "a cap the loaded counters show reached is not enqueued for" do
    freeze_time
    judged = judged_policy(support_agent, [ CORRECT ], judge_call_cap: 5)
    judged.update_columns(period_started_at: Budget.period_start(judged), period_judge_calls: 5)
    rules = rules_policy(mirrored_support_agent)
    rules.update_columns(period_started_at: Budget.period_start(rules), period_judge_calls: 5)

    assert_equal [ rules.id ], auto_jobs_during { reply_trace }.map(&:last), "only the rules-only policy ignores the judge cap"

    rules.update_columns(period_results: rules.result_cap)
    assert_empty auto_jobs_during { reply_trace }, "nor once the period's results reach the result cap"
  end

  test "a policy whose evaluation stops asking the judge stops counting the judge caps" do
    freeze_time
    policy = judged_policy(mirrored_support_agent, [ ANSWERS, CORRECT ], judge_call_cap: 1)
    policy.update_columns(period_started_at: Budget.period_start(policy), period_judge_calls: 1)
    assert_empty auto_jobs_during { reply_trace }, "the judge call cap is reached"

    policy.evaluation.update!(criteria: [ ANSWERS ], judge_kind: "rules")
    assert_equal [ policy.id ], auto_jobs_during { reply_trace }.map(&:last), "a rules-only evaluation ignores the judge caps"
    assert_nil Budget.exhausted(policy.reload), "nor does the policy panel show one reached"

    policy.evaluation.update!(criteria: [ ANSWERS, CORRECT ], judge_kind: "llm")
    assert policy.reload.needs_judge
    assert_empty auto_jobs_during { reply_trace }, "asking the judge again counts the caps again"
  end

  # --- ingest never fails ------------------------------------------------------

  test "ingest never fails" do
    rules_policy
    trace = nil
    log = logged { Policy.stub(:matching, ->(*) { raise "boom" }) { trace = reply_trace } }
    assert trace.persisted?
    assert_equal trace, Trace.find(trace.id)
    assert_equal 1, log.lines.count { |line| line.start_with?("WARN") && line.include?("boom") }, log

    rules_policy(support_agent, [ CALLS_LOOKUP ])
    offered = []
    refusing = lambda do |*args|
      offered << args
      raise "queue down"
    end
    log = logged { AutoJob.stub(:perform_later, refusing) { trace = reply_trace } }
    assert Trace.exists?(trace.id), "the trace is stored"
    assert_equal 2, offered.size, "both matching policies were offered"
    assert_equal 2, log.lines.count { |line| line.start_with?("WARN") && line.include?("queue down") }, log
    stored = loaded(trace)
    assert_empty statements { Trigger.call(stored) }, "the trigger stands down after a failed enqueue"
    assert_empty auto_job_args

    Trigger.reset!
    log = logged do
      AutoJob.stub(:queue_adapter_name, "inline") { 2.times { reply_trace } }
    end
    assert_empty auto_job_args, "nothing is enqueued while jobs run inline"
    assert_equal 0, Result.count, "nothing is performed"
    assert_equal 1, log.lines.count { |line| line.start_with?("INFO") && line.include?("inline") }, "said once per process"
  end

  test "an enqueue the queue defers to the caller's commit cannot fail the caller" do
    rules_policy(mirrored_support_agent)
    refusing = RefusingQueue.new

    traces = nil
    log = logged do
      # Stubbed rather than assigned, so the job class keeps reading both
      # settings from ActiveJob::Base once the test is over.
      AutoJob.stub(:queue_adapter, refusing) do
        AutoJob.stub(:enqueue_after_transaction_commit, true) do
          assert_nothing_raised { ActiveRecord::Base.transaction { traces = 3.times.map { reply_trace } } }
        end
      end
    end
    traces.each { |trace| assert Trace.exists?(trace.id), "the trace is stored" }
    assert_equal 1, refusing.calls, "the first enqueue ran once the caller committed, and the others stood down after it failed"
    assert_equal 1, log.lines.count { |line| line.start_with?("WARN") && line.include?("queue down") }, log
    stored = loaded(traces.first)
    assert_empty statements { Trigger.call(stored) }, "the trigger stands down after the failed enqueue"

    Trigger.reset!
    rolled_back = nil
    assert_empty auto_jobs_during {
      ActiveRecord::Base.transaction do
        rolled_back = reply_trace
        raise ActiveRecord::Rollback
      end
    }, "a trace whose transaction rolled back is not offered"
    assert_not Trace.exists?(rolled_back.id)
  end

  test "an enqueue the queue refuses without raising stands the trigger down too" do
    rules_policy(mirrored_support_agent)
    failing = FailingQueue.new

    traces = nil
    log = logged { AutoJob.stub(:queue_adapter, failing) { traces = 3.times.map { reply_trace } } }
    traces.each { |trace| assert Trace.exists?(trace.id), "the trace is stored" }
    assert_equal 1, failing.calls, "the first enqueue failed, and the traces after it stood down"
    assert_equal 1, log.lines.count { |line| line.start_with?("WARN") && line.include?("trace grading enqueue failed") }, log
    assert_includes log, "ActiveJob::EnqueueError: queue database unreachable", "the queue's own message is logged"
    stored = loaded(traces.first)
    assert_empty statements { Trigger.call(stored) }, "the trigger stands down after the failed enqueue"
  end

  test "an enqueue a callback aborts is skipped without standing the trigger down" do
    rules_policy(mirrored_support_agent)
    abort_once = true
    callback = lambda do |_job|
      next unless abort_once

      abort_once = false
      throw :abort
    end

    AutoJob.set_callback(:enqueue, :before, callback)
    begin
      log = logged { assert_empty auto_jobs_during { reply_trace }, "the aborted job is not enqueued" }
      assert_not_includes log, "trace grading enqueue failed", "an abort is not a queue failure"
      assert_equal 1, auto_jobs_during { reply_trace }.size, "the next trace is offered at once"
    ensure
      AutoJob.skip_callback(:enqueue, :before, callback)
    end
  end

  test "every writer of a new trace offers it" do
    rules_policy(mirrored_support_agent)

    store = ActiveAgent::Telemetry::Configuration.new.tap { |config| config.local_storage = true }.local_store
    assert_equal 1, auto_jobs_during { store.call(reply_payload, {}) }.size, "the framework's local store"

    ActionAgent.trace_model_class = "TraceGradingTriggerTest::HostTrace"
    assert_equal 1, auto_jobs_during { post_traces(reply_payload) }.size, "a host's subclass of the trace model"
    ActionAgent.trace_model_class = nil

    arriving = reply_trace(sdk_info: { "protocol" => "otlp" })
    late = trace_span(arriving.trace_id, "tool.lookup_order", "tool", parent: arriving.spans.first, at: Time.current)
    assert_empty auto_jobs_during { arriving.absorb_otlp_spans!([ late ]) }, "later OpenTelemetry spans"

    whole = reply_trace
    segment = trace_span(whole.trace_id, "SupportAgent.reply", "root", at: 1.minute.from_now, attributes: { "agent.action" => "reply" })
    assert_empty auto_jobs_during { whole.append_segment!([ segment ]) }, "a resumed run's later segment"
  end

  # --- one result per trace ------------------------------------------------------

  test "duplicate deliveries give one result" do
    policy = judged_policy
    judge = counting_judge
    payload = reply_payload

    with_judge(judge) { 2.times { post_traces(payload) } }
    assert_equal 1, auto_job_args.size
    args = auto_job_args.sole

    with_judge(judge) do
      perform_enqueued_jobs(only: AutoJob)
      AutoJob.perform_now(*args)
    end
    assert_equal 1, Result.count
    assert_equal 1, judge.prompts.size
    assert_equal 1, policy.reload.period_results
  end

  test "the automatic result names its policy and rubric" do
    policy = judged_policy
    trace = reply_trace
    with_judge(counting_judge) { perform_enqueued_jobs(only: AutoJob) }

    result = auto_results(trace).sole
    assert_equal [ "auto", policy.evaluation_id, policy.id ], [ result.source, result.evaluation_id, result.policy_id ]
    assert_equal Grading.digest(policy.evaluation), result.evaluation_digest
    assert_equal policy.reload.snapshot, result.policy_snapshot
  end

  test "a trace points to all its results" do
    policy = rules_policy
    trace = reply_trace
    post "#{API}/traces/#{trace.id}/evaluations", params: { evaluation_id: policy.evaluation_id }, as: :json
    assert_response :accepted
    perform_enqueued_jobs

    get "#{API}/traces/#{trace.id}/evaluations"
    assert_response :ok
    listed = response.parsed_body["results"]
    assert_equal Result.where(telemetry_trace_id: trace.id).pluck(:id).sort, listed.map { |row| row["id"] }.sort
    assert_equal %w[auto manual], listed.map { |row| row["source"] }.sort
  end

  # --- the job -------------------------------------------------------------------

  test "the job checks again" do
    policy = rules_policy(mirrored_support_agent)
    trace = reply_trace
    AutoJob.perform_now(trace.id, policy.id)
    assert_equal 1, auto_results(trace).count, "control: a job for an eligible trace grades it"
    Result.delete_all

    Grading.stub(:available?, false) { AutoJob.perform_now(trace.id, policy.id) }
    assert_equal 0, Result.count, "the tables are not available"

    errored = reply_trace(status: "ERROR")
    AutoJob.perform_now(errored.id, policy.id)
    waiting = reply_trace(awaiting_input: true)
    AutoJob.perform_now(waiting.id, policy.id)
    assert_equal 0, Result.count, "an ERROR trace and a trace awaiting input"

    reserved = policy.reload.period_results
    {
      "an evaluation run's own trace" => reply_trace(eval_tag: true),
      "a dashboard run" => dashboard_run_trace(agent: policy.agent),
      "a trace imported long after it happened" => reply_trace(timestamp: 25.hours.ago)
    }.each do |label, ineligible|
      assert_not_nil Grading.trace_for(policy.evaluation, ineligible.id), "#{label} is the agent's trace"
      AutoJob.perform_now(ineligible.id, policy.id)
      assert_equal 0, Result.count, label
    end
    assert_equal [ "active", nil, reserved ], policy.reload.then { |row| [ row.state, row.pause_reason, row.period_results ] },
                 "an ineligible trace takes nothing from the budget and leaves the policy active"

    observed = rules_policy(support_agent)
    observed_reserved = observed.period_results
    judge_call = reply_trace(agent: observed.agent, agent_class: ActionAgent::EvaluationRunnerService::JUDGE_AGENT_NAME, action: "score")
    assert_not_nil Grading.trace_for(observed.evaluation, judge_call.id), "the judge's trace attributed to an ordinary agent is that agent's trace"
    AutoJob.perform_now(judge_call.id, observed.id)
    assert_equal 0, Result.count, "the judge's trace attributed to an ordinary agent"
    assert_equal [ "active", nil, observed_reserved ], observed.reload.then { |row| [ row.state, row.pause_reason, row.period_results ] },
                 "the judge's trace takes nothing from the budget and leaves the policy active"

    # A trace whose result is already claimed takes nothing from the budget,
    # so the budget's own check for an active policy is not what stops it.
    held = Result.claim!(trace: loaded(trace), evaluation: policy.evaluation, source: "auto", policy: policy).first
    policy.transition!("paused")
    AutoJob.perform_now(trace.id, policy.id)
    assert_not held.reload.complete?, "the policy is paused"
    Result.delete_all
    policy.transition!("active")

    policy.agent.update!(agent_class_name: "BillingAgent")
    AutoJob.perform_now(trace.id, policy.id)
    assert_equal 0, Result.count, "the trace's class no longer matches the agent"
    policy.agent.update!(agent_class_name: "SupportAgent")

    gone = reply_trace
    Trace.where(id: gone.id).delete_all
    AutoJob.perform_now(gone.id, policy.id)
    assert_equal 0, Result.count, "the trace was deleted"

    policy.destroy!
    AutoJob.perform_now(trace.id, policy.id)
    assert_equal 0, Result.count, "the policy is gone"

    judge_trace = reply_trace(agent_class: ActionAgent::EvaluationRunnerService::JUDGE_AGENT_NAME, action: "score")
    judge_agent = ActionAgent::Agent.find(loaded(judge_trace).agent_id)
    forced = forced_policy(support_evaluation(judge_agent, [ ANSWERS ]))
    AutoJob.perform_now(judge_trace.id, forced.id)
    assert_equal 0, Result.count, "the judge's own trace"
    assert_equal [ "paused", "evaluation_incompatible" ], forced.reload.then { |row| [ row.state, row.pause_reason ] },
                 "an evaluation of the judge's own agent stops the job before the trace is read"
  end

  test "the job brings what its policy matches on up to date" do
    policy = judged_policy(mirrored_support_agent)
    assert_equal [ "SupportAgent", true ], [ policy.trace_agent_class, policy.needs_judge ]
    trace = reply_trace

    policy.agent.update!(agent_class_name: "BillingAgent")
    policy.evaluation.update!(criteria: [ ANSWERS ], judge_kind: "rules")
    AutoJob.perform_now(trace.id, policy.id)

    policy.reload
    assert_equal [ "BillingAgent", false ], [ policy.trace_agent_class, policy.needs_judge ]
    assert_equal 0, Result.count, "the trace's class no longer matches the agent"
  end

  test "a trace not yet committed is tried once more" do
    freeze_time
    policy = rules_policy
    missing = Trace.maximum(:id).to_i + 1_000

    AutoJob.perform_now(missing, policy.id)
    assert_enqueued_with(job: AutoJob, args: [ missing, policy.id, true ], at: 30.seconds.from_now)
    assert_equal 1, auto_job_args.size

    AutoJob.perform_now(missing, policy.id, true)
    assert_equal 1, auto_job_args.size, "the second try does not enqueue again"
    assert_equal 0, Result.count
  end

  test "a policy that cannot grade is paused, not run" do
    rules = rules_policy(mirrored_support_agent)
    trace = reply_trace
    rules.evaluation.archive!
    perform_enqueued_jobs(only: AutoJob)
    assert_equal 0, auto_results(trace).count
    assert_equal [ "paused", "evaluation_incompatible" ], rules.reload.then { |row| [ row.state, row.pause_reason ] }
    assert_empty auto_jobs_during { reply_trace }, "a paused policy enqueues nothing"

    judged = judged_policy(support_agent, [ CORRECT ])
    trace = reply_trace
    assert_equal [ judged.id ], auto_job_args.map(&:last).last(1)
    ActiveAgent.stub(:configuration, {}) { perform_enqueued_jobs(only: AutoJob) }
    assert_equal 0, auto_results(trace).count
    assert_equal [ "paused", "judge_unavailable" ], judged.reload.then { |row| [ row.state, row.pause_reason ] }
    assert_empty auto_jobs_during { reply_trace }, "a paused policy enqueues nothing"
  end

  test "a judge criterion added after enabling pauses the policy until the judge's terms are met" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    policy = Policy.create!(evaluation: evaluation, grade_fraction: 1, judge_call_cap: 10).transition!("active", open_ingest_acknowledged: true)
    assert_nil policy.provider_ack_at, "a rules-only evaluation asks nobody about the judge's provider"

    evaluation.update!(criteria: [ ANSWERS, CORRECT ], judge_kind: "llm")
    trace = reply_trace
    judge = counting_judge
    with_judge(judge) { perform_enqueued_jobs(only: AutoJob) }
    assert_empty judge.prompts
    assert_equal 0, auto_results(trace).count
    assert_equal [ "paused", "acknowledgement_required" ], policy.reload.then { |row| [ row.state, row.pause_reason ] }

    error = assert_raises(Policy::Refused) { with_judge(judge) { policy.transition!("active") } }
    assert_equal "acknowledgement_required", error.code
    with_judge(judge) { policy.transition!("active", acknowledged: true) }
    trace = reply_trace
    with_judge(judge) { perform_enqueued_jobs(only: AutoJob) }
    assert_equal [ "complete", "passed" ], auto_results(trace).sole.then { |result| [ result.status, result.outcome ] }
    assert_equal 1, judge.prompts.size

    rules = support_evaluation(mirrored_support_agent, [ ANSWERS ])
    capped = active_policy(rules, grade_fraction: 1, judge_call_cap: 0)
    rules.update!(criteria: [ ANSWERS, CORRECT ], judge_kind: "llm")
    trace = reply_trace
    with_judge(judge) { AutoJob.perform_now(trace.id, capped.id) }
    assert_equal 1, judge.prompts.size
    assert_equal [ "paused", "judge_call_cap_zero" ], capped.reload.then { |row| [ row.state, row.pause_reason ] }
  end

  test "a policy whose judge call cap is 0 is paused on the next trace once its evaluation asks the judge" do
    freeze_time
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    policy = active_policy(evaluation, grade_fraction: 1, judge_call_cap: 0, cap_period: "month")
    graded = reply_trace
    perform_enqueued_jobs(only: AutoJob)
    assert_equal "complete", auto_results(graded).sole.status
    assert_equal 1, policy.reload.period_results, "the period running now has counted a result"

    evaluation.update!(criteria: [ ANSWERS, CORRECT ], judge_kind: "llm")
    assert policy.reload.needs_judge
    assert_nil Budget.exhausted(policy), "no cap was reached: the judge may not be asked at all"

    judge = counting_judge
    trace = nil
    assert_equal [ policy.id ], auto_jobs_during { trace = reply_trace }.map(&:last)
    with_judge(judge) { perform_enqueued_jobs(only: AutoJob) }
    assert_empty judge.prompts
    assert_equal 0, auto_results(trace).count
    assert_equal [ "paused", "judge_call_cap_zero", 1, 0 ],
                 policy.reload.then { |row| [ row.state, row.pause_reason, row.period_results, row.period_judge_calls ] }
  end

  test "a policy is paused rather than let its judge move onto the host's credentials" do
    mine, = two_tenants
    agent = tenant_agent(mine)
    host = { anthropic: { access_token: "synthetic-host" }, openai: { access_token: "synthetic-host" } }
    own_key = -> { ActionAgent::ProviderKey.create!(provider: "anthropic", account_id: mine.id, credential: "synthetic-tenant-key") }
    judge = counting_judge
    paused = lambda do |policy, change|
      trace = reply_trace(service: "tenant-#{mine.id}")
      AutoJob.perform_now(trace.id, policy.id)
      assert_equal 0, auto_results(trace).count, change
      assert_equal [ "paused", "judge_on_host_credentials" ], policy.reload.then { |row| [ row.state, row.pause_reason ] }, change
    end

    ActiveAgent.stub(:configuration, host) do
      with_judge(judge) do
        rules = support_evaluation(agent, [ ANSWERS ])
        added = active_policy(rules, grade_fraction: 1, judge_call_cap: 100)
        rules.update!(criteria: [ ANSWERS, CORRECT ], judge_kind: "llm")
        paused.call(added, "a judge criterion added after enabling")

        key = own_key.call
        keyed = active_policy(support_evaluation(agent, [ CORRECT ]), grade_fraction: 1, judge_call_cap: 10)
        key.destroy!
        paused.call(keyed, "the owner's provider key removed")

        ActionAgent.trace_grading_on_host_credentials = true
        allowed = active_policy(support_evaluation(agent, [ CORRECT ]), grade_fraction: 1, judge_call_cap: 10)
        ActionAgent.trace_grading_on_host_credentials = false
        paused.call(allowed, "the host's permission withdrawn")
      end

      replacing_methods(ActionAgent::TraceGrader, judge_class: -> { judge }) do
        own_key.call
        pinned = support_evaluation(agent, [ CORRECT ], judge_model: "anthropic/claude-haiku-4-5")
        repinned = active_policy(pinned, grade_fraction: 1, judge_call_cap: 10)
        patch "#{API}/evaluations/#{pinned.id}", params: { evaluation: { judge_model: "openai/gpt-4o-mini" } }, as: :json
        assert_response :ok
        paused.call(repinned, "the judge pinned to a provider only the host has a key for")
      end
    end
    assert_empty judge.prompts
  ensure
    ActionAgent.trace_grading_on_host_credentials = false
  end

  test "the result cap bounds the results of a period" do
    policy = rules_policy(support_agent, result_cap: 2)
    traces = 3.times.map { reply_trace }
    assert_equal 3, auto_job_args.size, "the loaded counters show room for each"

    perform_enqueued_jobs(only: AutoJob)
    assert_equal 2, Result.count
    assert_equal 2, policy.reload.period_results

    graded = traces.find { |trace| auto_results(trace).exists? }
    AutoJob.perform_now(graded.id, policy.id)
    assert_equal 2, policy.reload.period_results, "a trace that has its result reserves nothing"
  end

  test "the sweep finishes stuck results" do
    policy = rules_policy
    stuck = Result.claim!(trace: loaded(reply_trace), evaluation: policy.evaluation, source: "auto", policy: policy).first
    recent = Result.claim!(trace: loaded(reply_trace), evaluation: policy.evaluation, source: "auto", policy: policy).first
    stuck.update_columns(updated_at: 10.minutes.ago)
    recent.update_columns(updated_at: 1.minute.ago)
    trace = reply_trace
    clear_enqueued_jobs

    AutoJob.perform_now(trace.id, policy.id)
    assert_equal "complete", auto_results(trace).sole.status
    assert_equal [ stuck.id ], grading_job_ids
  end

  test "the sweep picks up the results a repeat request would enqueue again" do
    freeze_time
    policy = rules_policy
    claim = -> { Result.claim!(trace: loaded(reply_trace), evaluation: policy.evaluation, source: "auto", policy: policy).first }
    expired = claim.call
    held = claim.call
    expired.update_columns(status: "running", lease_expires_at: Time.current, updated_at: 10.minutes.ago)
    held.update_columns(status: "running", lease_expires_at: 1.second.from_now, updated_at: 10.minutes.ago)
    trace = reply_trace
    clear_enqueued_jobs

    AutoJob.perform_now(trace.id, policy.id)
    assert_equal [ expired.id ], grading_job_ids, "a lease that ends now holds the result no longer"
    assert_equal [ expired.id ], Result.stalled.where(policy_id: policy.id).pluck(:id)
  end

  test "a stalled result the queue refuses to take is not reported as enqueued" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    result, = Grading.request(evaluation: evaluation, trace: loaded(reply_trace))
    travel Grading::LEASE + 1.second
    failing = FailingQueue.new

    assert_equal false, Job.stub(:queue_adapter, failing) { Grading.requeue_stalled(result.reload) }
    assert_equal 1, failing.calls
  end

  test "a result whose grading raised is handed to a grading job" do
    freeze_time
    policy = rules_policy
    trace = reply_trace
    clear_enqueued_jobs

    log = logged { ActionAgent::TraceGrader.stub(:call, ->(_result) { raise "grading broke" }) { AutoJob.perform_now(trace.id, policy.id) } }

    claimed = auto_results(trace).sole
    assert_not claimed.complete?
    assert_enqueued_with(job: Job, args: [ claimed.id ], at: 30.seconds.from_now)
    assert_equal [ claimed.id ], grading_job_ids
    assert_match "automatic trace evaluation of trace #{trace.id} for policy #{policy.id} failed: RuntimeError: grading broke", log

    graded = reply_trace
    clear_enqueued_jobs
    grade = ActionAgent::TraceGrader.method(:call)
    ActionAgent::TraceGrader.stub(:call, ->(result) { grade.call(result).tap { raise "failed after grading" } }) do
      AutoJob.perform_now(graded.id, policy.id)
    end
    assert_equal "complete", auto_results(graded).sole.status
    assert_empty grading_job_ids, "a result that completed is not handed over"
  end

  # --- scope ---------------------------------------------------------------------

  test "another tenant's trace is not graded" do
    mine, theirs = two_tenants
    my_policy = rules_policy(tenant_agent(mine))
    their_policy = rules_policy(tenant_agent(theirs))

    trace = nil
    assert_equal [ my_policy.id ], auto_jobs_during { trace = reply_trace(service: "tenant-#{mine.id}") }.map(&:last)

    AutoJob.perform_now(trace.id, their_policy.id)
    assert_equal 0, Result.count, "another tenant's policy does not grade the trace"
    AutoJob.perform_now(trace.id, my_policy.id)
    assert_equal [ my_policy.id ], Result.pluck(:policy_id)
  end

  test "a trace that several tenants' traces hold is offered to each of their policies" do
    parent, child = two_tenants
    parent_policy = rules_policy(tenant_agent(parent))
    child_policy = rules_policy(tenant_agent(child))
    # The parent's traces hold its child's as well.
    nested = ->(account) { TenantTrace.where(service_name: [ "tenant-#{account&.id}", *("tenant-#{child.id}" if account&.id == parent.id) ]) }

    TenantTrace.stub(:for_account, nested) do
      trace = nil
      jobs = auto_jobs_during { trace = reply_trace(service: "tenant-#{child.id}") }
      assert_equal [ [ trace.id, child_policy.id ], [ trace.id, parent_policy.id ] ].sort, jobs.sort

      parent_only = nil
      jobs = auto_jobs_during { parent_only = reply_trace(service: "tenant-#{parent.id}") }
      assert_equal [ [ parent_only.id, parent_policy.id ] ], jobs, "the child's traces do not hold the parent's"
    end
  end

  test "other tenants' policies cost a trace one lookup per tenant" do
    mine, theirs = two_tenants
    others = [ theirs, *8.times.map { |n| User.create!(email: "other-#{n}-#{SecureRandom.hex(3)}@example.com", name: "Other", age: 30) } ]
    foreign = others.map { |user| rules_policy(tenant_agent(user)) }
    foreign << rules_policy(foreign.first.agent)
    Policy.where(id: foreign).update_all(state: "paused")
    my_policy = rules_policy(tenant_agent(mine))
    trace = loaded(reply_trace(service: "tenant-#{mine.id}"))
    alone = statements { Trigger.call(trace) }.size

    Policy.where(id: foreign).update_all(state: "active")
    jobs = nil
    crowded = statements { jobs = auto_jobs_during { Trigger.call(trace) } }
    assert_equal [ [ trace.id, my_policy.id ] ], jobs
    assert_operator crowded.size, :<=, alone + others.size, "at most one more lookup for each other tenant\n#{crowded.join("\n")}"
  end

  test "an incoming judge trace is not graded" do
    rules_policy(support_agent, agent_action: "reply")
    judge_class = ActionAgent::EvaluationRunnerService::JUDGE_AGENT_NAME
    judge_trace = nil
    assert_empty auto_jobs_during { judge_trace = reply_trace(agent_class: judge_class, action: "score") }

    judge_agent = ActionAgent::Agent.find(loaded(judge_trace).agent_id)
    assert_equal judge_class, judge_agent.reported_agent_class
    evaluation = support_evaluation(judge_agent, [ ANSWERS ])
    forced_policy(support_evaluation(judge_agent, [ ANSWERS ]))
    assert_empty auto_jobs_during { reply_trace(agent_class: judge_class, action: "score") },
                 "not even with an active policy row forced onto the judge's agent"

    put "#{API}/evaluations/#{evaluation.id}/trace_policy", params: { policy: { state: "active", grade_fraction: 1, **CONSENT } }, as: :json
    assert_response :unprocessable_entity
    assert_equal [ "incompatible", "judge_agent" ], response.parsed_body.values_at("code", "detail")
  end

  # --- retry ---------------------------------------------------------------------

  test "a retried automatic result asks only what may come out differently" do
    travel_to Time.utc(2026, 12, 1, 9, 0, 0)
    policy = judged_policy(support_agent, [ CORRECT, POLITE ], judge_call_cap: 1)
    post_traces(reply_payload)
    with_judge(counting_judge(raises: JudgeDown)) { perform_enqueued_jobs(only: AutoJob) }
    result = Result.find_by!(policy_id: policy.id)
    before = rows(result)
    assert_equal [ "judge_error", "judge_call_failed" ], [ before["correct"].state, before["correct"].reason ]
    assert_equal [ "unscorable", "budget_exhausted" ], [ before["polite"].state, before["polite"].reason ]

    travel 1.day
    judge = counting_judge
    post "#{API}/trace_evaluations/#{result.id}/retry", as: :json
    assert_response :accepted
    with_judge(judge) { perform_enqueued_jobs(only: Job) }

    after = rows(result)
    assert_equal 1, judge.prompts.size, "only the judge_error criterion was asked again"
    assert_includes judge.prompts.sole, CORRECT["config"]["prompt"]
    assert_equal "passed", after["correct"].state
    assert_equal before["polite"].attributes, after["polite"].attributes, "the budget_exhausted row is unchanged"
  end

  # --- an install without the tables ---------------------------------------------

  test "an install that has not migrated stores traces as before" do
    post_traces(reply_payload)
    plain = [ response.status, response.body ]
    Trace.delete_all

    without_trace_evaluation_tables do
      post_traces(reply_payload)
      assert_equal plain, [ response.status, response.body ], "the response is the one with the tables"
    end
    assert_equal 1, Trace.count
    assert_empty auto_job_args
  end

  test "readiness says whether stored traces reach the trigger" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    get "#{API}/evaluations/#{evaluation.id}/trace_policy"
    assert_equal true, response.parsed_body.dig("readiness", "trigger_installed")

    ActionAgent.trace_model_class = "TraceGradingTriggerTest::HostTrace"
    assert_equal true, ActionAgent::TraceEvaluationSerializer.readiness(evaluation, nil)[:trigger_installed]
    ActionAgent.trace_model_class = "TraceGradingTriggerTest::ForeignTrace"
    assert_equal false, ActionAgent::TraceEvaluationSerializer.readiness(evaluation, nil)[:trigger_installed]
  end
end

# The trigger outside any transaction a caller holds.
class TraceGradingTriggerOutsideTransactionTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup { ActionAgent::TraceGrading::Trigger.reset! }

  test "the trigger takes no savepoint when no transaction is open" do
    assert_not ActionAgent::TelemetryTrace.connection.transaction_open?
    sql = []
    callback = ->(*, payload) { sql << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      ActionAgent::TraceGrading::Trigger.call(ActionAgent::TelemetryTrace.new(agent_class: "SupportAgent", agent_id: 1))
    end

    assert_empty sql.select { |statement| statement.start_with?("SAVEPOINT") }, sql.inspect
    assert_equal 1, sql.count { |statement| statement.include?(ActionAgent::TraceEvaluationPolicy.table_name) }, "the lookup still ran"
  end
end
