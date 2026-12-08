# frozen_string_literal: true

module ActionAgent
  # Runs the judge check JudgeCalibration.start! queued. +token+ names that
  # request, so a job delivered twice, or one a newer request replaced, does
  # nothing.
  class JudgeCalibrationJob < ApplicationJob
    queue_as :agents

    def perform(evaluation_id, token)
      JudgeCalibration.call(Evaluation.find(evaluation_id), token)
    end
  end
end
