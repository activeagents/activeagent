# frozen_string_literal: true

require "zlib"

module ActionAgent
  # An evaluation's standing order to grade its agent's incoming traces: one
  # per evaluation, naming the fraction of traces to grade, optionally the one
  # action to grade, and what a period (a UTC day or month) may spend.
  #
  #   judge_call_cap  the most judge calls in a period
  #   cost_cap_usd    the most recorded judge cost in a period, when set
  #   result_cap      the most results created in a period, judge or no judge
  #
  # The period_* columns count against those caps and start again with each
  # period. Only automatic grading is counted; a grade an operator asks for
  # is not.
  #
  # A policy is created disabled, and only an active one grades. TRANSITIONS
  # lists the moves between states.
  #
  # The row also keeps what a stored trace is matched on (.matching): the
  # evaluation's agent, and the class that agent's traces carry. Both are
  # copied from the evaluation on every save.
  class TraceEvaluationPolicy < ApplicationRecord
    STATES = %w[disabled active paused].freeze
    # The moves between states: from => the states it may move to.
    TRANSITIONS = { "disabled" => %w[active], "active" => %w[paused disabled], "paused" => %w[active disabled] }.freeze
    PERIODS = %w[day month].freeze
    # The upper bound of each cap.
    MAX_CAP = 1_000_000
    # A trace is sampled by where its hash falls among this many buckets.
    SAMPLE_BUCKETS = 100_000
    # What a result keeps of the policy that created it (#snapshot).
    SNAPSHOT_ATTRIBUTES = %w[grade_fraction judge_call_cap cost_cap_usd result_cap cap_period agent_action].freeze
    # What #update_settings! changes.
    SETTINGS = SNAPSHOT_ATTRIBUTES

    # Why a change of state or settings was refused. #code names the reason:
    # invalid_transition, cap_period_in_use, or one of the activation
    # refusals (#activation_refusal). #detail adds what the code alone does
    # not say, such as which compatibility check failed, or nil.
    class Refused < StandardError
      attr_reader :code, :detail

      def initialize(code, detail = nil)
        @code = code.to_s
        @detail = detail
        super(@code)
      end
    end

    belongs_to :evaluation
    belongs_to :agent

    before_validation :copy_from_evaluation

    validates :state, inclusion: { in: STATES }
    validates :cap_period, inclusion: { in: PERIODS }
    validates :grade_fraction, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1 }
    validates :judge_call_cap, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: MAX_CAP }
    validates :result_cap, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: MAX_CAP }
    validates :cost_cap_usd, numericality: { greater_than: 0, less_than_or_equal_to: MAX_CAP }, allow_nil: true
    validates :evaluation_id, uniqueness: true
    validates :agent_action, length: { maximum: 255 }

    # The active policies whose agent +trace+ belongs to, by the rule
    # Agent#telemetry_traces reads an agent's traces with: an agent observed
    # from telemetry owns the traces attributed to it, and any other agent
    # every trace reported under its class, whichever record the trace was
    # attributed to.
    #
    # @param trace [TelemetryTrace] a stored trace, already attributed
    # @return [ActiveRecord::Relation]
    def self.matching(trace)
      where(state: "active").where(
        "(#{quoted_table_name}.trace_agent_class IS NULL AND #{quoted_table_name}.agent_id = :agent_id) " \
        "OR #{quoted_table_name}.trace_agent_class = :agent_class",
        agent_id: trace.agent_id, agent_class: trace.agent_class
      )
    end

    # Whether this policy grades +trace+: its action is the one the policy
    # names, when it names one, and the trace is in the sample.
    def covers?(trace)
      return false if agent_action.present? && trace.agent_action.to_s != agent_action

      samples?(trace)
    end

    # Whether +trace+ falls in the graded fraction. Decided from the policy's
    # and the trace's record ids alone, so the same trace always gets the
    # same answer, and two policies sample different traces.
    def samples?(trace)
      Zlib.crc32("#{id}:#{trace.id}") % SAMPLE_BUCKETS < (grade_fraction.to_d * SAMPLE_BUCKETS).round
    end

    # Whether the class stored for matching is no longer the one the agent's
    # traces carry: its class name or its status changed since the last save.
    def match_stale?
      trace_agent_class != agent_trace_class
    end

    # Copies what a trace is matched on (the agent and the class its traces
    # carry) and whether the evaluation asks the judge from the evaluation
    # again, and writes the columns that changed, and nothing else.
    #
    # @return [Boolean] whether anything changed
    def refresh_match!
      copy_from_evaluation
      changed = changes_to_save.slice("agent_id", "trace_agent_class", "needs_judge").transform_values(&:last)
      return false if changed.empty?

      update_columns(changed)
      true
    end

    # The settings a result created under this policy keeps, as they are now.
    #
    # @return [Hash] JSON-safe; the decimals are strings
    def snapshot
      SNAPSHOT_ATTRIBUTES.index_with { |name| self[name] }.as_json
    end

    # The project whose target agent the evaluation belongs to, or nil.
    #
    # @return [Project, nil]
    def project
      Project.for_evaluation(evaluation)
    end

    # Whether anyone who can reach the dashboard's mount can post traces: a
    # single-tenant install with no ActionAgent.ingest_api_key. Each trace
    # posted there could then make an active policy spend.
    def self.open_ingest?
      !ActionAgent.multi_tenant? && ActionAgent.ingest_api_key.blank?
    end

    # Whether background jobs run inline, inside the request that enqueues
    # them, so grading would run inside trace ingest.
    def self.inline_queue?
      TraceEvaluationJob.queue_adapter_name.to_s == "inline"
    end

    # Why moving to active now would be refused, or nil. The first that
    # applies of:
    #
    #   incompatible             the evaluation cannot grade traces
    #                            (Compatibility.refusal)
    #   agent_class_mismatch     the agent's traces are looked up under
    #                            another class name than the one its
    #                            application reports, so none can match
    #   judge_unavailable        the evaluation asks the judge, and the
    #                            judge cannot be asked
    #   judge_call_cap_zero      the evaluation asks the judge, and the
    #                            judge call cap is 0
    #   judge_on_host_credentials
    #                            a multi-tenant install, the evaluation asks
    #                            the judge, the judge would run on the host's
    #                            own credentials, and the host did not allow
    #                            that (ActionAgent.trace_grading_on_host_credentials)
    #   cost_cap_unpriced        the evaluation asks the judge, a cost cap is
    #                            set, and the judge's model has no known price
    #   acknowledgement_required the evaluation asks the judge, and nobody
    #                            acknowledged, now (+acknowledged+) or
    #                            before, that sampled answers are sent to the
    #                            judge's provider
    #   open_ingest_acknowledgement_required
    #                            the ingest endpoint is open (.open_ingest?),
    #                            and nobody acknowledged that, now
    #                            (+open_ingest_acknowledged+) or before
    #   inline_queue_adapter     jobs run inline (.inline_queue?)
    #
    # @param judge [Hash, nil] TraceGrader.judge_status of the evaluation,
    #   when the caller already has it
    # @return [String, nil]
    def activation_refusal(acknowledged:, open_ingest_acknowledged:, judge: nil)
      activation_refusal_with_detail(acknowledged: acknowledged, open_ingest_acknowledged: open_ingest_acknowledged, judge: judge)&.first
    end

    # Why the judge may not be asked for this policy now, or nil: the
    # judge's part of #activation_refusal (judge_unavailable,
    # judge_call_cap_zero, judge_on_host_credentials, cost_cap_unpriced or
    # acknowledgement_required), with no acknowledgement given now. Nil
    # when the evaluation does not ask the judge.
    #
    # An active policy is held to these whenever its judge is about to be
    # asked, not only when it is enabled: meanwhile the evaluation may have
    # taken a judge criterion, its judge may have been pinned to another
    # model, the owner's provider key may have been removed, or the host
    # may have withdrawn its permission.
    #
    # @param judge [Hash, nil] TraceGrader.judge_status of the evaluation,
    #   when the caller already has it
    # @return [String, nil]
    def judge_refusal(judge: nil)
      judge_refusal_with_detail(judge, acknowledged: false)&.first
    end

    # Moves the policy to state +to+ and saves it. A move to active is
    # checked first (#activation_refusal). A first activation, or one after
    # the policy was disabled, starts a new activation (activated_at); a
    # move to disabled ends it (deactivated_at). Resuming from paused keeps
    # the activation. Every move clears pause_reason.
    #
    # @param acknowledged [Boolean] the operator acknowledged that sampled
    #   answers are sent to the judge's provider; kept once given
    # @param open_ingest_acknowledged [Boolean] the operator acknowledged
    #   that the ingest endpoint is open; kept once given
    # @param by [Object, nil] the user making the change
    # @return [self]
    # @raise [Refused] invalid_transition, or an activation refusal
    # @raise [ActiveRecord::RecordInvalid] +to+ is not a state
    def transition!(to, acknowledged: false, open_ingest_acknowledged: false, by: nil)
      to = to.to_s
      unless STATES.include?(to)
        errors.add(:state, :inclusion, value: to)
        raise ActiveRecord::RecordInvalid, self
      end
      raise Refused.new("invalid_transition", "#{state} to #{to}") unless TRANSITIONS.fetch(state, []).include?(to)

      now = Time.current
      if to == "active"
        refusal = activation_refusal_with_detail(acknowledged: acknowledged, open_ingest_acknowledged: open_ingest_acknowledged)
        raise Refused.new(*refusal) if refusal

        self.provider_ack_at ||= now if acknowledged
        self.open_ingest_ack_at ||= now if open_ingest_acknowledged
        if state == "disabled"
          self.activated_at = now
          self.deactivated_at = nil
        end
      end
      self.deactivated_at = now if to == "disabled"
      self.state = to
      self.pause_reason = nil
      self.updated_by_id = by.id if by
      save!
      self
    end

    # Pauses an active policy because it can no longer grade, keeping why
    # (+reason+: evaluation_incompatible, or a #judge_refusal code). One
    # conditional statement, so a policy an operator moved meanwhile is
    # left as they left it.
    #
    # @return [Boolean] whether the policy was active and is now paused
    def pause_for!(reason)
      now = Time.current
      changed = self.class.where(id: id, state: "active").update_all(state: "paused", pause_reason: reason.to_s, updated_at: now)
      return false unless changed == 1

      self.state = "paused"
      self.pause_reason = reason.to_s
      self.updated_at = now
      clear_attribute_changes(%w[state pause_reason updated_at])
      true
    end

    # Changes the settings named in +attributes+ (SETTINGS; any other key
    # is ignored) and saves. A blank agent_action means every action, and a
    # blank cost_cap_usd no cost cap.
    #
    # The counters belong to one kind of period, so cap_period changes only
    # while the current period has counted nothing; it then starts the new
    # kind of period now, with every counter at zero. Otherwise, switching
    # between day and month could start a fresh period whenever the cap
    # was reached.
    #
    # @param by [Object, nil] the user making the change
    # @return [self]
    # @raise [Refused] cap_period_in_use
    # @raise [ActiveRecord::RecordInvalid] a value out of range
    def update_settings!(attributes, by: nil)
      given = attributes.to_h.stringify_keys.slice(*SETTINGS)
      change_period(given.delete("cap_period").to_s) if given.key?("cap_period")
      given.each do |name, value|
        self[name] = %w[agent_action cost_cap_usd].include?(name) && value.blank? ? nil : value
      end
      self.updated_by_id = by.id if by
      save!
      self
    end

    private

    def activation_refusal_with_detail(acknowledged:, open_ingest_acknowledged:, judge: nil)
      compatibility = TraceGrading::Compatibility.refusal(evaluation)
      return [ "incompatible", compatibility ] if compatibility
      return [ "agent_class_mismatch", evaluation.agent.agent_class_name ] if agent_class_mismatch?

      refusal = judge_refusal_with_detail(judge, acknowledged: acknowledged)
      return refusal if refusal
      return [ "open_ingest_acknowledgement_required", nil ] if self.class.open_ingest? && open_ingest_ack_at.nil? && !open_ingest_acknowledged
      return [ "inline_queue_adapter", nil ] if self.class.inline_queue?

      nil
    end

    def judge_refusal_with_detail(judge, acknowledged:)
      return nil unless evaluation.llm_criteria.any?

      judge ||= TraceGrader.judge_status(evaluation)
      return [ "judge_unavailable", judge[:reason] ] unless judge[:ready]
      return [ "judge_call_cap_zero", nil ] if judge_call_cap.to_i.zero?
      return [ "judge_on_host_credentials", nil ] if host_credentials_refused?(judge)
      return [ "cost_cap_unpriced", judge[:model] ] if cost_cap_usd.present? && !judge[:priced]
      return [ "acknowledgement_required", nil ] if provider_ack_at.nil? && !acknowledged

      nil
    end

    # An agent mirrored into the dashboard under a class name that does not
    # end in "Agent": its application reports that name as it is, while the
    # agent's traces are looked up under the name with "Agent" appended.
    def agent_class_mismatch?
      owner = evaluation.agent
      owner.present? && !owner.observed? && owner.agent_class_name.present? &&
        owner.agent_class_name != owner.telemetry_agent_class
    end

    def host_credentials_refused?(judge)
      ActionAgent.multi_tenant? && judge[:credentials] == "host" && ActionAgent.trace_grading_on_host_credentials != true
    end

    def change_period(period)
      return if period == cap_period
      raise Refused, "cap_period_in_use" if PERIODS.include?(period) && period_in_use?

      self.cap_period = period
      return unless PERIODS.include?(period)

      self.period_started_at = TraceGrading::Budget.period_start(self)
      TraceGrading::Budget::COUNTERS.each { |counter| self[counter] = 0 }
    end

    # Whether the period the counters belong to is the current one and has
    # counted a judge call or a result. Counters of a period that is over
    # are put back to zero by the next reservation anyway.
    def period_in_use?
      return false if period_started_at.nil? || period_started_at < TraceGrading::Budget.period_start(self)

      period_judge_calls.positive? || period_results.positive?
    end

    def copy_from_evaluation
      return if evaluation.nil?

      self.agent = evaluation.agent
      self.trace_agent_class = agent_trace_class
      self.needs_judge = evaluation.llm_criteria.any?
    end

    # The class the agent's traces are matched on; nil for an observed agent,
    # whose traces are matched by the id they were attributed to.
    def agent_trace_class
      agent.nil? || agent.observed? ? nil : agent.telemetry_agent_class
    end
  end
end
