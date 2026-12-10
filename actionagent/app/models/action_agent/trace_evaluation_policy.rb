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

    private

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
