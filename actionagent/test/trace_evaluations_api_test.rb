# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# Grading a saved trace by hand over the dashboard's JSON API: which
# evaluations fit the trace and what it captured, a grade with exactly the
# evaluation picked, the result, and a retry only where asking again can
# change the answer. Traces and results are scoped to the caller, and an
# install without the tables keeps answering.
class TraceEvaluationsApiTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include TraceEvaluationHelpers

  Grading = ActionAgent::TraceGrading
  Result = ActionAgent::TraceEvaluationResult
  CriterionResult = ActionAgent::TraceEvaluationCriterionResult
  Policy = ActionAgent::TraceEvaluationPolicy
  Job = ActionAgent::TraceEvaluationJob

  # A trace model whose tenant is its service name, so a multi-tenant scope
  # can be exercised without an account column on the dummy app's table.
  class TenantTrace < ActionAgent::TelemetryTrace
    def self.for_account(account)
      where(service_name: "tenant-#{account&.id}")
    end
  end

  JudgeDown = Class.new(StandardError)

  API = "/activeagents/api"

  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  MENTIONS_SHIPPING = { "key" => "mentions_shipping", "type" => "contains", "config" => { "pattern" => "shipped" } }.freeze
  CALLS_LOOKUP = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order" } }.freeze
  CORRECT = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "Is the answer correct?" } }.freeze
  POLITE = { "key" => "polite", "type" => "llm_judge", "config" => { "prompt" => "Is the answer polite?" } }.freeze
  LATENCY = { "key" => "latency", "type" => "trace_latency", "config" => { "max_avg_ms" => 3_000 } }.freeze

  SUMMARY_KEYS = %w[
    id source status outcome score evaluation trace agent agent_version policy_id policy_state policy judge
    requested_by_id attempts retryable created_at completed_at
  ].freeze
  DETAIL_KEYS = (SUMMARY_KEYS + %w[criteria inputs]).freeze

  setup do
    Result.delete_all
    Policy.delete_all
    ActionAgent::TelemetryTrace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
    ActionAgent::ProviderKey.delete_all
  end

  teardown do
    ActionAgent.permission_checker = nil
    ActionAgent.quota_checker = nil
    ActionAgent.multi_tenant = false
    ActionAgent.user_class = nil
    ActionAgent.account_class = nil
    ActionAgent.trace_model_class = nil
    ActionAgent.current_account_resolver = nil
  end

  def loaded(trace)
    ActionAgent::TelemetryTrace.find(trace.id)
  end

  def options_for(trace)
    get "#{API}/traces/#{trace.id}/evaluations"
    assert_response :ok
    response.parsed_body
  end

  def grade(trace, evaluation)
    post "#{API}/traces/#{trace.id}/evaluations", params: { evaluation_id: evaluation.id }, as: :json
    response.parsed_body
  end

  def retry_result(result)
    post "#{API}/trace_evaluations/#{result.id}/retry", as: :json
    response.parsed_body
  end

  def show(result)
    get "#{API}/trace_evaluations/#{result.id}"
    response.parsed_body
  end

  def claimed(trace, evaluation, source: "manual", policy: nil)
    Result.claim!(trace: loaded(trace), evaluation: evaluation, source: source, policy: policy).first
  end

  def rows(result)
    CriterionResult.where(trace_evaluation_result_id: result.id).order(:position).index_by(&:criterion_key)
  end

  def item(inputs, key)
    inputs["items"].find { |entry| entry["key"] == key }
  end

  # A later segment of the same run, as a run resumed after waiting for
  # input records it: a root span naming the action and, when +answer+ is
  # given, an llm span carrying that answer.
  def later_segment(answer: nil)
    at = 1.minute.from_now
    root = {
      "span_id" => SecureRandom.hex(8), "parent_span_id" => nil, "name" => "SupportAgent.reply", "type" => "root",
      "start_time" => at.utc.iso8601(6), "end_time" => (at + 0.3).utc.iso8601(6), "duration_ms" => 300.0, "status" => "OK",
      "attributes" => { "agent.class" => "SupportAgent", "agent.action" => "reply" }
    }
    return [ root ] if answer.nil?

    llm = {
      "span_id" => SecureRandom.hex(8), "parent_span_id" => root["span_id"], "name" => "llm.generate", "type" => "llm",
      "start_time" => (at + 0.1).utc.iso8601(6), "end_time" => (at + 0.2).utc.iso8601(6), "status" => "OK",
      "attributes" => { "llm.provider" => "openai", "llm.model" => "gpt-4o-mini", "llm.output.message" => answer }
    }
    [ root, llm ]
  end

  # An automatic result of +criteria+ graded once under an active policy
  # with a judge that raises, so its judge criterion can be retried.
  def failed_auto_result(criteria)
    evaluation = support_evaluation(support_agent, criteria)
    policy = Policy.create!(evaluation: evaluation, judge_call_cap: 10).tap { |row| row.update_columns(state: "active", provider_ack_at: Time.current) }
    result = claimed(reply_trace, evaluation, source: "auto", policy: policy)
    with_judge(counting_judge(raises: JudgeDown)) { Job.perform_now(result.id) }
    assert_equal "judge_error", rows(result)["correct"].state
    [ result.reload, policy.reload ]
  end

  # --- what a trace offers -------------------------------------------------

  test "a completed interaction can be opened for evaluation" do
    support_agent
    trace = reply_trace

    body = options_for(trace)
    assert_equal true, body["available"]
    assert_equal({ "id" => trace.id, "trace_id" => trace.trace_id, "agent_action" => "reply", "completed" => true, "manual_refusal" => nil },
                 body["trace"])

    awaiting = reply_trace(awaiting_input: true)
    assert_equal [ false, "awaiting_input" ], options_for(awaiting)["trace"].values_at("completed", "manual_refusal")
    loaded(awaiting).append_segment!(later_segment)
    assert_equal [ true, nil ], options_for(awaiting)["trace"].values_at("completed", "manual_refusal"),
                 "the later segment does not wait for input"

    arriving = reply_trace(sdk_info: { "protocol" => "otlp" })
    arriving.update_columns(updated_at: 1.minute.ago)
    assert_equal [ false, "still_arriving" ], options_for(arriving)["trace"].values_at("completed", "manual_refusal")
    arriving.update_columns(updated_at: 3.minutes.ago)
    assert_equal [ true, nil ], options_for(arriving)["trace"].values_at("completed", "manual_refusal")
  end

  test "the compatible evaluations are offered and the others explained" do
    agent = support_agent
    sampling = support_evaluation(agent, [ ANSWERS, CORRECT ])
    compared = support_evaluation(agent, [ ANSWERS ], config: { "compare_models" => %w[gpt-4o-mini claude-haiku-4-5] })
    suite = support_evaluation(agent, [ ANSWERS ])
    suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])
    archived = support_evaluation(agent, [ ANSWERS ]).tap(&:archive!)
    undefined = support_evaluation(agent, [], judge_kind: "judge_defined")
    windowed = support_evaluation(agent, [ LATENCY ])
    billing = ActionAgent::Agent.create!(name: "Billing", agent_class_name: "BillingAgent", provider: "openai", model: "gpt-4o-mini")
    elsewhere = support_evaluation(billing, [ ANSWERS ])
    mirrored = support_evaluation(mirrored_support_agent, [ CALLS_LOOKUP ])
    trace = reply_trace
    assert_equal agent.id, loaded(trace).agent_id, "the trace is attributed to the observed SupportAgent.reply record"

    body = options_for(trace)

    offered = body["evaluations"].map { |entry| entry["id"] }
    assert_equal [ sampling.id, compared.id, mirrored.id ].sort, offered.sort, "the mirrored SupportAgent's evaluation is offered too"
    refused = body["incompatible"].to_h { |entry| [ entry["id"], entry["refusal"] ] }
    assert_equal({ suite.id => "scenario_suite", archived.id => "evaluation_archived", undefined.id => "criteria_not_defined",
                   windowed.id => "no_single_trace_criteria" }, refused)
    assert_equal suite.name, body["incompatible"].find { |entry| entry["id"] == suite.id }["name"]
    assert_not_includes offered + refused.keys, elsewhere.id, "another agent's evaluation is in neither list"
  end

  test "the captured inputs are listed" do
    support_agent
    captured = reply_trace
    assert_equal JSON.parse(Grading::Inputs.new(loaded(captured)).report.to_json), options_for(captured)["inputs"]

    off = reply_trace(capture: false)
    inputs = options_for(off)["inputs"]

    assert_equal JSON.parse(Grading::Inputs.new(loaded(off)).report.to_json), inputs
    assert_equal "off", inputs["capture"]
    assert_equal [ "absent", "capture_off" ], item(inputs, "answer").values_at("state", "cause")
    assert_equal [ "present", 1, [ "lookup_order" ] ], item(inputs, "tool_calls").values_at("state", "count", "names")
  end

  test "each compatible evaluation says its version, its judge and what each criterion will do" do
    ActionAgent::ProviderKey.create!(provider: "anthropic", credential: "sk-ant-synthetic")
    evaluation = support_evaluation(support_agent, [ CALLS_LOOKUP, CORRECT ])

    entry = with_judge(counting_judge) { options_for(reply_trace(capture: false)) }["evaluations"].sole

    assert_equal Grading.digest(evaluation), entry["version"]
    assert_equal({ "needed" => true, "ready" => true, "provider" => "anthropic", "model" => entry["judge"]["model"],
                   "credentials" => "owner", "reason" => nil }, entry["judge"])
    assert_equal 0, entry["judge_calls"], "the judge would not be asked about an answer that was not captured"
    assert_equal [
      { "key" => "calls_lookup_order", "type" => "tool_called", "expected" => "scorable", "reason" => nil },
      { "key" => "correct", "type" => "llm_judge", "expected" => "unscorable", "reason" => "content_not_captured" }
    ], entry["criteria"]

    captured = with_judge(counting_judge) { options_for(reply_trace) }["evaluations"].sole
    assert_equal 1, captured["judge_calls"]
    assert_equal [ "scorable", nil ], captured["criteria"].last.values_at("expected", "reason")
  end

  # --- grading ---------------------------------------------------------------

  test "exactly the selected evaluation grades exactly the selected trace" do
    agent = mirrored_support_agent
    answer_a = "Your order shipped on Tuesday and arrives tomorrow."
    answer_b = "It is on its way."
    title_text = "Order status question"
    trace_a = reply_trace(answer: answer_a)
    trace_b = reply_trace(answer: answer_b)
    reply_trace(action: "title", answer: title_text)
    assert_equal 3, [ answer_a, answer_b, title_text ].map(&:length).uniq.size
    prompt_one = "Does the answer name the day the order shipped?"
    prompt_two = "Is the answer courteous to the customer?"
    first = support_evaluation(agent, [
      { "key" => "names_day", "type" => "contains", "config" => { "pattern" => "Tuesday" } },
      { "key" => "correct_day", "type" => "llm_judge", "config" => { "prompt" => prompt_one } }
    ])
    second = support_evaluation(agent, [
      { "key" => "answers", "type" => "response_present" },
      { "key" => "courteous", "type" => "llm_judge", "config" => { "prompt" => prompt_two } }
    ])
    judge = counting_judge

    with_judge(judge) do
      assert_enqueued_jobs(1, only: Job) { grade(trace_a, first) }
      assert_response :accepted
      perform_enqueued_jobs
    end

    result = Result.sole
    assert_equal response.parsed_body.dig("result", "id"), result.id
    assert_equal [ trace_a.id, first.id, "manual" ], [ result.telemetry_trace_id, result.evaluation_id, result.source ]
    assert_equal %w[names_day correct_day], rows(result).keys
    assert_equal "passed", rows(result)["names_day"].state
    assert_equal 1, judge.prompts.size
    assert_includes judge.prompts.first, answer_a
    assert_includes judge.prompts.first, prompt_one
    [ answer_b, title_text, prompt_two ].each { |text| assert_not_includes judge.prompts.first, text }
    assert_equal Grading.fingerprint(loaded(trace_a)), result.trace_fingerprint
    assert_equal answer_a.length, rows(result)["correct_day"].evidence["answer_chars"]

    with_judge(judge) do
      assert_enqueued_jobs(1, only: Job) { grade(trace_b, second) }
      assert_response :accepted
      perform_enqueued_jobs
    end

    other = Result.where.not(id: result.id).sole
    assert_equal [ trace_b.id, second.id, "manual" ], [ other.telemetry_trace_id, other.evaluation_id, other.source ]
    assert_equal %w[answers courteous], rows(other).keys
    assert_equal 2, judge.prompts.size
    assert_includes judge.prompts.last, answer_b
    assert_includes judge.prompts.last, prompt_two
    [ answer_a, title_text, prompt_one ].each { |text| assert_not_includes judge.prompts.last, text }
    assert_equal Grading.fingerprint(loaded(trace_b)), other.trace_fingerprint
    assert_equal answer_b.length, rows(other)["courteous"].evidence["answer_chars"]
  end

  test "the same grade asked again returns the result it has, and a new version is a new result" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CORRECT ])
    trace = reply_trace
    judge = counting_judge

    with_judge(judge) do
      first_id = grade(trace, evaluation).dig("result", "id")
      assert_response :accepted
      perform_enqueued_jobs

      assert_no_enqueued_jobs { grade(trace, evaluation) }
      assert_response :ok
      assert_equal first_id, response.parsed_body.dig("result", "id")
      assert_equal "complete", response.parsed_body.dig("result", "status")
      assert_equal 1, judge.prompts.size, "the judge is not asked again"

      evaluation.update!(criteria: [ ANSWERS, POLITE ])
      assert_enqueued_jobs(1, only: Job) { grade(trace, evaluation) }
      assert_response :accepted
      second_id = response.parsed_body.dig("result", "id")
      assert_not_equal first_id, second_id

      # That job was never performed: the row is pending with no lease.
      # Once it has stood untouched for a lease's length, asking again
      # enqueues it once more.
      clear_enqueued_jobs
      assert_equal [ "pending", nil ], Result.find(second_id).values_at(:status, :lease_expires_at)
      travel Grading::LEASE + 1.second
      assert_enqueued_with(job: Job, args: [ second_id ]) { grade(trace, evaluation) }
      assert_response :ok
      assert_equal second_id, response.parsed_body.dig("result", "id")
      assert_equal 1, enqueued_jobs.size
    end
  end

  test "asking again while a grade waits for its job, or for its next try, enqueues nothing more" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace

    freeze_time do
      assert_enqueued_jobs(1, only: Job) { grade(trace, evaluation) }
      result = Result.sole
      assert_no_enqueued_jobs { 4.times { grade(trace, evaluation) } }
      assert_response :ok

      # The grade raises; its job gives the result back and waits
      # TraceEvaluationJob::RETRY_WAIT before the next try. Asking again
      # meanwhile does not start that try early.
      clear_enqueued_jobs
      Grading::Inputs.stub(:new, ->(*) { raise "the trace could not be read" }) do
        assert_enqueued_with(job: Job, args: [ result.id ], at: Job::RETRY_WAIT.from_now) { Job.perform_now(result.id) }
      end
      assert_equal [ "pending", nil, 1 ], result.reload.values_at(:status, :lease_expires_at, :attempts)
      assert_no_enqueued_jobs { 3.times { grade(trace, evaluation) } }
      assert_equal [ "pending", 1 ], result.reload.values_at(:status, :attempts)

      # A job lost for a lease's length is enqueued again, once however
      # often it is asked for.
      clear_enqueued_jobs
      travel Grading::LEASE + 1.second
      assert_enqueued_jobs(1, only: Job) { 3.times { grade(trace, evaluation) } }
      perform_enqueued_jobs
      assert_equal [ "complete", "passed", 2 ], result.reload.values_at(:status, :outcome, :attempts)
    end
  end

  test "asking again for a grade that is finished, running or waiting updates nothing" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    updates = lambda do
      sql = []
      callback = ->(*, payload) { sql << payload[:sql] if payload[:sql].match?(/\A\s*UPDATE\b/i) }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { grade(trace, evaluation) }
      assert_response :ok
      sql
    end

    grade(trace, evaluation)
    result = Result.sole
    assert_empty updates.call, "waiting in the queue"

    result.update_columns(status: "running", lease_token: "held", lease_expires_at: 1.minute.from_now, updated_at: 1.hour.ago)
    assert_empty updates.call, "held by a live lease"

    result.update_columns(status: "pending", lease_token: nil, lease_expires_at: nil)
    perform_enqueued_jobs
    assert_equal "complete", result.reload.status
    result.update_columns(updated_at: 1.hour.ago)
    assert_empty updates.call, "complete"
  end

  test "the trace is found by record id, never by prefix" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    target = reply_trace
    decoy = reply_trace
    decoy.update_columns(trace_id: "#{target.id}#{SecureRandom.hex(12)}")

    grade(target, evaluation)

    assert_response :accepted
    assert_equal target.id, Result.sole.telemetry_trace_id
    assert_equal target.id, response.parsed_body.dig("result", "trace", "id")

    post "#{API}/traces/#{target.id}ab/evaluations", params: { evaluation_id: evaluation.id }, as: :json
    assert_response :not_found
    assert_equal 1, Result.count
  end

  test "a grade is refused with a reason when it cannot be made" do
    agent = support_agent
    trace = reply_trace

    post "#{API}/traces/#{trace.id}/evaluations", params: {}, as: :json
    assert_response :bad_request

    listed = support_evaluation(agent, [ ANSWERS ])
    [ [ listed.id ], [ listed.id.to_s ], "#{listed.id}abc", { "id" => listed.id } ].each do |value|
      post "#{API}/traces/#{trace.id}/evaluations", params: { evaluation_id: value }, as: :json
      assert_response :not_found, value.inspect
    end

    suite = support_evaluation(agent, [ ANSWERS ])
    suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])
    assert_equal "scenario_suite", grade(trace, suite)["code"]
    assert_response :unprocessable_entity
    assert_equal ActionAgent::TraceEvaluationSerializer::REFUSALS["scenario_suite"], response.parsed_body["error"]

    billing = ActionAgent::Agent.create!(name: "Billing", agent_class_name: "BillingAgent", provider: "openai", model: "gpt-4o-mini")
    assert_equal "different_agent", grade(trace, support_evaluation(billing, [ ANSWERS ]))["code"]
    assert_response :unprocessable_entity

    evaluation = support_evaluation(agent, [ ANSWERS ])
    assert_equal "judge_trace", grade(reply_trace(agent_class: "EvaluationJudgeAgent"), evaluation)["code"]
    assert_response :unprocessable_entity
    assert_equal "awaiting_input", grade(reply_trace(awaiting_input: true), evaluation)["code"]
    assert_response :unprocessable_entity

    assert_equal 0, Result.count
    assert_no_enqueued_jobs(only: Job)
  end

  test "grading and retrying need the evaluate_trace permission, asked about the trace" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    result = claimed(trace, evaluation)
    asked = []
    ActionAgent.permission_checker = lambda do |_user, action, subject|
      asked << [ action, subject.class.base_class, subject.id ]
      action != :evaluate_trace
    end

    grade(trace, evaluation)
    assert_response :forbidden
    assert_equal "evaluate_trace", response.parsed_body["permission"]

    retry_result(result)
    assert_response :forbidden
    assert_equal "evaluate_trace", response.parsed_body["permission"]

    assert_equal false, options_for(trace).dig("permissions", "evaluate_trace")
    assert_equal [ [ :evaluate_trace, ActionAgent::TelemetryTrace, trace.id ] ], asked.uniq
    assert_equal [ result.id ], Result.pluck(:id)
    assert_no_enqueued_jobs(only: Job)
  end

  test "a grade the host's quota denies, or cannot check, is refused before anything is created" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    ActionAgent.quota_checker = ->(_owner, kind) { kind == :trace_evaluation ? "Trace grading is used up" : nil }

    grade(trace, evaluation)
    assert_response :payment_required
    assert_equal({ "error" => "Plan limit reached", "upgrade_required" => true, "message" => "Trace grading is used up" }, response.parsed_body)
    assert_equal 0, Result.count

    ActionAgent.quota_checker = ->(*) { raise "quota service down" }
    grade(trace, evaluation)
    assert_response :payment_required
    assert_equal Grading::QUOTA_CHECK_FAILED, response.parsed_body["message"]
    assert_equal 0, Result.count
    assert_no_enqueued_jobs(only: Job)
  end

  # --- reading results -------------------------------------------------------

  test "a result says what graded which trace, and notices when either moved on" do
    observed = support_agent
    evaluation = support_evaluation(mirrored_support_agent, [ ANSWERS, CALLS_LOOKUP ])
    trace = reply_trace
    grade(trace, evaluation)
    perform_enqueued_jobs
    result = Result.sole

    body = show(result)["result"]

    assert_response :ok
    assert_equal DETAIL_KEYS.sort, body.keys.sort
    assert_equal({ "id" => evaluation.id, "name" => evaluation.name, "version" => Grading.digest(evaluation), "current" => true },
                 body["evaluation"])
    assert_equal({ "id" => trace.id, "trace_id" => trace.trace_id, "agent_action" => "reply",
                   "received_at" => loaded(trace).created_at.iso8601, "changed" => false }, body["trace"])
    assert_equal({ "id" => observed.id, "name" => "SupportAgent.reply" }, body["agent"])
    assert_equal [ "manual", "complete", "passed", 1.0, false ], body.values_at("source", "status", "outcome", "score", "retryable")
    assert_equal [ nil, nil, nil ], body.values_at("policy_id", "policy_state", "policy")
    assert_equal %w[calls input_tokens model output_tokens provider unpriced_calls cost_usd].sort, body["judge"].keys.sort
    assert_equal %w[detail evidence key position reason score state type], body["criteria"].first.keys.sort
    assert_equal [ [ 0, "answers", "passed" ], [ 1, "calls_lookup_order", "passed" ] ],
                 body["criteria"].map { |row| row.values_at("position", "key", "state") }
    assert_equal result.reload.inputs, body["inputs"]

    evaluation.update!(criteria: [ ANSWERS ])
    assert_equal false, show(result).dig("result", "evaluation", "current")

    loaded(trace).append_segment!(later_segment(answer: "Your order is delayed."))
    assert_equal true, show(result).dig("result", "trace", "changed")

    observed.destroy!
    assert_nil show(result).dig("result", "agent"), "the agent record is gone"
    assert_response :ok
  end

  test "a result's times are sent in UTC whatever the host's time zone" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    grade(trace, evaluation)
    perform_enqueued_jobs
    result = Result.sole
    zone = Time.zone

    begin
      Time.zone = "Pacific Time (US & Canada)"
      shown = show(result)["result"]
      listed = options_for(trace)["results"].sole
    ensure
      Time.zone = zone
    end

    stored = result.reload
    [ shown, listed ].each do |body|
      assert_equal stored.trace_received_at.utc.iso8601, body.dig("trace", "received_at")
      assert_equal stored.created_at.utc.iso8601, body["created_at"]
      assert_equal stored.completed_at.utc.iso8601, body["completed_at"]
      [ body.dig("trace", "received_at"), body["created_at"], body["completed_at"] ].each { |time| assert time.end_with?("Z"), time }
    end
  end

  test "a trace lists all its results and where else it was judged" do
    agent = mirrored_support_agent
    evaluation = support_evaluation(agent, [ ANSWERS ])
    trace = dashboard_run_trace(agent: agent)
    first_id = grade(trace, evaluation).dig("result", "id")
    evaluation.update!(criteria: [ ANSWERS, CALLS_LOOKUP ])
    second_id = grade(trace, evaluation).dig("result", "id")

    suite = support_evaluation(agent, [ ANSWERS ])
    suite.replace_scenarios!([ { "key" => "refund_1", "prompt" => SUPPORT_PROMPT } ])
    scenario = suite.scenarios.sole
    run = suite.evaluation_runs.create!(status: :complete, completed_at: Time.current)
    replay = agent.agent_runs.create!(trace_id: trace.trace_id, status: :complete)
    named = run.scenario_results.create!(scenario: scenario, agent_run: replay, provider: "openai", model: "gpt-4o-mini", status: :passed)
    unrelated = agent.agent_runs.create!(trace_id: SecureRandom.uuid, status: :complete)
    run.scenario_results.create!(scenario: scenario, agent_run: unrelated, provider: "openai", model: "gpt-4o", status: :failed)

    evaluation.update_columns(config: { "calibration" => { "disagreements" => [ { "id" => trace.id.to_s, "kind" => "lenient" } ] } })
    elsewhere = support_evaluation(agent, [ ANSWERS ])
    elsewhere.update_columns(config: { "calibration" => { "disagreements" => [ { "id" => (trace.id + 1000).to_s } ] } })

    body = options_for(trace)

    assert_equal [ second_id, first_id ], body["results"].map { |row| row["id"] }, "newest first"
    assert_equal SUMMARY_KEYS.sort, body["results"].first.keys.sort
    shown = show(Result.find(second_id))["result"]
    assert_equal shown.except("criteria", "inputs", "retryable"), body["results"].first.except("retryable"),
                 "a line of the listing says what the result itself says"
    assert_equal [ { "id" => named.id, "evaluation_id" => suite.id, "evaluation_name" => suite.name, "run_id" => run.id,
                     "scenario_key" => "refund_1", "status" => "passed" } ], body.dig("related", "scenario_results")
    assert_equal [ { "evaluation_id" => evaluation.id, "evaluation_name" => evaluation.name } ], body.dig("related", "calibration_disagreements")
  end

  test "a trace's results are listed in as many statements for twelve results as for two" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    add = lambda do |count|
      count.times do |index|
        evaluation.update!(criteria: [ ANSWERS.merge("key" => "answers_#{Result.count}_#{index}") ])
        claimed(trace, evaluation).update_columns(status: "complete", outcome: "passed", completed_at: Time.current)
      end
    end
    count_statements = lambda do
      sql = []
      callback = ->(*, payload) { sql << payload[:sql] unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
      ActiveRecord::Base.uncached { ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { options_for(trace) } }
      sql
    end

    add.call(2)
    few = count_statements.call
    add.call(10)
    many = count_statements.call

    assert_equal 12, options_for(trace)["results"].size
    assert_equal few.size, many.size, "2 results: #{few.size} statements; 12 results: #{many.size}"
  end

  # --- retry -----------------------------------------------------------------

  test "retry asks the judge again only about the criterion it failed on" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CORRECT, POLITE ])
    trace = reply_trace
    failing = counting_judge(on_prompt: ->(message) { raise JudgeDown if message.include?(CORRECT["config"]["prompt"]) })
    with_judge(failing) do
      grade(trace, evaluation)
      perform_enqueued_jobs
    end
    result = Result.sole
    assert_equal "error", result.reload.outcome
    assert_equal [ "judge_error", "judge_call_failed" ], rows(result)["correct"].values_at(:state, :reason)
    polite = rows(result)["polite"]
    judge = counting_judge

    with_judge(judge) do
      assert_enqueued_with(job: Job, args: [ result.id ]) { retry_result(result) }
      assert_response :accepted
      assert_equal "pending", response.parsed_body.dig("result", "status")
      perform_enqueued_jobs
    end

    assert_equal 1, judge.prompts.size
    assert_includes judge.prompts.first, CORRECT["config"]["prompt"]
    assert_equal "passed", rows(result)["correct"].state
    assert_equal polite.attributes, rows(result)["polite"].attributes, "the criterion that was decided is kept"
    assert_equal [ "complete", "passed" ], result.reload.values_at(:status, :outcome)
  end

  test "retry asks a judge that was not configured once there is one" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CORRECT ])
    trace = reply_trace
    with_judge_provider(nil, on: ActionAgent::TraceGrader) do
      grade(trace, evaluation)
      perform_enqueued_jobs
    end
    result = Result.sole
    assert_equal [ "unscorable", "judge_unavailable" ], rows(result)["correct"].values_at(:state, :reason)
    assert_equal "unscorable", result.reload.outcome
    judge = counting_judge

    with_judge(judge) do
      retry_result(result)
      assert_response :accepted
      perform_enqueued_jobs
    end

    assert_equal 1, judge.prompts.size
    assert_equal "passed", rows(result)["correct"].state
    assert_equal "passed", result.reload.outcome
  end

  test "retry is refused where asking again cannot change the answer" do
    agent = support_agent
    trace = reply_trace
    clean = support_evaluation(agent, [ ANSWERS ])
    grade(trace, clean)
    perform_enqueued_jobs

    retry_result(Result.sole)
    assert_response :conflict
    assert_equal({ "error" => ActionAgent::TraceEvaluationSerializer::REFUSALS["not_retryable"], "code" => "not_retryable" },
                 response.parsed_body)

    changed = support_evaluation(agent, [ CORRECT ])
    failed = claimed(trace, changed)
    with_judge(counting_judge(raises: JudgeDown)) { Job.perform_now(failed.id) }
    assert failed.reload.retryable?
    changed.update!(criteria: [ POLITE ])
    assert_equal "evaluation_changed", retry_result(failed)["code"]
    assert_response :conflict

    held = claimed(trace, support_evaluation(agent, [ CORRECT ]))
    held.update_columns(status: "running", lease_token: "another-delivery", lease_expires_at: 4.minutes.from_now, attempts: 1)
    before = held.reload.attributes
    assert_equal "not_retryable", retry_result(held)["code"]
    assert_response :conflict
    assert_equal before, held.reload.attributes, "the row a grading job holds is unchanged"
    assert_no_enqueued_jobs(only: Job)
  end

  test "a result stops at twelve judge calls however often it is retried" do
    evaluation = support_evaluation(support_agent, [ CORRECT ])
    trace = reply_trace
    judge = counting_judge(raises: JudgeDown)
    statuses = []

    with_judge(judge) do
      grade(trace, evaluation)
      perform_enqueued_jobs
      result = Result.sole
      20.times do
        retry_result(result)
        statuses << response.status
        break if response.status == 409

        perform_enqueued_jobs
      end
    end

    result = Result.sole
    assert_equal 12, judge.prompts.size
    assert_equal ([ 202 ] * 11) + [ 409 ], statuses
    assert_equal "not_retryable", response.parsed_body["code"]
    assert_equal 12, result.judge_calls
    assert_equal [ "judge_error", "judge_call_failed" ], rows(result)["correct"].values_at(:state, :reason)
  end

  test "a changed trace can be graded again" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, MENTIONS_SHIPPING ])
    trace = reply_trace(answer: "Your order shipped on Tuesday.")
    grade(trace, evaluation)
    perform_enqueued_jobs
    result = Result.sole
    assert_equal "passed", rows(result)["mentions_shipping"].state
    decided = rows(result).values.map(&:id)

    delayed = "Sorry, the order is delayed."
    loaded(trace).append_segment!(later_segment(answer: delayed))
    assert_equal [ true, true ], [ show(result).dig("result", "trace", "changed"), response.parsed_body.dig("result", "retryable") ]

    retry_result(result)
    assert_response :accepted
    perform_enqueued_jobs

    assert_equal "failed", rows(result)["mentions_shipping"].state, "the new answer was read"
    assert_equal "passed", rows(result)["answers"].state
    assert_empty rows(result).values.map(&:id) & decided, "every criterion was decided again"
    assert_equal delayed.length, item(result.reload.inputs, "answer")["chars"]
    assert_equal Grading.fingerprint(loaded(trace)), result.trace_fingerprint
    assert_equal false, show(result).dig("result", "trace", "changed")
  end

  test "retry of an automatic result keeps to its policy and its budget" do
    result, policy = failed_auto_result([ CORRECT ])
    policy.update_columns(period_judge_calls: policy.judge_call_cap)
    assert_equal "judge_calls", Grading::Budget.exhausted(policy.reload)
    before = result.reload.attributes

    assert_equal "budget_exhausted", retry_result(result)["code"]
    assert_response :conflict
    assert_equal before, result.reload.attributes

    policy.update_columns(period_judge_calls: 1)
    %w[paused disabled].each do |state|
      policy.update_columns(state: state)
      assert_equal "policy_not_active", retry_result(result)["code"], state
      assert_response :conflict
    end
    assert_equal before, result.reload.attributes
    assert_no_enqueued_jobs(only: Job)

    policy.update_columns(state: "active")
    assert_enqueued_with(job: Job, args: [ result.id ]) { retry_result(result) }
    assert_response :accepted

    orphaned, gone = failed_auto_result([ CORRECT ])
    snapshot = orphaned.policy_snapshot
    assert_equal gone.judge_call_cap, snapshot["judge_call_cap"]
    gone.delete
    assert_equal "policy_not_active", retry_result(orphaned)["code"]
    assert_response :conflict

    body = show(orphaned)["result"]
    assert_equal [ nil, nil, snapshot ], body.values_at("policy_id", "policy_state", "policy"),
                 "the policy it was graded under is still shown once the policy is gone"
    assert_equal [ [ nil, nil, snapshot ] ], options_for(ActionAgent::TelemetryTrace.find(orphaned.telemetry_trace_id))["results"]
      .select { |row| row["id"] == orphaned.id }.map { |row| row.values_at("policy_id", "policy_state", "policy") }
  end

  test "retry of an automatic result whose policy's judge call cap is 0 says so" do
    result, policy = failed_auto_result([ CORRECT ])
    policy.update_columns(judge_call_cap: 0)
    before = result.reload.attributes

    assert_equal "judge_call_cap_zero", retry_result(result)["code"]
    assert_response :conflict
    assert_equal [ before, "active" ], [ result.reload.attributes, policy.reload.state ]
    assert_no_enqueued_jobs(only: Job)
  end

  test "retry of an automatic result does not ask the judge on the host's credentials once the host withdraws them" do
    ActionAgent.user_class = "User"
    ActionAgent.account_class = "User"
    ActionAgent.multi_tenant = true
    ActionAgent.trace_model_class = "TraceEvaluationsApiTest::TenantTrace"
    mine = User.create!(email: "mine-#{SecureRandom.hex(3)}@example.com", name: "Mine", age: 30)
    ActionAgent.current_account_resolver = ->(_controller) { mine }
    agent = ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai", model: "gpt-4o-mini", user_id: mine.id)
    evaluation = support_evaluation(agent, [ CORRECT ])
    judge = counting_judge(raises: JudgeDown)

    ActiveAgent.stub(:configuration, { anthropic: { access_token: "synthetic-host" } }) do
      with_judge(judge) do
        ActionAgent.trace_grading_on_host_credentials = true
        policy = active_policy(evaluation, grade_fraction: 1, judge_call_cap: 10)
        result = claimed(reply_trace(service: "tenant-#{mine.id}"), evaluation, source: "auto", policy: policy)
        Job.perform_now(result.id)
        assert_equal [ "judge_error", 1 ], [ rows(result)["correct"].state, judge.prompts.size ]

        ActionAgent.trace_grading_on_host_credentials = false
        retry_result(result)
        assert_response :accepted
        perform_enqueued_jobs(only: Job)

        assert_equal 1, judge.prompts.size, "the judge is not asked again on the host's credentials"
        assert_equal [ "paused", "judge_on_host_credentials" ], policy.reload.then { |row| [ row.state, row.pause_reason ] }
        assert_equal [ "pending", "judge_error" ], [ result.reload.status, rows(result)["correct"].state ]
      end
    end
  ensure
    ActionAgent.trace_grading_on_host_credentials = false
  end

  test "a retry does not take a result a grading job claimed after it was read" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CORRECT ])
    trace = reply_trace
    stale = claimed(trace, evaluation)
    with_judge(counting_judge(raises: JudgeDown)) { Job.perform_now(stale.id) }
    stale.reload
    assert stale.retryable?(trace: loaded(trace)), "the result as read can be graded again"

    Result.where(id: stale.id).update_all(status: "running", lease_token: "another-delivery",
                                          lease_expires_at: 4.minutes.from_now, attempts: 1)
    before = Result.find(stale.id).attributes
    decided = rows(stale).transform_values(&:attributes)

    error = assert_raises(Grading::Refused) { Grading.retry!(stale, trace: loaded(trace)) }

    assert_equal "not_retryable", error.code
    assert_equal before, Result.find(stale.id).attributes, "the row the job holds is unchanged"
    assert_equal decided, rows(stale).transform_values(&:attributes), "its criterion rows are unchanged"
    assert_no_enqueued_jobs(only: Job)
  end

  # --- scope -----------------------------------------------------------------

  test "results are scoped through both the trace and the evaluation" do
    ActionAgent.user_class = "User"
    ActionAgent.account_class = "User"
    ActionAgent.multi_tenant = true
    ActionAgent.trace_model_class = "TraceEvaluationsApiTest::TenantTrace"
    mine = User.create!(email: "mine-#{SecureRandom.hex(3)}@example.com", name: "Mine", age: 30)
    theirs = User.create!(email: "theirs-#{SecureRandom.hex(3)}@example.com", name: "Theirs", age: 30)
    ActionAgent.current_account_resolver = ->(_controller) { mine }
    my_evaluation = support_evaluation(ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai",
                                                                  model: "gpt-4o-mini", user_id: mine.id), [ ANSWERS ])
    their_evaluation = support_evaluation(ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai",
                                                                     model: "gpt-4o-mini", user_id: theirs.id), [ ANSWERS ])
    my_trace = reply_trace(service: "tenant-#{mine.id}")
    their_trace = reply_trace(service: "tenant-#{theirs.id}")

    get "#{API}/traces/#{their_trace.id}/evaluations"
    assert_response :not_found
    grade(their_trace, my_evaluation)
    assert_response :not_found
    grade(my_trace, their_evaluation)
    assert_response :not_found, "an evaluation of an agent the caller does not own"

    theirs_result = claimed(their_trace, their_evaluation)
    show(theirs_result)
    assert_response :not_found
    retry_result(theirs_result)
    assert_response :not_found

    crossed = claimed(my_trace, their_evaluation)
    reversed = claimed(their_trace, my_evaluation)
    [ crossed, reversed ].each do |result|
      show(result)
      assert_response :not_found
      retry_result(result)
      assert_response :not_found
    end

    my_suite = support_evaluation(my_evaluation.agent, [ ANSWERS ])
    my_suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])
    their_suite = support_evaluation(their_evaluation.agent, [ ANSWERS ])
    their_suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])

    own_id = grade(my_trace, my_evaluation).dig("result", "id")
    assert_response :accepted
    options = options_for(my_trace)
    assert_equal [ own_id ], options["results"].map { |row| row["id"] }, "the crossed row is not listed"
    assert_equal [ my_evaluation.id ], options["evaluations"].map { |row| row["id"] }, "another owner's evaluation of the same class is not offered"
    assert_equal [ [ my_suite.id, "scenario_suite" ] ], options["incompatible"].map { |row| row.values_at("id", "refusal") },
                 "nor explained as one that cannot grade the trace"
    assert_equal own_id, show(Result.find(own_id)).dig("result", "id")
    assert_response :ok
  end

  # --- the report ------------------------------------------------------------

  def report(**params)
    get "#{API}/trace_evaluations", params: params
    response.parsed_body
  end

  test "the report refuses a range it cannot read" do
    [
      { to: "2026-12-07" },
      { from: "2026-12-07", to: "2026-12-01" },
      { from: "2026-09-01", to: "2026-12-03" },
      { from: "yesterday", to: "2026-12-07" }
    ].each do |range|
      body = report(**range)
      assert_response :bad_request, range.inspect
      assert_equal "invalid_range", body["code"], range.inspect
      assert body["error"].present?, range.inspect
    end

    body = report(from: "2026-09-01", to: "2026-12-02")
    assert_response :ok, "92 days"
    assert_equal [ true, "2026-09-01", "2026-12-02", true ], body.values_at("available", "from", "to", "open_ingest")
  end

  test "a page past the last row is empty, however large its number" do
    body = report(from: "2026-12-01", to: "2026-12-07", page: "99999999999999999999")
    assert_response :ok
    assert_equal [ [], 0 ], body.values_at("rows", "total_rows")
  end

  test "the report of an install that has not migrated says it is not available" do
    without_trace_evaluation_tables do
      assert_equal({ "available" => false }, report(from: "2026-12-01", to: "2026-12-07"))
      assert_response :ok
    end
  end

  # --- an install without the tables ----------------------------------------

  test "an install that has not migrated keeps working" do
    freeze_time
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    result = claimed(trace, evaluation)
    get "#{API}/traces"
    traces = response.parsed_body
    get "#{API}/evaluations"
    evaluations = response.parsed_body

    without_trace_evaluation_tables do
      assert_not Grading.available?

      get "#{API}/traces/#{trace.id}/evaluations"
      assert_response :ok
      assert_equal({ "available" => false }, response.parsed_body)
      show(result)
      assert_response :ok
      assert_equal({ "available" => false }, response.parsed_body)

      unavailable = { "error" => ActionAgent::TraceEvaluationSerializer::REFUSALS["unavailable"], "code" => "unavailable" }
      assert_equal unavailable, grade(trace, evaluation)
      assert_response :service_unavailable
      assert_equal unavailable, retry_result(result)
      assert_response :service_unavailable

      get "#{API}/traces"
      assert_response :ok
      assert_equal traces, response.parsed_body
      get "#{API}/evaluations"
      assert_response :ok
      assert_equal evaluations, response.parsed_body
    end

    assert Grading.available?
  end
end
