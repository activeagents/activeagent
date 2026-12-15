# frozen_string_literal: true

module ActionAgent
  # What one criterion of an evaluation came to on one graded trace, in one
  # of STATES:
  #
  #   passed, failed   scored; the score is at or above the pass bar, or below
  #   unscorable       the trace does not hold what the criterion needs, or
  #                    the judge could not be asked
  #   judge_error      the judge was asked and the call failed, or its reply
  #                    held no usable score
  #   not_applicable   the criterion does not apply to a single trace
  #
  # Only a scored row has a score; the other three states carry a `reason`
  # code instead, and never a number standing in for one. `position` is the
  # criterion's index in the result's snapshot of the evaluation, since
  # criterion keys need not be unique. `detail` is one sentence for a person
  # and `evidence` what the state rests on.
  class TraceEvaluationCriterionResult < ApplicationRecord
    STATES = %w[passed failed unscorable judge_error not_applicable].freeze
    SCORED_STATES = %w[passed failed].freeze
    # How much of a criterion's key a row keeps (#criterion_key=).
    KEY_LIMIT = 128

    belongs_to :result, class_name: "ActionAgent::TraceEvaluationResult", foreign_key: :trace_evaluation_result_id,
      inverse_of: :criterion_results

    validates :state, inclusion: { in: STATES }
    validates :criterion_key, length: { maximum: KEY_LIMIT }
    validate :score_goes_with_a_scored_state

    # An evaluation's criterion keys have no length limit of their own, so a
    # longer one is kept cut to the column's, the same on every database:
    # one that enforces the limit would otherwise refuse the row. The row is
    # identified by its `position`; the key is what a report groups by.
    def criterion_key=(value)
      super(value.nil? ? nil : value.to_s.first(KEY_LIMIT))
    end

    private

    def score_goes_with_a_scored_state
      if SCORED_STATES.include?(state)
        errors.add(:score, "is required when the criterion was scored") if score.nil?
      elsif !score.nil?
        errors.add(:score, "is only recorded when the criterion was scored")
      end
    end
  end
end
