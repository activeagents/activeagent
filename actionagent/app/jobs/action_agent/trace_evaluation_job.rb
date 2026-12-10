# frozen_string_literal: true

module ActionAgent
  # Grades one TraceEvaluationResult (TraceGrader).
  #
  # A result that went with its trace or its evaluation is not graded. Any
  # other error has already given the result back (pending, no lease) and
  # is logged; the job then enqueues itself again while the result has
  # claims left, and the claim after the last one completes the result with
  # what can be decided. ApplicationJob retries nothing by itself.
  class TraceEvaluationJob < ApplicationJob
    queue_as :agents

    # How long a grade that raised waits before it is tried again.
    RETRY_WAIT = 30.seconds

    def perform(result_id)
      return unless TraceGrading.available?

      result = TraceEvaluationResult.find_by(id: result_id)
      return if result.nil?

      TraceGrader.call(result)
    rescue ActiveRecord::InvalidForeignKey, ActiveRecord::RecordNotFound
      nil
    rescue StandardError => e
      Rails.logger.error("[ActionAgent] trace evaluation #{result_id} failed: #{e.class}: #{e.message}")
      current = TraceEvaluationResult.find_by(id: result_id)
      self.class.set(wait: RETRY_WAIT).perform_later(result_id) if current && current.attempts <= TraceGrading::MAX_ATTEMPTS
    end
  end
end
