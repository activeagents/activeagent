# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# Grading a saved trace and reading the grades through the MCP facade, with
# a dashboard API key: the trace is named by its record id or its whole
# trace id and never by a prefix, the grade is asked under the same scope
# and permission as the JSON API, and the report is the API's.
class McpTraceEvaluationToolsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include TraceEvaluationHelpers

  Result = ActionAgent::TraceEvaluationResult
  Policy = ActionAgent::TraceEvaluationPolicy
  Job = ActionAgent::TraceEvaluationJob

  # A trace model whose tenant is its service name, so a multi-tenant scope
  # can be exercised without an account column on the dummy app's table.
  class TenantTrace < ActionAgent::TelemetryTrace
    def self.for_account(account)
      where(service_name: "tenant-#{account&.id}")
    end
  end

  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  CALLS_LOOKUP = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order" } }.freeze

  setup do
    Result.delete_all
    Policy.delete_all
    ActionAgent::TelemetryTrace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
    ActionAgent::ApiKey.delete_all
    @key = ActionAgent::ApiKey.create!(name: "Harness")
    ActionAgent::TraceGrading::Trigger.reset!
  end

  teardown do
    ActionAgent.mcp_dashboard_tools = nil
    ActionAgent.permission_checker = nil
    ActionAgent.quota_checker = nil
    ActionAgent.multi_tenant = false
    ActionAgent.user_class = nil
    ActionAgent.account_class = nil
    ActionAgent.trace_model_class = nil
    ActionAgent::TraceGrading::Trigger.reset!
  end

  def rpc(method, params = {}, key: @key)
    post "/activeagents/mcp",
      params: { jsonrpc: "2.0", id: 1, method: method, params: params }.to_json,
      headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{key.token}" }
    JSON.parse(response.body)
  end

  def call_tool(name, arguments = {}, key: @key)
    rpc("tools/call", { name: name, arguments: arguments }, key: key)
  end

  def structured(body)
    assert_nil body["error"], body.inspect
    assert_nil body.dig("result", "isError"), body.inspect
    body.dig("result", "structuredContent")
  end

  # The message of a tool error, failing unless the call was one.
  def tool_error(body)
    assert_nil body["error"], body.inspect
    assert_equal true, body.dig("result", "isError"), body.inspect
    body.dig("result", "content", 0, "text")
  end

  def listed_tools
    rpc("tools/list").dig("result", "tools").index_by { |tool| tool["name"] }
  end

  test "tools/list offers both tools with the arguments they require, and the switch withdraws them" do
    tools = listed_tools

    assert_equal [ "evaluation_id" ], tools.dig("traces_evaluate", "inputSchema", "required")
    assert_equal %w[evaluation_id trace trace_id], tools.dig("traces_evaluate", "inputSchema", "properties").keys.sort
    assert_equal %w[from to], tools.dig("trace_evaluations_report", "inputSchema", "required")
    assert_equal %w[manual auto], tools.dig("trace_evaluations_report", "inputSchema", "properties", "source", "enum")
    assert_equal %w[passed failed unscorable error pending],
                 tools.dig("trace_evaluations_report", "inputSchema", "properties", "outcome", "enum")
    assert_match(/same result/, tools.dig("traces_evaluate", "description"))
    assert_match(/owner's expense/, tools.dig("traces_evaluate", "description"))

    ActionAgent.mcp_dashboard_tools = false

    names = listed_tools.keys
    assert_not_includes names, "traces_evaluate"
    assert_not_includes names, "trace_evaluations_report"
    assert_equal(-32602, call_tool("traces_evaluate", { trace_id: 1, evaluation_id: 1 }).dig("error", "code"))
  end

  test "traces_evaluate creates a pending result once, and the same call returns it graded" do
    evaluation = support_evaluation(support_agent, [ ANSWERS, CALLS_LOOKUP ])
    trace = reply_trace

    first = nil
    assert_enqueued_jobs(1, only: Job) do
      first = structured(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: evaluation.id }))
    end
    assert_equal true, first["created"]
    assert_equal "pending", first.dig("result", "status")
    assert_equal [ trace.id, evaluation.id ], [ first.dig("result", "trace", "id"), first.dig("result", "evaluation", "id") ]
    result = Result.sole
    assert_equal [ result.id, "manual" ], [ first.dig("result", "id"), result.source ]

    perform_enqueued_jobs

    again = nil
    assert_no_enqueued_jobs do
      again = structured(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: evaluation.id }))
    end
    assert_equal false, again["created"]
    assert_equal result.id, again.dig("result", "id")
    assert_equal "complete", again.dig("result", "status")
    assert_equal "passed", again.dig("result", "outcome")
    assert_equal [ [ "answers", "passed" ], [ "calls_lookup_order", "passed" ] ],
                 again.dig("result", "criteria").map { |row| row.values_at("key", "state") }
    assert_equal 1, Result.count
  end

  test "a client waiting by calling again still gets its grade after the host's quota is used up" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    other = reply_trace
    first = structured(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: evaluation.id }))
    perform_enqueued_jobs
    asked = 0
    ActionAgent.quota_checker = lambda do |_owner, kind|
      asked += 1 if kind == :trace_evaluation
      kind == :trace_evaluation ? "Trace grading is used up" : nil
    end

    again = nil
    assert_no_enqueued_jobs do
      again = structured(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: evaluation.id }))
    end
    assert_equal [ false, first.dig("result", "id"), "complete", "passed" ],
                 [ again["created"], again.dig("result", "id"), again.dig("result", "status"), again.dig("result", "outcome") ]
    assert_equal 1, asked

    assert_equal "quota_denied: Trace grading is used up",
                 tool_error(call_tool("traces_evaluate", { trace_id: other.id, evaluation_id: evaluation.id }))
    missing = ActionAgent::Evaluation.maximum(:id).to_i + 100
    assert_equal "quota_denied: Trace grading is used up",
                 tool_error(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: missing }))
    assert_equal [ trace.id ], Result.pluck(:telemetry_trace_id)
    assert_no_enqueued_jobs(only: Job)
  end

  test "calling again enqueues a lost grade once it has stood idle a lease's length, but not while the quota is used up" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    arguments = { trace_id: trace.id, evaluation_id: evaluation.id }

    freeze_time do
      assert_enqueued_jobs(1, only: Job) { 5.times { structured(call_tool("traces_evaluate", arguments)) } }
      result = Result.sole

      # The job is lost. While the result has been idle for less than a
      # lease, it may still be waiting in the queue.
      clear_enqueued_jobs
      travel ActionAgent::TraceGrading::LEASE - 1.second
      assert_no_enqueued_jobs { structured(call_tool("traces_evaluate", arguments)) }

      # Graded now, its judge criteria would only record the denial, so the
      # result is returned pending and left for the quota to free.
      ActionAgent.quota_checker = ->(_owner, kind) { kind == :trace_evaluation ? "Trace grading is used up" : nil }
      travel 2.seconds
      waiting = nil
      assert_no_enqueued_jobs { 3.times { waiting = structured(call_tool("traces_evaluate", arguments)) } }
      assert_equal [ false, result.id, "pending" ], [ waiting["created"], waiting.dig("result", "id"), waiting.dig("result", "status") ]

      ActionAgent.quota_checker = nil
      again = nil
      assert_enqueued_with(job: Job, args: [ result.id ]) do
        3.times { again = structured(call_tool("traces_evaluate", arguments)) }
      end
      assert_equal 1, enqueued_jobs.size, "enqueued once, however often it is asked for"
      assert_equal [ false, result.id, "pending" ], [ again["created"], again.dig("result", "id"), again.dig("result", "status") ]

      perform_enqueued_jobs
      done = structured(call_tool("traces_evaluate", arguments))
      assert_equal [ "complete", "passed" ], [ done.dig("result", "status"), done.dig("result", "outcome") ]
      assert_equal 1, Result.count
    end
  end

  test "a trace is named by its whole trace id, never by a prefix, and by exactly one argument" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    target = reply_trace
    decoy = reply_trace
    # The decoy's trace id starts with eight digits that spell the target's
    # record id, as about one listed prefix in fifty is all digits.
    decoy.update_columns(trace_id: format("%08d", target.id) + SecureRandom.hex(12))
    prefix = decoy.trace_id.first(8)
    assert_equal target.id, prefix.to_i

    message = tool_error(call_tool("traces_evaluate", { trace: prefix, evaluation_id: evaluation.id }))
    assert_match(/No trace #{prefix} was found/, message)
    assert_match(/was found/, tool_error(call_tool("traces_evaluate", { trace: target.trace_id.first(8), evaluation_id: evaluation.id })))
    assert_equal 0, Result.count

    graded = structured(call_tool("traces_evaluate", { trace: decoy.trace_id, evaluation_id: evaluation.id }))
    assert_equal decoy.id, graded.dig("result", "trace", "id")
    assert_equal decoy.id, Result.sole.telemetry_trace_id

    both = call_tool("traces_evaluate", { trace_id: target.id, trace: target.trace_id, evaluation_id: evaluation.id })
    assert_match(/exactly one of trace_id/, tool_error(both))
    assert_match(/exactly one of trace_id/, tool_error(call_tool("traces_evaluate", { evaluation_id: evaluation.id })))
    assert_match(/record id/, tool_error(call_tool("traces_evaluate", { trace_id: "#{target.id}ab", evaluation_id: evaluation.id })))
    assert_equal [ decoy.id ], Result.pluck(:telemetry_trace_id)
    assert_no_enqueued_jobs(only: Job) do
      call_tool("traces_evaluate", { trace_id: target.id, trace: target.trace_id, evaluation_id: evaluation.id })
    end
  end

  test "another owner's trace and another owner's evaluation read as nonexistent and create nothing" do
    ActionAgent.user_class = "User"
    ActionAgent.account_class = "User"
    ActionAgent.multi_tenant = true
    ActionAgent.trace_model_class = "McpTraceEvaluationToolsTest::TenantTrace"
    mine = User.create!(email: "mine-#{SecureRandom.hex(3)}@example.com", name: "Mine", age: 30)
    theirs = User.create!(email: "theirs-#{SecureRandom.hex(3)}@example.com", name: "Theirs", age: 30)
    @key.update_columns(account_id: mine.id)
    my_evaluation = support_evaluation(ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai",
                                                                  model: "gpt-4o-mini", user_id: mine.id), [ ANSWERS ])
    their_evaluation = support_evaluation(ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai",
                                                                     model: "gpt-4o-mini", user_id: theirs.id), [ ANSWERS ])
    my_trace = reply_trace(service: "tenant-#{mine.id}")
    their_trace = reply_trace(service: "tenant-#{theirs.id}")
    missing_trace = ActionAgent::TelemetryTrace.maximum(:id).to_i + 100
    missing_evaluation = ActionAgent::Evaluation.maximum(:id).to_i + 100

    by_id = tool_error(call_tool("traces_evaluate", { trace_id: their_trace.id, evaluation_id: my_evaluation.id }))
    nothing = tool_error(call_tool("traces_evaluate", { trace_id: missing_trace, evaluation_id: my_evaluation.id }))
    assert_equal nothing.sub(missing_trace.to_s, "ID"), by_id.sub(their_trace.id.to_s, "ID")
    assert_match(/was found/, tool_error(call_tool("traces_evaluate", { trace: their_trace.trace_id, evaluation_id: my_evaluation.id })))

    evaluation_message = tool_error(call_tool("traces_evaluate", { trace_id: my_trace.id, evaluation_id: their_evaluation.id }))
    no_evaluation = tool_error(call_tool("traces_evaluate", { trace_id: my_trace.id, evaluation_id: missing_evaluation }))
    assert_equal no_evaluation.sub(missing_evaluation.to_s, "ID"), evaluation_message.sub(their_evaluation.id.to_s, "ID")

    assert_equal 0, Result.count
    assert_no_enqueued_jobs(only: Job)

    own = structured(call_tool("traces_evaluate", { trace_id: my_trace.id, evaluation_id: my_evaluation.id }))
    assert_equal [ my_trace.id, true ], [ own.dig("result", "trace", "id"), own["created"] ]
  end

  test "a grade needs the evaluate_trace permission for the key's caller, asked about the trace" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    trace = reply_trace
    asked = []
    ActionAgent.permission_checker = lambda do |_user, action, subject|
      asked << [ action, subject.class.base_class, subject.id ]
      action != :evaluate_trace
    end

    message = tool_error(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: evaluation.id }))

    assert message.start_with?("forbidden: "), message
    assert_includes message, "evaluate_trace"
    assert_equal [ [ :evaluate_trace, ActionAgent::TelemetryTrace, trace.id ] ], asked.uniq
    assert_equal 0, Result.count
    assert_no_enqueued_jobs(only: Job)
  end

  test "a refused grade is a tool error that starts with its code" do
    agent = support_agent
    trace = reply_trace
    suite = support_evaluation(agent, [ ANSWERS ])
    suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])

    message = tool_error(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: suite.id }))
    assert_equal "scenario_suite: #{ActionAgent::TraceEvaluationSerializer::REFUSALS['scenario_suite']}", message

    evaluation = support_evaluation(agent, [ ANSWERS ])
    waiting = reply_trace(awaiting_input: true)
    assert tool_error(call_tool("traces_evaluate", { trace_id: waiting.id, evaluation_id: evaluation.id })).start_with?("awaiting_input: ")

    ActionAgent.quota_checker = ->(_owner, kind) { kind == :trace_evaluation ? "Trace grading is used up" : nil }
    assert_equal "quota_denied: Trace grading is used up",
                 tool_error(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: evaluation.id }))
    ActionAgent.quota_checker = nil

    without_trace_evaluation_tables do
      assert tool_error(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: evaluation.id })).start_with?("unavailable: ")
      assert_equal({ "available" => false }, structured(call_tool("trace_evaluations_report", { from: "2026-12-01", to: "2026-12-07" })))
      get "/activeagents/api/trace_evaluations", params: { from: "2026-12-01", to: "2026-12-07" }
      assert_equal({ "available" => false }, response.parsed_body)
    end

    assert_equal 0, Result.count
    assert_no_enqueued_jobs(only: Job)
  end

  test "trace_evaluations_report returns the API's report for the same owner and range" do
    agent = support_agent
    evaluation = support_evaluation(agent, [ ANSWERS, CALLS_LOOKUP ])
    other = support_evaluation(mirrored_support_agent, [ CALLS_LOOKUP ])
    traces = [ reply_trace, reply_trace(tools: []), reply_trace(answer: nil) ]
    # Made after the traces arrived, so it grades none of them itself.
    forced_policy(evaluation)
    traces.each { |trace| structured(call_tool("traces_evaluate", { trace_id: trace.id, evaluation_id: evaluation.id })) }
    structured(call_tool("traces_evaluate", { trace_id: traces.first.id, evaluation_id: other.id }))
    perform_enqueued_jobs
    # Both reports end their coverage window at the current time, which
    # has to be after the policy was enabled for the window to be open.
    travel_to 1.second.from_now
    today = Time.current.utc.to_date.iso8601

    get "/activeagents/api/trace_evaluations", params: { from: today, to: today }
    assert_response :ok
    api = response.parsed_body
    tool = structured(call_tool("trace_evaluations_report", { from: today, to: today }))

    %w[available from to sources not_included criteria judge coverage versions total_rows open_ingest].each do |key|
      assert_equal api[key], tool[key], key
    end
    assert_equal 4, tool.dig("sources", "manual", "total")
    assert_equal 1, tool["coverage"].size
    assert_not_nil tool.dig("coverage", 0, "window"), "the coverage compared is a real window"
    assert_equal api["rows"].map { |row| row["id"] }, tool["rows"].map { |row| row["id"] }

    narrowed = structured(call_tool("trace_evaluations_report", { from: today, to: today, evaluation_id: other.id }))
    assert_equal [ other.id ], narrowed["rows"].map { |row| row.dig("evaluation", "id") }
    by_agent = structured(call_tool("trace_evaluations_report", { from: today, to: today, agent: agent.slug }))
    assert_equal [ evaluation.id ], by_agent["rows"].map { |row| row.dig("evaluation", "id") }.uniq
    failed = structured(call_tool("trace_evaluations_report", { from: today, to: today, outcome: "failed" }))
    assert_equal api.dig("sources", "manual", "failed"), failed["total_rows"]
    assert_equal api["sources"], failed["sources"], "outcome narrows the rows only"

    assert_match(/\Ainvalid_range: /, tool_error(call_tool("trace_evaluations_report", { to: today })))
    assert_match(/\Ainvalid_range: /, tool_error(call_tool("trace_evaluations_report", { from: "2026-09-01", to: "2026-12-03" })))
    assert_match(/No evaluation/, tool_error(call_tool("trace_evaluations_report", { from: today, to: today, evaluation_id: "#{other.id}abc" })))
  end
end
