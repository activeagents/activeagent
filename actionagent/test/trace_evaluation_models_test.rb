# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# The records a graded trace is stored in. A result links one trace to the
# version of the evaluation that graded it, and there is one per trace,
# evaluation and identity however often it is asked for. Its criterion rows
# add up to an outcome. A policy says which of an agent's incoming traces an
# evaluation grades.
class TraceEvaluationModelsTest < ActiveSupport::TestCase
  include TraceEvaluationHelpers

  Grading = ActionAgent::TraceGrading
  Policy = ActionAgent::TraceEvaluationPolicy
  Result = ActionAgent::TraceEvaluationResult
  CriterionResult = ActionAgent::TraceEvaluationCriterionResult

  JUDGED = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "Is the answer correct?" } }.freeze
  TOOL = { "key" => "calls_lookup_order", "type" => "tool_called", "config" => { "tool" => "lookup_order", "min_calls" => 1 } }.freeze
  RULES = [ { "key" => "answers", "type" => "response_present" }, TOOL ].freeze

  StoredTrace = Struct.new(:id)

  setup do
    ActionAgent::TelemetryTrace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
  end

  # The digest a version is defined as, worked out here rather than asked of
  # the code under test: SHA-256 of the snapshot as JSON with every object's
  # keys sorted.
  def digest_of(snapshot)
    sorted = lambda do |value|
      case value
      when Hash then value.sort_by { |key, _| key.to_s }.to_h { |key, entry| [ key.to_s, sorted.call(entry) ] }
      when Array then value.map(&sorted)
      else value
      end
    end
    Digest::SHA256.hexdigest(JSON.generate(sorted.call(snapshot)))
  end

  def active_policy(evaluation, **attributes)
    Policy.create!(evaluation: evaluation, **attributes).tap { |policy| policy.update_columns(state: "active") }
  end

  # A manual result of +evaluation+ on a trace of its own, with one criterion
  # row per [state, reason] pair.
  def graded(evaluation, rows, **columns)
    result, = Result.claim!(trace: reply_trace, evaluation: evaluation, source: "manual")
    rows.each_with_index { |(state, reason), position| criterion_row(result, position, state, reason) }
    result.update_columns(columns) if columns.any?
    result
  end

  def criterion_row(result, position, state, reason = nil)
    scored = CriterionResult::SCORED_STATES.include?(state)
    CriterionResult.create!(
      result: result, position: position, criterion_key: "criterion_#{position}", criterion_type: "llm_judge",
      state: state, reason: reason, score: scored ? (state == "passed" ? 1.0 : 0.2) : nil
    )
  end

  test "the version is a stable digest of the rubric" do
    evaluation = support_evaluation(support_agent, [ JUDGED, TOOL ])
    digest = Grading.digest(evaluation)
    variant = lambda do |**changes|
      ActionAgent::Evaluation.new({ judge_kind: evaluation.judge_kind, judge_model: evaluation.judge_model, criteria: evaluation.criteria }.merge(changes))
    end

    assert_match(/\A[0-9a-f]{64}\z/, digest)
    assert_equal digest, Grading.digest(ActionAgent::Evaluation.find(evaluation.id)), "a second read gives the same version"
    assert_equal digest, Grading.digest(variant.call), "the same rubric on another record is the same version"
    assert_equal digest, digest_of(Grading.snapshot(evaluation))

    reordered = variant.call(criteria: [
      { "config" => { "prompt" => "Is the answer correct?" }, "type" => "llm_judge", "key" => "correct" },
      { "config" => { "min_calls" => 1, "tool" => "lookup_order" }, "type" => "tool_called", "key" => "calls_lookup_order" }
    ])
    assert_not_equal JSON.generate(evaluation.criteria), JSON.generate(reordered.criteria), "the keys really are in another order"
    assert_equal digest, Grading.digest(reordered)

    reworded = variant.call(criteria: [ JUDGED.merge("config" => { "prompt" => "Is the answer polite?" }), TOOL ])
    longer = variant.call(criteria: [ JUDGED, TOOL, { "key" => "answers", "type" => "response_present" } ])
    swapped = variant.call(criteria: [ TOOL, JUDGED ])
    pinned = variant.call(judge_model: "anthropic/claude-haiku-4-5")
    versions = [ digest, *[ reworded, longer, swapped, pinned ].map { |changed| Grading.digest(changed) } ]
    assert_equal versions.uniq, versions, "a changed prompt, an added criterion, another order and a pinned judge are each another version"

    snapshot = Grading.snapshot(evaluation)
    assert_equal %w[criteria judge_kind judge_model pass_threshold scorer], snapshot.keys.sort
    assert_equal [ JUDGED, TOOL ], snapshot["criteria"]
    assert_equal [ "llm", nil, 0.7, 1 ], snapshot.values_at("judge_kind", "judge_model", "pass_threshold", "scorer")
    assert_equal "anthropic/claude-haiku-4-5", Grading.snapshot(pinned)["judge_model"]
  end

  test "a result links to its trace and names the evaluation version" do
    evaluation = support_evaluation(support_agent, RULES)
    policy = Policy.create!(evaluation: evaluation, grade_fraction: 0.25, judge_call_cap: 200, agent_action: "reply")
    operator = User.create!(name: "Ada", email: "ada-#{SecureRandom.hex(3)}@example.com", age: 30)
    trace = reply_trace
    digest = Grading.digest(evaluation)
    assert_not_nil trace.agent_id
    assert_not_nil trace.agent_version_id

    automatic, = Result.claim!(trace: trace, evaluation: evaluation, source: "auto", policy: policy)
    manual, = Result.claim!(trace: trace, evaluation: evaluation, source: "manual", requested_by: operator)

    assert_equal "auto", automatic.identity_key
    assert_equal "manual:#{digest.first(16)}", manual.identity_key
    [ automatic, manual ].each do |claimed|
      result = Result.find(claimed.id)
      assert_equal trace, result.telemetry_trace
      assert_equal evaluation, result.evaluation
      assert_equal [ trace.agent_id, trace.agent_version_id, "reply" ], [ result.agent_id, result.agent_version_id, result.agent_action ]
      assert_equal trace.reload.created_at, result.trace_received_at
      assert_equal digest, result.evaluation_digest
      assert_equal digest, digest_of(result.evaluation_snapshot), "the stored snapshot is the one the digest names"
      assert_equal [ "pending", nil, 0, 0 ], [ result.status, result.outcome, result.judge_calls, result.attempts ]
    end

    stored = Result.find(automatic.id)
    assert_equal [ "auto", policy.id, nil ], [ stored.source, stored.policy_id, stored.requested_by_id ]
    assert_equal({ "grade_fraction" => "0.25", "judge_call_cap" => 200, "cost_cap_usd" => nil, "result_cap" => 1000,
                   "cap_period" => "day", "agent_action" => "reply" }, stored.policy_snapshot)
    stored = Result.find(manual.id)
    assert_equal [ "manual", nil, operator.id, nil ], [ stored.source, stored.policy_id, stored.requested_by_id, stored.policy_snapshot ]
  end

  # The traces table does not bound an action's length on every database,
  # and the result's copy of it does.
  test "a result keeps as much of a long action as its column holds" do
    evaluation = support_evaluation(mirrored_support_agent, RULES)
    action = "reply_#{'x' * 300}"
    trace = reply_trace(action: action)
    assert_equal action, trace.reload.agent_action

    result, created = Result.claim!(trace: trace, evaluation: evaluation, source: "manual")

    assert created
    assert_equal 255, Result::AGENT_ACTION_LIMIT
    assert_equal Result::AGENT_ACTION_LIMIT, Result.columns_hash["agent_action"].limit
    assert_equal action.first(255), Result.find(result.id).agent_action

    actionless = reply_trace
    actionless.update_columns(agent_action: nil)
    result, = Result.claim!(trace: actionless, evaluation: evaluation, source: "manual")
    assert_nil Result.find(result.id).agent_action
  end

  test "claiming twice returns one row" do
    evaluation = support_evaluation(support_agent, RULES)
    trace = reply_trace

    first, created = Result.claim!(trace: trace, evaluation: evaluation, source: "manual")
    again, created_again = Result.claim!(trace: trace, evaluation: evaluation, source: "manual")

    assert_equal [ true, false ], [ created, created_again ]
    assert_equal first, again
    assert_equal 1, Result.where(telemetry_trace_id: trace.id).count

    evaluation.update!(criteria: RULES + [ { "key" => "brief", "type" => "min_length", "config" => { "chars" => 10 } } ])
    second, created = Result.claim!(trace: trace, evaluation: evaluation, source: "manual")

    assert created, "a changed evaluation is another version, and a manual result is per version"
    assert_not_equal first.id, second.id
    assert_equal [ first.id, second.id ].sort, Result.where(telemetry_trace_id: trace.id).ids.sort
    assert_equal Grading.digest(evaluation), second.evaluation_digest
    assert_not_equal first.evaluation_digest, second.evaluation_digest
  end

  test "an automatic result is one per trace and evaluation, whatever the version" do
    evaluation = support_evaluation(support_agent, RULES)
    trace = reply_trace

    first, created = Result.claim!(trace: trace, evaluation: evaluation, source: "auto")
    evaluation.update!(criteria: [ TOOL ])
    again, created_again = Result.claim!(trace: trace, evaluation: evaluation, source: "auto")

    assert_equal [ true, false ], [ created, created_again ]
    assert_equal first, again
    assert_equal first.evaluation_digest, again.evaluation_digest, "the row keeps the version it was created for"
  end

  test "a duplicate claim inside an open transaction fails in a savepoint and leaves the transaction usable" do
    evaluation = support_evaluation(support_agent, RULES)
    trace = reply_trace
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }
    during_duplicate = nil
    duplicate = row = nil

    Result.transaction do
      # The first claim writes, so the surrounding transaction has begun
      # before the statements of the duplicate are collected.
      first, = Result.claim!(trace: trace, evaluation: evaluation, source: "auto")
      statements.clear
      duplicate = Result.claim!(trace: trace, evaluation: evaluation, source: "auto")
      during_duplicate = statements.dup
      row = criterion_row(first, 0, "passed")
    end

    assert_equal [ Result.find_by!(telemetry_trace_id: trace.id), false ], duplicate
    assert_equal 1, during_duplicate.count { |sql| sql.start_with?("SAVEPOINT") }, during_duplicate.inspect
    assert_equal 1, during_duplicate.count { |sql| sql.start_with?("ROLLBACK TO SAVEPOINT") }, "only the refused insert is undone"
    assert during_duplicate.any? { |sql| sql.start_with?("INSERT") }, "the duplicate is found by the unique index, not looked up first"
    assert CriterionResult.exists?(row.id), "a row written after the refused insert is saved"
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  test "a claim for a trace that no longer exists creates nothing" do
    evaluation = support_evaluation(support_agent, RULES)
    trace = reply_trace
    ActionAgent::TelemetryTrace.where(id: trace.id).delete_all

    assert_equal [ nil, false ], Result.claim!(trace: trace, evaluation: evaluation, source: "manual")
    assert_equal 0, Result.count
  end

  test "results go with their trace and their evaluation" do
    evaluation = support_evaluation(support_agent, RULES)
    policy = Policy.create!(evaluation: evaluation)
    kept_trace = reply_trace
    removed, = Result.claim!(trace: reply_trace, evaluation: evaluation, source: "auto", policy: policy)
    kept, = Result.claim!(trace: kept_trace, evaluation: evaluation, source: "auto", policy: policy)
    [ removed, kept ].each { |result| 2.times { |position| criterion_row(result, position, "passed") } }

    ActionAgent::TelemetryTrace.where(id: removed.telemetry_trace_id).delete_all

    assert_not Result.exists?(removed.id), "a trace deleted without callbacks takes its result"
    assert_equal 0, CriterionResult.where(trace_evaluation_result_id: removed.id).count
    assert_equal 2, CriterionResult.where(trace_evaluation_result_id: kept.id).count, "another trace's result stays"

    evaluation.destroy!

    assert_not Result.exists?(kept.id)
    assert_not Policy.exists?(policy.id)
    assert_equal 0, CriterionResult.count
    assert ActionAgent::TelemetryTrace.exists?(kept_trace.id), "the trace itself stays"
  end

  test "a result outlives its policy" do
    evaluation = support_evaluation(support_agent, RULES)
    policy = Policy.create!(evaluation: evaluation)
    result, = Result.claim!(trace: reply_trace, evaluation: evaluation, source: "auto", policy: policy)

    Policy.where(id: policy.id).delete_all

    assert_nil result.reload.policy_id
    assert_equal policy.snapshot, result.policy_snapshot, "what the policy was when it graded is still on the result"
  end

  test "the outcome is derived from the criterion rows" do
    evaluation = support_evaluation(support_agent, [ JUDGED, JUDGED.merge("key" => "polite") ])

    assert_equal "failed", graded(evaluation, [ %w[failed], %w[judge_error judge_call_failed] ]).derive_outcome
    assert_equal "error", graded(evaluation, [ %w[judge_error judge_call_failed], %w[unscorable content_not_captured] ]).derive_outcome
    assert_equal "unscorable", graded(evaluation, [ %w[unscorable content_redacted], %w[passed] ]).derive_outcome
    assert_equal "passed", graded(evaluation, [ %w[passed], %w[not_applicable window_aggregate] ]).derive_outcome
    assert_equal "failed", graded(evaluation, [ %w[not_applicable window_aggregate], %w[failed] ]).derive_outcome

    partial = graded(evaluation, [ %w[passed] ])
    assert_equal 2, partial.evaluation_snapshot["criteria"].size
    assert_equal "error", partial.derive_outcome, "a criterion of the snapshot has no row"

    # Written past the association the result has loaded: the rule reads the
    # rows as they are stored.
    partial.criterion_results.load
    criterion_row(Result.find(partial.id), 1, "passed")
    assert_equal "passed", partial.derive_outcome
  end

  test "a criterion row has a score exactly when it was scored" do
    result = graded(support_evaluation(support_agent, RULES), [])
    row = ->(**attributes) { CriterionResult.new({ result: result, position: 0, criterion_key: "answers", criterion_type: "response_present" }.merge(attributes)) }

    assert row.call(state: "passed", score: 1.0).valid?
    assert row.call(state: "failed", score: 0.0).valid?
    assert row.call(state: "unscorable", reason: "content_not_captured").valid?
    assert row.call(state: "judge_error", reason: "judge_call_failed").valid?
    assert row.call(state: "not_applicable", reason: "window_aggregate").valid?

    unscored = row.call(state: "passed")
    assert_not unscored.valid?
    assert unscored.errors[:score].any?
    assert_not row.call(state: "failed").valid?

    scored = row.call(state: "unscorable", reason: "content_not_captured", score: 0.0)
    assert_not scored.valid?
    assert scored.errors[:score].any?
    assert_not row.call(state: "judge_error", score: 0.5).valid?
    assert_not row.call(state: "not_applicable", score: 1.0).valid?

    unknown = row.call(state: "skipped")
    assert_not unknown.valid?
    assert unknown.errors[:state].any?
  end

  # An evaluation's criterion keys have no length limit; the row's column has.
  test "a criterion row keeps as much of a long key as its column holds" do
    result = graded(support_evaluation(support_agent, RULES), [])
    key = "answers_#{'x' * 150}"
    attributes = { result: result, criterion_type: "response_present", state: "passed", score: 1.0 }

    row = CriterionResult.create!(attributes.merge(position: 0, criterion_key: key))

    assert_equal 128, CriterionResult::KEY_LIMIT
    assert_equal CriterionResult::KEY_LIMIT, CriterionResult.columns_hash["criterion_key"].limit
    assert_equal key.first(128), CriterionResult.find(row.id).criterion_key
    assert_equal "answers", CriterionResult.create!(attributes.merge(position: 1, criterion_key: :answers)).criterion_key

    assert_nil CriterionResult.new(attributes.merge(position: 2, criterion_key: nil)).criterion_key

    # Written past the setter, a longer key is refused before the database
    # is asked, so the answer is the same on one that does not bound it.
    unbounded = CriterionResult.new(attributes.merge(position: 2))
    unbounded[:criterion_key] = key
    assert_not unbounded.valid?
    assert unbounded.errors[:criterion_key].any?
  end

  test "a criterion position is taken once per result" do
    result = graded(support_evaluation(support_agent, RULES), [ %w[passed] ])

    assert_raises(ActiveRecord::RecordNotUnique) { criterion_row(result, 0, "failed") }
  end

  test "a policy's settings are bounded" do
    evaluation = support_evaluation(support_agent, RULES)
    policy = ->(**attributes) { Policy.new(evaluation: evaluation, **attributes) }

    defaults = policy.call
    assert defaults.valid?, defaults.errors.full_messages.inspect
    assert_equal [ "disabled", 0, 0, 1000, "day", nil ],
      [ defaults.state, defaults.grade_fraction, defaults.judge_call_cap, defaults.result_cap, defaults.cap_period, defaults.cost_cap_usd ]
    assert policy.call(grade_fraction: 1, judge_call_cap: 1_000_000, result_cap: 1, cost_cap_usd: 1_000_000, cap_period: "month",
                       state: "paused", agent_action: "reply").valid?, "the bounds themselves are allowed"

    [
      [ :grade_fraction, 1.5 ], [ :grade_fraction, -0.1 ], [ :judge_call_cap, -1 ], [ :judge_call_cap, 1_000_001 ],
      [ :judge_call_cap, 1.5 ], [ :result_cap, 0 ], [ :result_cap, 1_000_001 ], [ :cost_cap_usd, 2_000_000 ], [ :cost_cap_usd, 0 ],
      [ :state, "archived" ], [ :cap_period, "week" ], [ :agent_action, "a" * 256 ]
    ].each do |attribute, value|
      invalid = policy.call(attribute => value)
      assert_not invalid.valid?, "#{attribute} #{value.inspect}"
      assert invalid.errors[attribute].any?, "#{attribute} #{value.inspect}: #{invalid.errors.full_messages.inspect}"
    end
  end

  test "an evaluation has one policy" do
    evaluation = support_evaluation(support_agent, RULES)
    Policy.create!(evaluation: evaluation)

    second = Policy.new(evaluation: evaluation)
    assert_not second.valid?
    assert second.errors[:evaluation_id].any?
    assert_raises(ActiveRecord::RecordNotUnique) { second.save!(validate: false) }
    assert_equal 1, Policy.where(evaluation_id: evaluation.id).count
  end

  test "a policy copies what the trigger matches on" do
    observed = support_agent
    plain = Policy.create!(evaluation: support_evaluation(observed, RULES))
    mirrored = mirrored_support_agent
    judged_evaluation = support_evaluation(mirrored, [ JUDGED, TOOL ])
    judged = Policy.create!(evaluation: judged_evaluation)

    assert_equal [ observed.id, nil, false ], [ plain.agent_id, plain.trace_agent_class, plain.needs_judge ]
    assert_equal [ mirrored.id, "SupportAgent", true ], [ judged.agent_id, judged.trace_agent_class, judged.needs_judge ]
    assert_not plain.match_stale?
    assert_not judged.match_stale?

    mirrored.update!(agent_class_name: "HelpDesk")
    judged_evaluation.update!(criteria: [ TOOL ])
    judged = Policy.find(judged.id)
    assert judged.match_stale?, "the agent's traces now carry another class"
    assert_equal "SupportAgent", judged.trace_agent_class

    judged.save!
    assert_not judged.match_stale?
    assert_equal [ "HelpDeskAgent", false ], Policy.find(judged.id).then { |saved| [ saved.trace_agent_class, saved.needs_judge ] }
  end

  test "a policy names its evaluation's project, when the agent is a project's target" do
    agent = mirrored_support_agent
    policy = Policy.create!(evaluation: support_evaluation(agent, RULES))
    assert_nil policy.project

    project = ActionAgent::Project.create!(name: "Support desk", repository: "acme/support", target_agent: agent)
    assert_equal project, Policy.find(policy.id).project
  end

  test "matching follows the agent's own trace set" do
    reply_agent = support_agent(action: "reply")
    title_agent = support_agent(action: "title")
    reply = reply_trace
    title = reply_trace(action: "title", tools: [])
    billing = reply_trace(agent_class: "BillingAgent", service: "billing-app")
    assert_equal [ reply_agent.id, title_agent.id ], [ reply.agent_id, title.agent_id ]

    # Created after the observed records, which keep receiving the traces.
    mirrored = mirrored_support_agent
    later = reply_trace
    assert_equal reply_agent.id, later.agent_id

    observed_policy = active_policy(support_evaluation(reply_agent, RULES))
    mirrored_policy = active_policy(support_evaluation(mirrored, RULES))
    owns = ->(policy, trace) { policy.agent.telemetry_traces(ActionAgent::TelemetryTrace.all).where(id: trace.id).exists? }

    {
      [ observed_policy, reply ] => true,
      [ observed_policy, later ] => true,
      [ observed_policy, title ] => false,
      [ observed_policy, billing ] => false,
      [ mirrored_policy, reply ] => true,
      [ mirrored_policy, later ] => true,
      [ mirrored_policy, title ] => true,
      [ mirrored_policy, billing ] => false
    }.each do |(policy, trace), expected|
      label = "#{policy.agent.name} and a #{trace.agent_class}.#{trace.agent_action} trace"
      assert_equal expected, Policy.matching(trace).include?(policy), label
      assert_equal owns.call(policy, trace), Policy.matching(trace).include?(policy), "#{label}: the agent's own trace set agrees"
    end

    %w[paused disabled].each do |state|
      observed_policy.update_columns(state: state)
      mirrored_policy.update_columns(state: state)
      assert_empty Policy.matching(reply), "a #{state} policy matches nothing"
    end
  end

  test "the sample is a stable fraction" do
    evaluation = support_evaluation(support_agent, RULES)
    policy = Policy.create!(evaluation: evaluation)
    stored = ->(range) { range.map { |id| StoredTrace.new(id) } }

    policy.grade_fraction = 0
    assert stored.call(1..500).none? { |trace| policy.samples?(trace) }
    policy.grade_fraction = 1
    assert stored.call(1..500).all? { |trace| policy.samples?(trace) }

    policy.grade_fraction = 0.25
    sampled = stored.call(1..2000).count { |trace| policy.samples?(trace) }
    assert_includes 400..600, sampled

    one = StoredTrace.new(1234)
    assert_equal 1, Array.new(10) { policy.samples?(one) }.uniq.size

    other = Policy.create!(evaluation: support_evaluation(support_agent, RULES), grade_fraction: 0.25)
    answers = ->(sampler) { stored.call(1..200).map { |trace| sampler.samples?(trace) } }
    assert_not_equal answers.call(policy), answers.call(other), "two policies do not grade the same traces"
  end

  test "a policy covers the traces of its action that it samples" do
    agent = mirrored_support_agent
    reply = reply_trace
    title = reply_trace(action: "title", tools: [])
    policy = Policy.create!(evaluation: support_evaluation(agent, RULES), agent_action: "reply", grade_fraction: 1)

    assert policy.covers?(reply)
    assert_not policy.covers?(title)

    policy.agent_action = nil
    assert policy.covers?(title), "no action named means every action"

    policy.grade_fraction = 0
    assert_not policy.covers?(reply), "a trace outside the sample is not covered"
  end

  test "a result can be retried while the judge may still change it" do
    evaluation = support_evaluation(support_agent, [ JUDGED, TOOL ])
    complete = { status: "complete", outcome: "error", completed_at: Time.current, judge_calls: 3 }

    assert graded(evaluation, [ %w[judge_error judge_call_failed], %w[passed] ], **complete).retryable?
    assert graded(evaluation, [ %w[unscorable judge_unavailable], %w[passed] ], **complete).retryable?
    assert graded(evaluation, [ %w[unscorable quota_denied], %w[passed] ], **complete).retryable?
    assert_not graded(evaluation, [ %w[unscorable budget_exhausted], %w[passed] ], **complete).retryable?
    assert_not graded(evaluation, [ %w[judge_error judge_call_failed], %w[passed] ], **complete, judge_calls: 12).retryable?,
      "a result stops at its lifetime limit of judge calls"
    assert graded(evaluation, [ %w[judge_error judge_call_failed], %w[passed] ], **complete, judge_calls: 11).retryable?
    assert_not graded(evaluation, [ %w[passed], %w[passed] ], **complete, outcome: "passed").retryable?
  end

  test "a result nobody is grading can be retried, and one a job holds cannot" do
    evaluation = support_evaluation(support_agent, RULES)
    held = { status: "running", lease_token: SecureRandom.uuid, attempts: 1 }

    expired = graded(evaluation, [], **held, lease_expires_at: 1.minute.ago)
    live = graded(evaluation, [], **held, lease_expires_at: 4.minutes.from_now)
    never_started = graded(evaluation, [])

    assert_not expired.lease_live?
    assert expired.retryable?
    assert live.lease_live?
    assert_not live.retryable?
    assert_not live.lease_live?(5.minutes.from_now), "the lease is read against the time given"
    assert_equal [ "pending", false, true ], [ never_started.status, never_started.lease_live?, never_started.retryable? ]
  end

  test "a manual result can be retried once its trace has changed" do
    evaluation = support_evaluation(support_agent, RULES)
    # Read back, as a grade reads it: a fingerprint is of the spans the
    # database returns, which need not list an object's keys in the order
    # the record that wrote them did.
    trace = ActionAgent::TelemetryTrace.find(reply_trace.id)
    clean = { status: "complete", outcome: "passed", completed_at: Time.current, trace_fingerprint: Grading.fingerprint(trace) }
    manual, = Result.claim!(trace: trace, evaluation: evaluation, source: "manual")
    automatic, = Result.claim!(trace: trace, evaluation: evaluation, source: "auto")
    [ manual, automatic ].each { |result| result.update_columns(clean) }

    assert_match(/\A[0-9a-f]{64}\z/, Grading.fingerprint(trace))
    assert_equal Grading.fingerprint(trace), Grading.fingerprint(ActionAgent::TelemetryTrace.find(trace.id)), "two reads of one trace"
    assert_not manual.trace_changed?(trace)
    assert_not manual.retryable?(trace: trace)

    # A resumed run adds a later segment to the trace it paused in.
    trace.append_segment!([ { "span_id" => SecureRandom.hex(8), "parent_span_id" => nil, "name" => "SupportAgent.reply", "type" => "root",
                              "status" => "OK", "duration_ms" => 120.0, "attributes" => { "agent.class" => "SupportAgent", "agent.action" => "reply" } } ])
    trace = ActionAgent::TelemetryTrace.find(trace.id)

    assert manual.trace_changed?(trace)
    assert manual.retryable?(trace: trace)
    assert_not manual.retryable?, "without the trace there is nothing to compare"
    assert_not automatic.retryable?(trace: trace), "an automatic result grades the trace as it arrived"

    manual.update_columns(trace_fingerprint: nil)
    assert_not manual.trace_changed?(trace), "a result that never read its trace has nothing to compare"
  end

  test "grading is available when the three tables exist" do
    assert Grading.available?

    Result.table_name = "trace_evaluation_results_not_migrated"
    assert_not Grading.available?
  ensure
    Result.reset_table_name
    Result.reset_column_information
  end
end
