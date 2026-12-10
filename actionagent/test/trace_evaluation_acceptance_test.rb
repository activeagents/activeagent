# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# Grading saved traces end to end, the way an operator and a reporting
# application drive it: traces arrive over the ingest endpoints, policies
# and grades are asked for over the dashboard's API, and the jobs those
# enqueue are performed. The judge is the fake from the test helper, which
# counts every call.
class TraceEvaluationAcceptanceTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include TraceEvaluationHelpers

  Grading = ActionAgent::TraceGrading
  Result = ActionAgent::TraceEvaluationResult
  CriterionResult = ActionAgent::TraceEvaluationCriterionResult
  Policy = ActionAgent::TraceEvaluationPolicy
  Trace = ActionAgent::TelemetryTrace
  AutoJob = ActionAgent::AutoTraceEvaluationJob
  Job = ActionAgent::TraceEvaluationJob

  API = "/activeagents/api"

  # An OpenTelemetry export of one SupportAgent trace, as an
  # OpenTelemetry SDK sends it.
  OTLP_BATCH = File.expand_path("fixtures/otlp/batch.bin.gz", __dir__)
  OTLP_TRACE_ID = "5b8efff798038103d269b633813fc60c"

  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  MENTIONS_SHIPPING = { "key" => "mentions_shipping", "type" => "contains", "config" => { "pattern" => "shipped" } }.freeze
  CALLS_LOOKUP = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order" } }.freeze
  CORRECT = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "The answer is correct" } }.freeze
  POLITE = { "key" => "polite", "type" => "llm_judge", "config" => { "prompt" => "The answer is polite" } }.freeze

  CONSENT = { acknowledge_provider_processing: true, acknowledge_open_ingest: true }.freeze

  setup do
    Result.delete_all
    Policy.delete_all
    Trace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
    ActionAgent::ProviderKey.delete_all
    Grading::Trigger.reset!
  end

  teardown do
    Grading::Trigger.reset!
  end

  # --- helpers -----------------------------------------------------------------

  # Posts +payloads+ to the native ingest endpoint in one request.
  def post_traces(*payloads)
    post "#{API}/traces", params: { traces: payloads }, as: :json
    assert_response :accepted
  end

  def stored(payload)
    Trace.find_by!(trace_id: payload["trace_id"])
  end

  def put_policy(evaluation, **policy)
    put "#{API}/evaluations/#{evaluation.id}/trace_policy", params: { policy: policy }, as: :json
    response.parsed_body
  end

  def read_policy(evaluation)
    get "#{API}/evaluations/#{evaluation.id}/trace_policy"
    assert_response :ok
    response.parsed_body
  end

  # Asks over the API for +trace+ to be graded with +evaluation+.
  def grade(trace, evaluation)
    post "#{API}/traces/#{trace.id}/evaluations", params: { evaluation_id: evaluation.id }, as: :json
    response.parsed_body
  end

  def show(result)
    get "#{API}/trace_evaluations/#{result.id}"
    assert_response :ok
    response.parsed_body["result"]
  end

  def rows(result)
    CriterionResult.where(trace_evaluation_result_id: result.id).order(:position).index_by(&:criterion_key)
  end

  def state_of(row)
    [ row.state, row.reason ]
  end

  # Enables grading of every trace of +evaluation+'s agent, over the API.
  def enable(evaluation, judge, **settings)
    with_judge(judge) { put_policy(evaluation, state: "active", grade_fraction: 1, judge_call_cap: 10, **settings, **CONSENT) }
    assert_response :ok
    assert_equal "active", response.parsed_body.dig("policy", "state")
    Policy.find_by!(evaluation_id: evaluation.id)
  end

  # Posts +payload+ with +judge+ installed, asserting how many automatic
  # grading jobs that enqueues, then performs every enqueued job.
  def ingest(payload, judge, jobs:)
    with_judge(judge) do
      assert_enqueued_jobs(jobs, only: AutoJob) { post_traces(payload) }
      perform_enqueued_jobs
    end
    stored(payload)
  end

  # What a SupportAgent.reply trace reported with capture off and one
  # lookup_order call comes to under an evaluation of CALLS_LOOKUP and
  # CORRECT: the tool criterion passes, the judge criterion cannot be
  # scored, and the judge is not asked.
  def assert_reproduction(result, judge)
    assert_equal [ "auto", "complete", "unscorable" ], [ result.source, result.status, result.outcome ]
    calls = rows(result)["calls_lookup_order"]
    assert_equal "passed", calls.state
    assert_equal 1, calls.evidence["calls"]
    correct = rows(result)["correct"]
    assert_equal [ "unscorable", "content_not_captured" ], state_of(correct)
    assert_match(/\ANo answer was captured: the trace's reporter did not capture message content\.\z/, correct.detail)
    assert_empty judge.prompts, "the judge is not asked about an answer that was not recorded"
  end

  # --- grading by hand -----------------------------------------------------------

  test "one trace, one evaluation, exactly" do
    agent = mirrored_support_agent
    answer_a = "Your order shipped on Tuesday and arrives tomorrow."
    answer_b = "It is on its way."
    title_text = "Order status question"
    payload_a = reply_payload(answer: answer_a)
    payload_b = reply_payload(answer: answer_b)
    payload_title = reply_payload(action: "title", answer: title_text)
    [ payload_a, payload_b, payload_title ].each { |payload| post_traces(payload) }
    trace_a, trace_b, title = [ payload_a, payload_b, payload_title ].map { |payload| stored(payload) }
    assert_equal [ trace_a.id, trace_b.id, title.id ], [ trace_a.id, trace_b.id, title.id ].sort, "stored in that order"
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
    assert_equal Grading.fingerprint(trace_a.reload), result.trace_fingerprint
    assert_equal answer_a.length, rows(result)["correct_day"].evidence["answer_chars"]
    shown = show(result)
    assert_equal [ "complete", trace_a.trace_id, %w[names_day correct_day] ],
                 [ shown["status"], shown.dig("trace", "trace_id"), shown["criteria"].map { |row| row["key"] } ]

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
    assert_equal Grading.fingerprint(trace_b.reload), other.trace_fingerprint
    assert_equal answer_b.length, rows(other)["courteous"].evidence["answer_chars"]
    assert_equal 0, Result.where(telemetry_trace_id: title.id).count, "the title trace was graded by nothing"
  end

  test "missing content" do
    agent = mirrored_support_agent
    payload = reply_payload(capture: false)
    post_traces(payload)
    trace = stored(payload)
    evaluation = support_evaluation(agent, [ MENTIONS_SHIPPING, CORRECT ])
    judge = counting_judge

    with_judge(judge) do
      grade(trace, evaluation)
      assert_response :accepted
      perform_enqueued_jobs
    end

    result = Result.sole
    assert_equal [ trace.id, "complete", "unscorable" ], [ result.telemetry_trace_id, result.status, result.outcome ]
    assert_equal({ "mentions_shipping" => [ "unscorable", "content_not_captured" ], "correct" => [ "unscorable", "content_not_captured" ] },
                 rows(result).transform_values { |row| state_of(row) })
    assert_equal "unscorable", show(result)["outcome"]
    assert_empty judge.prompts
  end

  # --- grading as traces arrive --------------------------------------------------

  test "duplicate delivery" do
    agent = mirrored_support_agent
    evaluation = support_evaluation(agent, [ CALLS_LOOKUP, CORRECT ])
    judge = counting_judge
    policy = enable(evaluation, judge)
    payload = reply_payload

    with_judge(judge) do
      assert_enqueued_jobs(1, only: AutoJob) { 2.times { post_traces(payload) } }
    end
    trace = stored(payload)
    assert_equal 1, Trace.where(trace_id: payload["trace_id"]).count
    job = enqueued_jobs.find { |entry| entry["job_class"] == AutoJob.name }
    assert_equal [ trace.id, policy.id ], job["arguments"]

    with_judge(judge) do
      perform_enqueued_jobs(only: AutoJob)
      AutoJob.perform_now(*job["arguments"])
    end
    assert_equal 1, Result.where(telemetry_trace_id: trace.id).count
    assert_equal 1, judge.prompts.size, "the judge is asked once"
    assert_equal 1, policy.reload.period_results

    batch = Zlib.gunzip(File.binread(OTLP_BATCH))
    assert_no_enqueued_jobs(only: AutoJob) do
      2.times do
        post "#{API}/otlp/v1/traces", params: batch, headers: { "Content-Type" => "application/x-protobuf" }
        assert_response :ok
      end
    end
    arriving = Trace.find_by!(trace_id: OTLP_TRACE_ID)
    assert_equal [ true, "SupportAgent", "OK" ], [ arriving.otlp?, arriving.agent_class, arriving.status ]
    assert_equal 1, Trace.where(trace_id: OTLP_TRACE_ID).count

    travel 3.minutes
    tools_only = support_evaluation(agent, [ CALLS_LOOKUP ])
    grade(arriving, tools_only)
    assert_response :accepted
    perform_enqueued_jobs(only: Job)
    assert_equal [ "manual", "complete" ], Result.where(telemetry_trace_id: arriving.id).sole.then { |row| [ row.source, row.status ] }
    assert_equal 1, judge.prompts.size
  end

  test "paused policy" do
    evaluation = support_evaluation(mirrored_support_agent, [ CALLS_LOOKUP, CORRECT ])
    judge = counting_judge
    policy = enable(evaluation, judge)
    put_policy(evaluation, state: "paused")
    assert_response :ok
    assert_equal "paused", policy.reload.state

    with_judge(judge) do
      assert_no_enqueued_jobs(only: AutoJob) { post_traces(reply_payload, reply_payload, reply_payload) }
      perform_enqueued_jobs
    end
    assert_equal 3, Trace.count
    assert_equal 0, Result.count
    assert_empty judge.prompts

    with_judge(judge) { put_policy(evaluation, state: "active") }
    assert_response :ok
    trace = ingest(reply_payload, judge, jobs: 1)
    assert_equal [ trace.id ], Result.pluck(:telemetry_trace_id)
    assert_equal "complete", Result.sole.status
    assert_equal 1, judge.prompts.size
  end

  test "budget exhausted mid-run" do
    evaluation = support_evaluation(mirrored_support_agent, [ CALLS_LOOKUP, CORRECT, POLITE ])
    judge = counting_judge
    enable(evaluation, judge, judge_call_cap: 3)

    trace_a = ingest(reply_payload, judge, jobs: 1)
    trace_b = ingest(reply_payload, judge, jobs: 1)

    result_a = Result.find_by!(telemetry_trace_id: trace_a.id)
    assert_equal [ "passed", "passed" ], [ rows(result_a)["correct"].state, rows(result_a)["polite"].state ]
    result_b = Result.find_by!(telemetry_trace_id: trace_b.id)
    assert_equal "passed", rows(result_b)["correct"].state
    assert_equal [ "unscorable", "budget_exhausted" ], state_of(rows(result_b)["polite"])
    assert_equal "passed", rows(result_b)["calls_lookup_order"].state
    assert_equal "unscorable", result_b.outcome
    assert_equal 3, judge.prompts.size

    ingest(reply_payload, judge, jobs: 0)
    assert_equal 2, Result.count
    assert_equal "judge_calls", read_policy(evaluation).dig("policy", "period", "exhausted")
  end

  test "incoming judge trace" do
    judge_class = ActionAgent::EvaluationRunnerService::JUDGE_AGENT_NAME
    first = reply_payload(agent_class: judge_class, action: "score")
    post_traces(first)
    judge_agent = ActionAgent::Agent.find(stored(first).agent_id)
    assert_equal [ true, judge_class ], [ judge_agent.observed?, judge_agent.reported_agent_class ]
    policy = forced_policy(support_evaluation(judge_agent, [ ANSWERS ]))
    judge = counting_judge

    second = reply_payload(agent_class: judge_class, action: "score")
    with_judge(judge) do
      assert_no_enqueued_jobs(only: AutoJob) { post_traces(second) }
    end
    trace = stored(second)
    assert_equal [ policy.id ], Policy.matching(trace).pluck(:id), "the forced policy does match the judge trace"
    assert policy.covers?(trace)

    with_judge(judge) { AutoJob.new(trace.id, policy.id).perform_now }
    assert_equal 0, Result.count
    assert_empty judge.prompts
  end

  # --- the reproduction ----------------------------------------------------------

  test "the reproduction, observed agent" do
    agent = support_agent
    evaluation = support_evaluation(agent, [ CALLS_LOOKUP, CORRECT ])
    judge = counting_judge
    policy = enable(evaluation, judge)

    trace = ingest(reply_payload(capture: false), judge, jobs: 1)
    assert_equal agent.id, trace.agent_id
    assert_equal 1, Result.count
    assert_reproduction(Result.sole, judge)

    title = ingest(reply_payload(action: "title", capture: false), judge, jobs: 0)
    assert_equal 0, Result.where(telemetry_trace_id: title.id).count
    assert_equal 1, Result.count

    get "#{API}/trace_evaluations", params: { from: Date.current.iso8601, to: Date.current.iso8601 }
    assert_response :ok
    body = response.parsed_body
    assert_equal [ 1, 1 ], body.dig("sources", "auto").values_at("total", "unscorable")
    row = body["rows"].sole
    assert_equal [ Result.sole.id, policy.id, Grading.digest(evaluation) ], [ row["id"], row["policy_id"], row.dig("evaluation", "version") ]
  end

  test "the reproduction, class-level agent" do
    evaluation = support_evaluation(mirrored_support_agent, [ CALLS_LOOKUP, CORRECT ])
    judge = counting_judge
    policy = enable(evaluation, judge, agent_action: "reply")

    first = ingest(reply_payload(capture: false), judge, jobs: 1)
    assert_reproduction(Result.find_by!(telemetry_trace_id: first.id), judge)

    ingest(reply_payload(action: "title", capture: false), judge, jobs: 0)
    second = ingest(reply_payload(capture: false), judge, jobs: 1)
    assert_equal [ first.id, second.id ], Result.order(:id).pluck(:telemetry_trace_id)
    assert_reproduction(Result.find_by!(telemetry_trace_id: second.id), judge)

    policy.reload.update_settings!({ agent_action: nil })
    with_judge(judge) do
      assert_enqueued_jobs(1, only: AutoJob) { post_traces(reply_payload(action: "title", capture: false)) }
    end
  end
end
