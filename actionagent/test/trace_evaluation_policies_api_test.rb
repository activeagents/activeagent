# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# An evaluation's trace grading policy over the dashboard's JSON API: an
# authorised operator creates, configures, enables, pauses, resumes and
# disables it, and activation is refused whenever grading could not work,
# would be unbounded, or was not consented to. The dummy app has no ingest
# key, so its ingest endpoint is open, and every activation that is not
# about that acknowledges it.
class TraceEvaluationPoliciesApiTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include TraceEvaluationHelpers

  Policy = ActionAgent::TraceEvaluationPolicy
  Result = ActionAgent::TraceEvaluationResult
  CriterionResult = ActionAgent::TraceEvaluationCriterionResult
  Budget = ActionAgent::TraceGrading::Budget
  Grader = ActionAgent::TraceGrader
  Job = ActionAgent::TraceEvaluationJob

  # A trace model whose tenant is its service name, so a multi-tenant scope
  # can be exercised without an account column on the dummy app's table.
  class TenantTrace < ActionAgent::TelemetryTrace
    def self.for_account(account)
      where(service_name: "tenant-#{account&.id}")
    end
  end

  API = "/activeagents/api"

  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze
  CORRECT = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "Is the answer correct?" } }.freeze
  POLITE = { "key" => "polite", "type" => "llm_judge", "config" => { "prompt" => "Is the answer polite?" } }.freeze
  LATENCY = { "key" => "latency", "type" => "trace_latency", "config" => { "max_avg_ms" => 3_000 } }.freeze

  # Both acknowledgements, as an operator gives them when enabling.
  CONSENT = { acknowledge_provider_processing: true, acknowledge_open_ingest: true }.freeze
  HOST_CONFIG = { anthropic: { access_token: "synthetic" } }.freeze

  READINESS_KEYS = %w[
    refusal evaluation_archived judge_calls_per_trace judge actions recent_reported inline_queue open_ingest trigger_installed
    match_stale
  ].freeze
  POLICY_KEYS = %w[
    id evaluation_id agent_id agent_action state pause_reason grade_fraction judge_call_cap cost_cap_usd result_cap cap_period
    period activated_at deactivated_at provider_ack_at open_ingest_ack_at pending_results updated_by_id updated_at
  ].freeze
  PERIOD_KEYS = %w[started_at ends_at judge_calls unpriced_calls cost_usd results exhausted].freeze

  setup do
    Result.delete_all
    Policy.delete_all
    ActionAgent::TelemetryTrace.delete_all
    ActionAgent::Project.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
    ActionAgent::ProviderKey.delete_all
  end

  teardown do
    ActionAgent.permission_checker = nil
    ActionAgent.ingest_api_key = nil
    ActionAgent.trace_grading_on_host_credentials = false
    ActionAgent.multi_tenant = false
    ActionAgent.user_class = nil
    ActionAgent.account_class = nil
    ActionAgent.trace_model_class = nil
    ActionAgent.current_account_resolver = nil
  end

  def policy_path(evaluation)
    "#{API}/evaluations/#{evaluation.id}/trace_policy"
  end

  def read_policy(evaluation)
    get policy_path(evaluation)
    response.parsed_body
  end

  def put_policy(evaluation, **settings)
    put policy_path(evaluation), params: { policy: settings }, as: :json
    response.parsed_body
  end

  # Asserts the last response was a 422 refusal with +code+.
  def assert_refused(code, detail: :any)
    assert_response :unprocessable_entity
    body = response.parsed_body
    assert_equal code, body["code"], body["error"]
    assert body["error"].present?, "#{code} has a sentence"
    assert_equal detail, body["detail"] unless detail == :any
  end

  def assert_invalid
    assert_response :unprocessable_entity
    assert_equal "invalid", response.parsed_body["code"]
    assert response.parsed_body["errors"].present?, "the errors are listed"
  end

  def loaded(trace)
    ActionAgent::TelemetryTrace.find(trace.id)
  end

  def claimed(trace, evaluation, policy)
    Result.claim!(trace: loaded(trace), evaluation: evaluation, source: "auto", policy: policy).first
  end

  def rows(result)
    CriterionResult.where(trace_evaluation_result_id: result.id).order(:position).index_by(&:criterion_key)
  end

  def enqueued_result_ids
    enqueued_jobs.select { |job| job["job_class"] == Job.name }.map { |job| job["arguments"].first }
  end

  # A multi-tenant install with two tenants, signed in as the first.
  def two_tenants
    ActionAgent.user_class = "User"
    ActionAgent.account_class = "User"
    ActionAgent.multi_tenant = true
    ActionAgent.trace_model_class = "TraceEvaluationPoliciesApiTest::TenantTrace"
    mine = User.create!(email: "mine-#{SecureRandom.hex(3)}@example.com", name: "Mine", age: 30)
    theirs = User.create!(email: "theirs-#{SecureRandom.hex(3)}@example.com", name: "Theirs", age: 30)
    ActionAgent.current_account_resolver = ->(_controller) { mine }
    [ mine, theirs ]
  end

  def tenant_agent(user)
    ActionAgent::Agent.create!(name: "Support", agent_class_name: "SupportAgent", provider: "openai", model: "gpt-4o-mini", user_id: user.id)
  end

  # --- reading -----------------------------------------------------------------

  test "an evaluation without a policy reads as one that can get one" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])

    body = read_policy(evaluation)

    assert_response :ok
    assert_equal true, body["available"]
    assert_nil body["policy"]
    assert_equal READINESS_KEYS.sort, body["readiness"].keys.sort
    assert_equal ActionAgent::TraceGrading.digest(evaluation), body["version"]
    assert_nil body["project"]
    assert_equal({ "manage_evaluation_policies" => true }, body["permissions"])
    assert_equal 0, Policy.count, "reading creates nothing"
  end

  # --- state and settings ------------------------------------------------------

  test "an authorised operator enables, configures, pauses and disables" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    asked = []
    ActionAgent.permission_checker = lambda do |_user, action, subject|
      asked << [ action, subject.class, subject.evaluation_id, subject.new_record? ]
      action != :manage_evaluation_policies
    end

    put_policy(evaluation, state: "active", **CONSENT)
    assert_response :forbidden
    assert_equal "manage_evaluation_policies", response.parsed_body["permission"]
    assert_equal 0, Policy.count
    body = read_policy(evaluation)
    assert_response :ok
    assert_equal false, body.dig("permissions", "manage_evaluation_policies")
    assert_equal [ [ :manage_evaluation_policies, Policy, evaluation.id, true ] ], asked.uniq

    ActionAgent.permission_checker = nil
    created = put_policy(evaluation, grade_fraction: 0.1, judge_call_cap: 100, cap_period: "day", result_cap: 1000)
    assert_response :ok
    assert_equal POLICY_KEYS.sort, created["policy"].keys.sort
    assert_equal PERIOD_KEYS.sort, created.dig("policy", "period").keys.sort
    assert_equal [ "disabled", "0.1", 100, "day", 1000 ],
                 created["policy"].values_at("state", "grade_fraction", "judge_call_cap", "cap_period", "result_cap")

    %w[active paused active disabled].each do |state|
      body = put_policy(evaluation, state: state, **(state == "active" ? CONSENT : {}))
      assert_response :ok
      assert_equal state, body.dig("policy", "state")
      assert_equal state, Policy.sole.state
    end

    asked.clear
    ActionAgent.permission_checker = lambda do |_user, action, subject|
      asked << [ action, subject.new_record? ]
      action != :manage_evaluation_policies
    end
    [ { state: "active", **CONSENT }, { judge_call_cap: 5 }, { result_cap: 5_000, grade_fraction: 1 } ].each do |change|
      put_policy(evaluation, **change)
      assert_response :forbidden
      assert_equal "manage_evaluation_policies", response.parsed_body["permission"]
    end
    assert_equal [ [ :manage_evaluation_policies, false ] ], asked.uniq, "the existing policy is the subject"
    assert_equal [ "disabled", 0.1, 100, 1000 ],
                 Policy.sole.then { |row| [ row.state, row.grade_fraction.to_f, row.judge_call_cap, row.result_cap ] }
    ActionAgent.permission_checker = nil

    put_policy(evaluation, state: "paused")
    assert_refused "invalid_transition"
    assert_equal "disabled", Policy.sole.state

    [
      { grade_fraction: 1.5 }, { judge_call_cap: -1 }, { judge_call_cap: 1_000_001 }, { result_cap: 0 },
      { cap_period: "week" }, { state: "asleep" }
    ].each do |change|
      put_policy(evaluation, **change)
      assert_invalid
    end
    assert_equal [ "disabled", 0.1, 100, 1000, "day" ],
                 Policy.sole.then { |row| [ row.state, row.grade_fraction.to_f, row.judge_call_cap, row.result_cap, row.cap_period ] }
  end

  # --- activation refusals -----------------------------------------------------

  test "an archived evaluation cannot be enabled" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ]).tap(&:archive!)

    put_policy(evaluation, state: "active", **CONSENT)

    assert_refused "incompatible", detail: "evaluation_archived"
    assert_equal 0, Policy.count, "a refused first change creates nothing"
  end

  test "a scenario suite cannot be enabled" do
    suite = support_evaluation(support_agent, [ ANSWERS ])
    suite.replace_scenarios!([ { "key" => "late-order", "prompt" => SUPPORT_PROMPT } ])

    put_policy(suite, state: "active", **CONSENT)

    assert_refused "incompatible", detail: "scenario_suite"
  end

  test "an evaluation of the judge's own agent cannot be enabled" do
    judge_agent = ActionAgent::Agent.create!(
      name: "EvaluationJudgeAgent.score", status: :observed, provider: "openai", model: "gpt-4o-mini",
      service_name: SUPPORT_SERVICE, agent_class_name: ActionAgent::EvaluationRunnerService::JUDGE_AGENT_NAME, action_name: "score"
    )

    put_policy(support_evaluation(judge_agent, [ ANSWERS ]), state: "active", **CONSENT)

    assert_refused "incompatible", detail: "judge_agent"
  end

  test "an agent whose traces cannot match its class name cannot be enabled" do
    bot = ActionAgent::Agent.create!(name: "Support bot", agent_class_name: "SupportBot", provider: "openai", model: "gpt-4o-mini")
    put_policy(support_evaluation(bot, [ ANSWERS ]), state: "active", **CONSENT)
    assert_refused "agent_class_mismatch"

    named = ActionAgent::Agent.create!(name: "Support", provider: "openai", model: "gpt-4o-mini")
    [ mirrored_support_agent, named ].each do |agent|
      assert_equal "active", put_policy(support_evaluation(agent, [ ANSWERS ]), state: "active", **CONSENT).dig("policy", "state")
      assert_response :ok
    end
  end

  test "an evaluation that asks the judge cannot be enabled without one" do
    evaluation = support_evaluation(support_agent, [ CORRECT ])

    ActiveAgent.stub(:configuration, {}) { put_policy(evaluation, state: "active", judge_call_cap: 10, **CONSENT) }

    assert_refused "judge_unavailable"
    assert response.parsed_body["detail"].present?, "the detail says why the judge cannot be asked"
  end

  test "an evaluation that asks the judge cannot be enabled with no judge calls to spend" do
    judged = support_evaluation(support_agent, [ CORRECT ])
    with_judge(counting_judge) { put_policy(judged, state: "active", judge_call_cap: 0, **CONSENT) }
    assert_refused "judge_call_cap_zero"

    rules = support_evaluation(support_agent, [ ANSWERS ])
    assert_equal [ "active", 0 ], put_policy(rules, state: "active", judge_call_cap: 0, **CONSENT)["policy"].values_at("state", "judge_call_cap")
  end

  test "a tenant's judge does not run on the host's credentials unless the host allows it" do
    mine, = two_tenants
    evaluation = support_evaluation(tenant_agent(mine), [ CORRECT ])
    activate = lambda do
      ActiveAgent.stub(:configuration, HOST_CONFIG) do
        with_judge(counting_judge) { put_policy(evaluation, state: "active", judge_call_cap: 10, acknowledge_provider_processing: true) }
      end
    end

    activate.call
    assert_refused "judge_on_host_credentials"
    assert_equal "host", ActiveAgent.stub(:configuration, HOST_CONFIG) { with_judge(counting_judge) { Grader.judge_status(evaluation)[:credentials] } }

    ActionAgent.trace_grading_on_host_credentials = true
    assert_equal "active", activate.call.dig("policy", "state")
    assert_response :ok
  end

  test "a single-tenant install never asks whose credentials the judge runs on" do
    evaluation = support_evaluation(support_agent, [ CORRECT ])

    body = ActiveAgent.stub(:configuration, HOST_CONFIG) do
      with_judge(counting_judge) do
        assert_equal "host", Grader.judge_status(evaluation)[:credentials]
        put_policy(evaluation, state: "active", judge_call_cap: 10, **CONSENT)
      end
    end

    assert_response :ok
    assert_equal "active", body.dig("policy", "state")
  end

  test "a cost cap needs a judge model with a known price" do
    assert_equal "default", ActionAgent::ModelPricing.rate_detail(UNPRICED_MODEL, provider: :anthropic)[:source]
    assert_not_equal "default", ActionAgent::ModelPricing.rate_detail("claude-haiku-4-5", provider: :anthropic)[:source]
    unpriced = support_evaluation(support_agent, [ CORRECT ], judge_model: UNPRICED_MODEL)
    priced = support_evaluation(support_agent, [ CORRECT ], judge_model: "claude-haiku-4-5")

    with_judge(counting_judge) do
      put_policy(unpriced, state: "active", judge_call_cap: 10, cost_cap_usd: 5, **CONSENT)
      assert_refused "cost_cap_unpriced"

      assert_equal [ "active", "5.0" ],
                   put_policy(priced, state: "active", judge_call_cap: 10, cost_cap_usd: 5, **CONSENT)["policy"].values_at("state", "cost_cap_usd")
      assert_response :ok
    end

    # An evaluation without judge criteria never asks the judge, so a cost
    # cap, like the judge call cap, does not apply to it.
    rules_only = support_evaluation(support_agent, [ ANSWERS ], judge_model: UNPRICED_MODEL)
    assert_equal "active", put_policy(rules_only, state: "active", cost_cap_usd: 5, acknowledge_open_ingest: true).dig("policy", "state")
    assert_response :ok
  end

  test "an evaluation that asks the judge needs the operator to acknowledge that answers go to its provider" do
    evaluation = support_evaluation(support_agent, [ CORRECT ])

    with_judge(counting_judge) do
      put_policy(evaluation, state: "active", judge_call_cap: 10, acknowledge_open_ingest: true)
      assert_refused "acknowledgement_required"

      freeze_time
      body = put_policy(evaluation, state: "active", judge_call_cap: 10, **CONSENT)
      assert_response :ok
      assert_equal Time.current.iso8601, body.dig("policy", "provider_ack_at")
      assert_equal Time.current, Policy.sole.provider_ack_at

      put_policy(evaluation, state: "paused")
      assert_equal "active", put_policy(evaluation, state: "active").dig("policy", "state"), "a resume needs no second acknowledgement"
      assert_response :ok
    end
  end

  test "an open ingest endpoint needs the operator's acknowledgement" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    assert ActionAgent.ingest_api_key.blank?

    put_policy(evaluation, state: "active")
    assert_refused "open_ingest_acknowledgement_required"

    freeze_time
    body = put_policy(evaluation, state: "active", acknowledge_open_ingest: true)
    assert_response :ok
    assert_equal [ "active", Time.current.iso8601, nil ], body["policy"].values_at("state", "open_ingest_ack_at", "provider_ack_at")

    ActionAgent.ingest_api_key = "synthetic-ingest-key"
    keyed = support_evaluation(support_agent, [ ANSWERS ])
    assert_equal [ "active", nil ], put_policy(keyed, state: "active")["policy"].values_at("state", "open_ingest_ack_at")
  end

  test "grading is not enabled where jobs run inline" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])

    Job.stub(:queue_adapter_name, "inline") { put_policy(evaluation, state: "active", **CONSENT) }

    assert_refused "inline_queue_adapter"
    assert_equal 0, Policy.count
  end

  test "a rules-only evaluation is enabled with no judge and only the open-ingest acknowledgement" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])

    body = ActiveAgent.stub(:configuration, {}) { put_policy(evaluation, state: "active", acknowledge_open_ingest: true) }

    assert_response :ok
    assert_equal [ "active", nil ], body["policy"].values_at("state", "provider_ack_at")
    assert_equal false, body.dig("readiness", "judge", "needed")
  end

  # --- what a policy is attached to --------------------------------------------

  test "a policy belongs to one agent and project" do
    agent = mirrored_support_agent
    evaluation = support_evaluation(agent, [ ANSWERS ])

    body = put_policy(evaluation, grade_fraction: 0.5)
    assert_equal agent.id, body.dig("policy", "agent_id")
    assert_nil body["project"]

    project = ActionAgent::Project.create!(name: "Support desk", repository: "acme/support", target_agent: agent)
    assert_equal({ "id" => project.id, "name" => "Support desk" }, read_policy(evaluation)["project"])
  end

  test "a policy names its rubric, and an evaluation has one" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])

    first = put_policy(evaluation, grade_fraction: 0.5)
    second = put_policy(evaluation, grade_fraction: 0.25)

    assert_equal evaluation.id, first.dig("policy", "evaluation_id")
    assert_equal ActionAgent::TraceGrading.digest(evaluation), first["version"]
    assert_equal first.dig("policy", "id"), second.dig("policy", "id"), "the second PUT updates the one policy"
    assert_equal [ [ evaluation.id, 0.25 ] ], Policy.pluck(:evaluation_id, :grade_fraction).map { |id, fraction| [ id, fraction.to_f ] }
  end

  test "a first PUT that loses the race to create the policy updates the one created" do
    lookup = Policy.method(:find_by)
    build = Policy.method(:new)

    # The other request's row is committed before this one's uniqueness
    # check runs, and before its insert, so the insert itself is refused.
    [ :uniqueness_check, :unique_index ].each do |refused_by|
      evaluation = support_evaluation(support_agent, [ ANSWERS ])
      other = Policy.create!(evaluation: evaluation, grade_fraction: 0.5)
      missed = false
      first_lookup = ->(*args, **options) { missed ? lookup.call(*args, **options) : (missed = true) && nil }
      unchecked = lambda do |*args, **options, &block|
        build.call(*args, **options, &block).tap do |policy|
          next unless refused_by == :unique_index

          policy.define_singleton_method(:valid?) do |context = nil|
            super(context)
            errors.delete(:evaluation_id)
            errors.empty?
          end
        end
      end

      body = Policy.stub(:find_by, first_lookup) { Policy.stub(:new, unchecked) { put_policy(evaluation, grade_fraction: 0.25, result_cap: 10) } }

      assert_response :ok, "refused by the #{refused_by}"
      assert_equal [ other.id, "0.25", 10 ], body["policy"].values_at("id", "grade_fraction", "result_cap")
      assert_equal [ [ other.id, 0.25 ] ], Policy.where(evaluation_id: evaluation.id).pluck(:id, :grade_fraction).map { |id, fraction| [ id, fraction.to_f ] }
    end
  end

  # --- the cap period ----------------------------------------------------------

  test "the cap period cannot be changed to dodge the cap" do
    travel_to Time.utc(2026, 12, 10, 15, 30)
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    put_policy(evaluation, judge_call_cap: 5)
    policy = Policy.sole
    day = Budget.period_start(policy)

    policy.update_columns(period_started_at: day, period_judge_calls: 3)
    put_policy(evaluation, cap_period: "month")
    assert_refused "cap_period_in_use"
    assert_equal "day", policy.reload.cap_period

    policy.update_columns(cap_period: "month", period_started_at: day.beginning_of_month, period_judge_calls: 3)
    put_policy(evaluation, cap_period: "day")
    assert_refused "cap_period_in_use"

    policy.update_columns(cap_period: "day", period_started_at: day, period_judge_calls: 0, period_results: 1)
    put_policy(evaluation, cap_period: "month")
    assert_refused "cap_period_in_use"

    # Counters left from a period that is over count nothing now.
    policy.update_columns(period_started_at: day - 1.day, period_judge_calls: 4, period_unpriced_calls: 1,
                          period_cost_usd: 0.25, period_results: 2)
    monthly = put_policy(evaluation, cap_period: "month")
    assert_response :ok
    assert_equal [ "2026-12-01T00:00:00Z", "2027-01-01T00:00:00Z", 0, 0, "0.0", 0 ],
                 monthly.dig("policy", "period").values_at("started_at", "ends_at", "judge_calls", "unpriced_calls", "cost_usd", "results")
    assert_equal [ "month", day.beginning_of_month, 0, 0, 0, 0 ],
                 policy.reload.then { |row| [ row.cap_period, row.period_started_at, *Budget::COUNTERS.map { |name| row[name].to_i } ] }

    daily = put_policy(evaluation, cap_period: "day")
    assert_response :ok
    assert_equal [ "2026-12-10T00:00:00Z", "2026-12-11T00:00:00Z" ], daily.dig("policy", "period").values_at("started_at", "ends_at")
    assert_equal [ "day", day ], policy.reload.then { |row| [ row.cap_period, row.period_started_at ] }

    # A policy that has counted nothing yet.
    unused = support_evaluation(support_agent, [ ANSWERS ])
    put_policy(unused, judge_call_cap: 5)
    assert_nil Policy.find_by!(evaluation_id: unused.id).period_started_at
    fresh = put_policy(unused, cap_period: "month")
    assert_response :ok
    assert_equal [ "2026-12-01T00:00:00Z", 0, 0, "0.0", 0 ],
                 fresh.dig("policy", "period").values_at("started_at", "judge_calls", "unpriced_calls", "cost_usd", "results")
    assert_equal [ "month", day.beginning_of_month, 0, 0, 0, 0 ],
                 Policy.find_by!(evaluation_id: unused.id).then { |row| [ row.cap_period, row.period_started_at, *Budget::COUNTERS.map { |name| row[name].to_i } ] }
  end

  test "settings change while a policy is active without a change of state" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    put_policy(evaluation, state: "active", judge_call_cap: 5, **CONSENT)

    body = put_policy(evaluation, judge_call_cap: 50, grade_fraction: 0.75, agent_action: "reply", result_cap: 10)
    assert_response :ok
    assert_equal [ "active", 50, "0.75", "reply", 10 ],
                 body["policy"].values_at("state", "judge_call_cap", "grade_fraction", "agent_action", "result_cap")

    cleared = put_policy(evaluation, agent_action: "")
    assert_equal [ "active", nil ], cleared["policy"].values_at("state", "agent_action")
    assert_nil Policy.sole.agent_action
  end

  # --- pause and disable -------------------------------------------------------

  test "pausing keeps the activation, disabling ends it" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    travel_to Time.utc(2026, 12, 1, 9)
    first = put_policy(evaluation, state: "active", **CONSENT)["policy"]
    assert_equal [ "2026-12-01T09:00:00Z", nil ], first.values_at("activated_at", "deactivated_at")

    travel 1.hour
    put_policy(evaluation, state: "paused")
    travel 1.hour
    resumed = put_policy(evaluation, state: "active")["policy"]
    assert_equal [ "2026-12-01T09:00:00Z", nil ], resumed.values_at("activated_at", "deactivated_at")

    travel 1.hour
    disabled = put_policy(evaluation, state: "disabled")["policy"]
    assert_equal [ "2026-12-01T09:00:00Z", "2026-12-01T12:00:00Z" ], disabled.values_at("activated_at", "deactivated_at")

    travel 1.hour
    enabled = put_policy(evaluation, state: "active")["policy"]
    assert_equal [ "2026-12-01T13:00:00Z", nil ], enabled.values_at("activated_at", "deactivated_at")
  end

  test "a policy's times are sent in UTC whatever the host's time zone" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])
    travel_to Time.utc(2026, 12, 1, 9)
    zone = Time.zone

    begin
      Time.zone = "Pacific Time (US & Canada)"
      put_policy(evaluation, state: "active", **CONSENT)
      travel 1.hour
      policy = put_policy(evaluation, state: "disabled")["policy"]
    ensure
      Time.zone = zone
    end

    assert_equal [ "2026-12-01T09:00:00Z", "2026-12-01T10:00:00Z", "2026-12-01T09:00:00Z", "2026-12-01T10:00:00Z" ],
                 policy.values_at("activated_at", "deactivated_at", "open_ingest_ack_at", "updated_at")
    assert_equal [ "2026-12-01T00:00:00Z", "2026-12-02T00:00:00Z" ], policy["period"].values_at("started_at", "ends_at")
  end

  test "resuming finishes the results a pause gave back, without asking the judge again" do
    evaluation = support_evaluation(support_agent, [ CORRECT, POLITE ])
    policy = with_judge(counting_judge) { active_policy(evaluation, judge_call_cap: 10) }
    result = claimed(reply_trace, evaluation, policy)
    judge = counting_judge(on_prompt: ->(_) { policy.update_columns(state: "paused") if judge.prompts.size == 1 })
    with_judge(judge) { Grader.call(result) }
    assert_equal [ "pending", %w[correct] ], [ result.reload.status, rows(result).keys ]
    assert_equal 1, read_policy(evaluation).dig("policy", "pending_results")

    with_judge(judge) { put_policy(evaluation, state: "active") }
    assert_response :ok
    assert_equal [ result.id ], enqueued_result_ids

    with_judge(judge) { perform_enqueued_jobs(only: Job) }
    assert_equal [ "complete", "passed" ], [ result.reload.status, result.outcome ]
    assert_equal 2, judge.prompts.size, "the first judge criterion was not asked again"
    assert_includes judge.prompts.last, POLITE["config"]["prompt"]
    assert_equal 0, read_policy(evaluation).dig("policy", "pending_results")
  end

  test "disabling completes the results a pause gave back without the judge" do
    evaluation = support_evaluation(support_agent, [ CORRECT, POLITE ])
    policy = with_judge(counting_judge) { active_policy(evaluation, judge_call_cap: 10) }
    result = claimed(reply_trace, evaluation, policy)
    judge = counting_judge(on_prompt: ->(_) { policy.update_columns(state: "paused") })
    with_judge(judge) { Grader.call(result) }
    assert_equal "pending", result.reload.status

    put_policy(evaluation, state: "disabled")
    assert_response :ok
    assert_equal [ result.id ], enqueued_result_ids

    with_judge(judge) { perform_enqueued_jobs(only: Job) }
    assert_equal "complete", result.reload.status
    assert_equal [ "unscorable", "policy_inactive" ], rows(result)["polite"].then { |row| [ row.state, row.reason ] }
    assert_equal 1, judge.prompts.size, "no judge call after the policy was disabled"
  end

  test "a policy that can no longer grade is paused with the reason, and resuming checks again" do
    evaluation = support_evaluation(support_agent, [ CORRECT ])
    policy = with_judge(counting_judge) { active_policy(evaluation, judge_call_cap: 10) }

    assert policy.pause_for!("judge_unavailable")
    assert_equal [ "paused", "judge_unavailable" ], Policy.find(policy.id).then { |row| [ row.state, row.pause_reason ] }
    assert_equal [ "paused", "judge_unavailable" ], read_policy(evaluation)["policy"].values_at("state", "pause_reason")
    assert_not policy.pause_for!("evaluation_incompatible"), "a policy that is not active is left alone"
    assert_equal "judge_unavailable", Policy.find(policy.id).pause_reason

    ActiveAgent.stub(:configuration, {}) { put_policy(evaluation, state: "active") }
    assert_refused "judge_unavailable"
    assert_equal [ "paused", "judge_unavailable" ], Policy.find(policy.id).then { |row| [ row.state, row.pause_reason ] }

    resumed = with_judge(counting_judge) { put_policy(evaluation, state: "active") }
    assert_equal [ "active", nil ], resumed["policy"].values_at("state", "pause_reason")

    put_policy(evaluation, state: "disabled")
    assert_not Policy.find(policy.id).pause_for!("judge_unavailable")
    assert_equal [ "disabled", nil ], Policy.find(policy.id).then { |row| [ row.state, row.pause_reason ] }
  end

  # --- readiness ---------------------------------------------------------------

  test "readiness says what stands in the way of grading the agent's traces" do
    agent = mirrored_support_agent
    rules = support_evaluation(agent, [ ANSWERS ])
    assert_equal true, read_policy(rules).dig("readiness", "open_ingest")
    assert_equal "open_ingest_acknowledgement_required", read_policy(rules).dig("readiness", "refusal")
    ActionAgent.ingest_api_key = "synthetic-ingest-key"
    assert_equal [ false, nil ], read_policy(rules)["readiness"].values_at("open_ingest", "refusal")

    reply_trace(action: "reply")
    reply_trace(action: "title")
    reply_trace(action: "reply", status: "ERROR")
    reply_trace(action: "reply", agent_class: "BillingAgent")
    readiness = read_policy(rules)["readiness"]
    assert_equal %w[reply title], readiness["actions"].sort
    assert_equal 2, readiness["recent_reported"], "the errored trace is not counted"
    assert_equal [ false, false, 0 ], readiness.values_at("evaluation_archived", "inline_queue", "judge_calls_per_trace")

    desk = ActionAgent::Agent.create!(name: "Help desk", agent_class_name: "HelpDeskAgent", provider: "openai", model: "gpt-4o-mini")
    dashboard_run_trace(agent: desk)
    desk_readiness = read_policy(support_evaluation(desk, [ ANSWERS ]))["readiness"]
    assert_equal [ [ ActionAgent::Agent::DEFAULT_ACTION ], 0 ], desk_readiness.values_at("actions", "recent_reported")

    put_policy(rules, grade_fraction: 0.5)
    assert_equal false, read_policy(rules).dig("readiness", "match_stale")
    agent.update!(agent_class_name: "HelpDeskTwoAgent")
    assert_equal true, read_policy(rules).dig("readiness", "match_stale")
  end

  test "readiness shows whose credentials the judge would use" do
    evaluation = support_evaluation(support_agent, [ CORRECT, POLITE ])

    ActionAgent::ProviderKey.create!(provider: "anthropic", credential: "sk-ant-synthetic")
    owner = with_judge(counting_judge) { read_policy(evaluation)["readiness"] }
    assert_equal [ true, true, "anthropic", "owner" ], owner["judge"].values_at("needed", "ready", "provider", "credentials")
    assert_equal 2, owner["judge_calls_per_trace"]

    ActionAgent::ProviderKey.delete_all
    host = ActiveAgent.stub(:configuration, HOST_CONFIG) { with_judge(counting_judge) { read_policy(evaluation)["readiness"] } }
    assert_equal "host", host.dig("judge", "credentials")
    assert_equal %w[credentials model model_source needed priced provider ready reason], host["judge"].keys.sort
  end

  test "the period shows which cap is reached" do
    freeze_time
    judged = support_evaluation(support_agent, [ CORRECT ])
    rules = support_evaluation(support_agent, [ ANSWERS ])
    [ judged, rules ].each { |evaluation| put_policy(evaluation, judge_call_cap: 5) }
    Policy.find_each { |policy| policy.update_columns(period_started_at: Budget.period_start(policy), period_judge_calls: 5) }

    assert_equal [ "judge_calls", 5 ], read_policy(judged).dig("policy", "period").values_at("exhausted", "judge_calls")
    assert_equal [ nil, 5 ], read_policy(rules).dig("policy", "period").values_at("exhausted", "judge_calls"),
                 "a rules-only policy ignores the judge caps"
  end

  # --- scope -------------------------------------------------------------------

  test "another tenant's evaluation is not found" do
    mine, theirs = two_tenants
    my_evaluation = support_evaluation(tenant_agent(mine), [ ANSWERS ])
    their_evaluation = support_evaluation(tenant_agent(theirs), [ ANSWERS ])

    get policy_path(their_evaluation)
    assert_response :not_found
    put_policy(their_evaluation, grade_fraction: 0.5)
    assert_response :not_found
    assert_equal 0, Policy.count

    put_policy(my_evaluation, grade_fraction: 0.5)
    assert_response :ok
    assert_equal [ my_evaluation.id ], Policy.pluck(:evaluation_id)
    assert_equal false, read_policy(my_evaluation).dig("readiness", "open_ingest"), "a multi-tenant install authenticates ingest"
  end

  # --- an install without the tables -------------------------------------------

  test "an install that has not migrated keeps answering" do
    evaluation = support_evaluation(support_agent, [ ANSWERS ])

    without_trace_evaluation_tables do
      get policy_path(evaluation)
      assert_response :ok
      assert_equal({ "available" => false }, response.parsed_body)

      put_policy(evaluation, state: "active", **CONSENT)
      assert_response :service_unavailable
      assert_equal "unavailable", response.parsed_body["code"]
    end
  end
end
