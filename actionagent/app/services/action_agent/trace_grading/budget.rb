# frozen_string_literal: true

module ActionAgent
  module TraceGrading
    # What a policy may still spend in its current period, and the
    # statements that spend it.
    #
    # The counters live on the policy row and only ever change through one
    # conditional UPDATE each, so two workers can never both take the last
    # judge call or the last result of a period: the cap is in the WHERE.
    # A period is the UTC day or month (the policy's cap_period) by the
    # application server's clock; the first reservation of a new period puts
    # the counters back to zero.
    module Budget
      # The counters that start again with each period.
      COUNTERS = %w[period_judge_calls period_unpriced_calls period_cost_usd period_results].freeze

      # The one judge call may be reserved: the period has calls left, and
      # when a cost cap is set, the recorded cost is under it and no call
      # went unpriced (the cost is then unknown, so the cap could not hold).
      CALL_ROOM = "period_judge_calls < judge_call_cap AND " \
                  "(cost_cap_usd IS NULL OR (period_cost_usd < cost_cap_usd AND period_unpriced_calls = 0))"
      RESULT_ROOM = "period_results < result_cap"

      class << self
        # The start of the period +now+ falls in: UTC midnight, or the first
        # of the month at UTC midnight.
        #
        # @return [Time]
        def period_start(policy, now = Time.current)
          utc = now.utc
          policy.cap_period == "month" ? utc.beginning_of_month : utc.beginning_of_day
        end

        # Which cap the loaded row shows reached, or nil. Reads the row as
        # loaded and makes no query; a row whose counters belong to an
        # earlier period has reached nothing.
        #
        #   results       the period's results reached result_cap
        #   judge_calls   the period's judge calls reached judge_call_cap
        #   cost          the period's recorded judge cost reached cost_cap_usd
        #   cost_unknown  a cost cap is set and a call went unpriced
        #
        # The last three apply only to a policy whose evaluation asks the
        # judge (needs_judge).
        #
        # A policy that asks the judge with a judge call cap of 0 has reached
        # nothing: it may not ask the judge at all, in this period or the
        # next (judge_call_cap_zero), and the automatic job pauses it with
        # that reason. Naming a cap here would keep the trigger from
        # enqueuing that job and promise grading when the period resets.
        #
        # @return [String, nil]
        def exhausted(policy, now = Time.current)
          return nil if policy.period_started_at.nil? || policy.period_started_at < period_start(policy, now)
          return nil if policy.needs_judge && policy.judge_call_cap.zero?
          return "results" if policy.period_results >= policy.result_cap
          return nil unless policy.needs_judge
          return "judge_calls" if policy.period_judge_calls >= policy.judge_call_cap
          return nil if policy.cost_cap_usd.nil?
          return "cost" if policy.period_cost_usd >= policy.cost_cap_usd

          "cost_unknown" if policy.period_unpriced_calls.positive?
        end

        # Takes one result of the period, before a result is created.
        #
        # @return [Symbol] :reserved, :exhausted, :paused or :disabled
        def reserve_result(policy, now = Time.current)
          reserve(policy, "period_results", RESULT_ROOM, now)
        end

        # Takes one judge call of the period, before the call is made. The
        # call stays counted whether or not it succeeds.
        #
        # @return [Symbol] :reserved, :exhausted, :paused or :disabled
        def reserve_call(policy, now = Time.current)
          reserve(policy, "period_judge_calls", CALL_ROOM, now)
        end

        # Records what a reserved call cost: +cost+ added to the period's
        # cost, or one more unpriced call when +cost+ is nil.
        #
        # The counters are changed whenever they belong to +period+ or a later
        # one. A reservation counts on whatever period the row holds, which can
        # already be the next one when another server's clock rolled it first,
        # and the counters may roll on while the call is out; either way the
        # spend is recorded on the period the row holds now rather than lost.
        # The sum is kept at the column's six decimal places, so the cap
        # compared in CALL_ROOM is the cost the row reads back.
        #
        # @param period [Time] the period_start worked out when the call was
        #   reserved; the cost is recorded when the row's period is this one
        #   or a later one
        # @param cost [Numeric, nil] USD
        def settle(policy, period:, cost:)
          scope = TraceEvaluationPolicy.where(id: policy.id).where("period_started_at >= ?", period)
          if cost.nil?
            scope.update_all("period_unpriced_calls = period_unpriced_calls + 1")
          else
            scope.update_all([ "period_cost_usd = ROUND(period_cost_usd + ?, 6)", cost.to_d ])
          end
        end

        private

        # Two statements: start a new period when the stored one is over,
        # then take one of +counter+ if the policy is active and +room+
        # holds. A row that no longer exists answers :disabled.
        def reserve(policy, counter, room, now)
          start = period_start(policy, now)
          scope = TraceEvaluationPolicy.where(id: policy.id)
          scope.where("period_started_at IS NULL OR period_started_at < ?", start)
            .update_all(COUNTERS.index_with(0).merge("period_started_at" => start))

          changed = scope.where(state: "active").where(room).update_all("#{counter} = #{counter} + 1")
          return :reserved if changed == 1

          state = scope.pick(:state)
          return :disabled if state.nil?

          state == "active" ? :exhausted : state.to_sym
        end
      end
    end
  end
end
