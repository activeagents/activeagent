# frozen_string_literal: true

require "test_helper"
require_relative "support/trace_evaluation_helpers"

# What a trace grading policy may still spend in a period, and how it is
# spent. Each reservation is one conditional statement on the policy row,
# so the cap holds however many copies of the row are in memory, and the
# counters start again at the first reservation of a new UTC day or month.
class TraceGradingBudgetTest < ActiveSupport::TestCase
  include TraceEvaluationHelpers

  Budget = ActionAgent::TraceGrading::Budget
  Policy = ActionAgent::TraceEvaluationPolicy

  CORRECT = { "key" => "correct", "type" => "llm_judge", "config" => { "prompt" => "Is the answer correct?" } }.freeze
  ANSWERS = { "key" => "answers", "type" => "response_present" }.freeze

  setup do
    ActionAgent::TelemetryTrace.delete_all
    ActionAgent::Evaluation.delete_all
    ActionAgent::Agent.delete_all
  end

  def policy(criteria: [ CORRECT ], state: "active", **attributes)
    evaluation = support_evaluation(support_agent, criteria)
    Policy.create!(evaluation: evaluation, judge_call_cap: 10, **attributes).tap do |created|
      created.update_columns(state: state)
    end
  end

  def counters(policy)
    policy.reload.slice(*Budget::COUNTERS).transform_values(&:to_f)
  end

  test "the cap holds" do
    capped = policy(judge_call_cap: 2)

    assert_equal %i[reserved reserved exhausted], 3.times.map { Budget.reserve_call(capped) }
    assert_equal 2, capped.reload.period_judge_calls
  end

  test "two copies of the row in memory cannot both take the last call" do
    capped = policy(judge_call_cap: 1)
    first = Policy.find(capped.id)
    second = Policy.find(capped.id)

    assert_equal :reserved, Budget.reserve_call(first)
    assert_equal 0, second.period_judge_calls, "the second copy still holds the counters it was loaded with"
    assert_equal :exhausted, Budget.reserve_call(second)
    assert_equal 1, capped.reload.period_judge_calls
  end

  test "a cost cap stops reservations once the recorded cost reaches it" do
    capped = policy(cost_cap_usd: 0.01)
    assert_equal :reserved, Budget.reserve_call(capped)
    Budget.settle(capped, period: capped.reload.period_started_at, cost: 0.02)

    assert_in_delta 0.02, capped.reload.period_cost_usd.to_f, 0.000001
    assert_equal :exhausted, Budget.reserve_call(capped)
    assert_equal "cost", Budget.exhausted(capped.reload)

    uncapped = policy
    assert_equal :reserved, Budget.reserve_call(uncapped)
    Budget.settle(uncapped, period: uncapped.reload.period_started_at, cost: 0.02)
    assert_equal :reserved, Budget.reserve_call(uncapped)
  end

  test "costs that add up to the cost cap close it" do
    capped = policy(judge_call_cap: 100, cost_cap_usd: "1.00")

    10.times do
      assert_equal :reserved, Budget.reserve_call(capped)
      Budget.settle(capped, period: capped.reload.period_started_at, cost: BigDecimal("0.10"))
    end

    assert_equal "cost", Budget.exhausted(capped.reload)
    assert_equal :exhausted, Budget.reserve_call(capped), "no call is reserved once the recorded cost reaches the cap"
    assert_equal 10, capped.reload.period_judge_calls
  end

  test "an unpriced call closes a cost cap" do
    capped = policy(cost_cap_usd: 5)
    assert_equal :reserved, Budget.reserve_call(capped)
    Budget.settle(capped, period: capped.reload.period_started_at, cost: nil)

    assert_equal 1, capped.reload.period_unpriced_calls
    assert_equal 0, capped.period_cost_usd.to_f
    assert_equal :exhausted, Budget.reserve_call(capped)
    assert_equal "cost_unknown", Budget.exhausted(capped.reload)

    uncapped = policy
    assert_equal :reserved, Budget.reserve_call(uncapped)
    Budget.settle(uncapped, period: uncapped.reload.period_started_at, cost: nil)
    assert_equal :reserved, Budget.reserve_call(uncapped)
    assert_nil Budget.exhausted(uncapped.reload)
  end

  test "the result cap holds" do
    capped = policy(criteria: [ ANSWERS ], result_cap: 2, judge_call_cap: 0)

    assert_equal %i[reserved reserved exhausted], 3.times.map { Budget.reserve_result(capped) }
    assert_equal 2, capped.reload.period_results
  end

  test "a paused or disabled policy reserves nothing and keeps its counters" do
    { "paused" => :paused, "disabled" => :disabled }.each do |state, answer|
      stopped = policy(state: state)
      before = counters(stopped)

      assert_equal answer, Budget.reserve_call(stopped), state
      assert_equal answer, Budget.reserve_result(stopped), state
      assert_equal before, counters(stopped), state
    end
  end

  test "a policy row that no longer exists answers disabled" do
    gone = policy
    Policy.where(id: gone.id).delete_all

    assert_equal :disabled, Budget.reserve_call(gone)
    assert_equal :disabled, Budget.reserve_result(gone)
  end

  test "the first reservation of a new day starts the counters again" do
    travel_to Time.utc(2026, 3, 10, 15, 30) do
      daily = policy
      daily.update_columns(period_started_at: Time.utc(2026, 3, 9), period_judge_calls: 4, period_unpriced_calls: 2,
                           period_cost_usd: 0.5, period_results: 3)

      assert_equal :reserved, Budget.reserve_call(daily)
      daily.reload
      assert_equal 1, daily.period_judge_calls
      assert_equal [ 0, 0.0, 0 ], [ daily.period_unpriced_calls, daily.period_cost_usd.to_f, daily.period_results ]
      assert_equal Time.utc(2026, 3, 10), daily.period_started_at

      Budget.settle(daily, period: Time.utc(2026, 3, 9), cost: 0.25)
      Budget.settle(daily, period: Time.utc(2026, 3, 9), cost: nil)
      assert_equal [ 0.25, 1 ], [ daily.reload.period_cost_usd.to_f, daily.period_unpriced_calls ],
                   "a call reserved yesterday that settles today is counted today rather than lost"

      assert_equal :reserved, Budget.reserve_result(daily)
      assert_equal [ 1, 1 ], [ daily.reload.period_judge_calls, daily.period_results ], "within the period nothing is reset"
    end
  end

  test "a call reserved by a clock still in yesterday is settled on the day it was counted in" do
    capped = policy(cost_cap_usd: 5)
    capped.update_columns(period_started_at: Time.utc(2026, 12, 10))
    ahead = Time.utc(2026, 12, 11, 0, 0, 0.1)
    behind = Time.utc(2026, 12, 10, 23, 59, 59.9)

    assert_equal :reserved, Budget.reserve_call(capped, ahead)
    assert_equal :reserved, Budget.reserve_call(capped, behind)
    assert_equal [ Time.utc(2026, 12, 11), 2 ], [ capped.reload.period_started_at, capped.period_judge_calls ]

    Budget.settle(capped, period: Budget.period_start(capped, behind), cost: nil)
    assert_equal 1, capped.reload.period_unpriced_calls, "the call counted on Dec 11 is settled there"
    assert_equal :exhausted, Budget.reserve_call(capped, ahead)

    priced = policy
    priced.update_columns(period_started_at: Time.utc(2026, 12, 10))
    assert_equal :reserved, Budget.reserve_call(priced, ahead)
    assert_equal :reserved, Budget.reserve_call(priced, behind)
    Budget.settle(priced, period: Budget.period_start(priced, behind), cost: 0.25)
    assert_in_delta 0.25, priced.reload.period_cost_usd.to_f, 0.000001
  end

  test "the first reservation of a new month starts the counters again" do
    travel_to Time.utc(2026, 4, 1, 0, 5) do
      monthly = policy(cap_period: "month")
      monthly.update_columns(period_started_at: Time.utc(2026, 3, 1), period_judge_calls: 9, period_unpriced_calls: 1,
                             period_cost_usd: 1.25, period_results: 7)

      assert_equal :reserved, Budget.reserve_call(monthly)
      monthly.reload
      assert_equal [ 1, 0, 0.0, 0 ], [ monthly.period_judge_calls, monthly.period_unpriced_calls, monthly.period_cost_usd.to_f,
                                        monthly.period_results ]
      assert_equal Time.utc(2026, 4, 1), monthly.period_started_at
    end

    travel_to Time.utc(2026, 4, 30, 23, 55) do
      monthly = Policy.last
      assert_equal :reserved, Budget.reserve_call(monthly)
      assert_equal 2, monthly.reload.period_judge_calls, "later in the same month nothing is reset"
    end
  end

  test "which cap the loaded row shows reached" do
    travel_to Time.utc(2026, 3, 10, 12) do
      today = Time.utc(2026, 3, 10)
      judged = policy(judge_call_cap: 3, result_cap: 5)
      judged.update_columns(period_started_at: today)
      assert_nil Budget.exhausted(judged)

      judged.update_columns(period_results: 5)
      assert_equal "results", Budget.exhausted(judged)

      judged.update_columns(period_results: 1, period_judge_calls: 3)
      assert_equal "judge_calls", Budget.exhausted(judged)

      judged.update_columns(period_started_at: Time.utc(2026, 3, 9))
      assert_nil Budget.exhausted(judged), "counters of an earlier period have reached nothing"

      rules = policy(criteria: [ ANSWERS ], judge_call_cap: 0)
      rules.update_columns(period_started_at: today, period_judge_calls: 0)
      assert_not rules.needs_judge
      assert_nil Budget.exhausted(rules), "a policy that never asks the judge ignores the judge caps"
    end
  end

  test "a judge call cap of 0 on a policy that asks the judge is no cap reached" do
    travel_to Time.utc(2026, 3, 10, 12) do
      zero = policy(judge_call_cap: 0, cost_cap_usd: 0.01, result_cap: 5)
      zero.update_columns(period_started_at: Time.utc(2026, 3, 10), period_results: 1, period_cost_usd: 0.01)
      assert zero.needs_judge
      assert_nil Budget.exhausted(zero), "the judge may not be asked at all, and the automatic job pauses the policy for it"

      zero.update_columns(period_results: 5)
      assert_nil Budget.exhausted(zero), "nor is the result cap named, since a new period would not grade either"

      # No cost cap and nothing counted, so only the judge call cap refuses.
      uncapped = policy(judge_call_cap: 0, result_cap: 5)
      assert_equal :exhausted, Budget.reserve_call(uncapped), "no judge call is ever reserved"
      assert_equal 0, uncapped.reload.period_judge_calls
    end
  end

  test "a period starts at UTC midnight, or on the first of the month" do
    now = Time.utc(2026, 7, 19, 22, 47, 13).in_time_zone("Pacific/Auckland")

    assert_equal Time.utc(2026, 7, 19), Budget.period_start(Policy.new(cap_period: "day"), now)
    assert_equal Time.utc(2026, 7, 1), Budget.period_start(Policy.new(cap_period: "month"), now)
  end
end
