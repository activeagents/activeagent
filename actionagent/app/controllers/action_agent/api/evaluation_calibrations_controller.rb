# frozen_string_literal: true

module ActionAgent
  module Api
    # The check of an evaluation's judge against the people who rated its
    # agent's traces (JudgeCalibration).
    class EvaluationCalibrationsController < BaseController
      before_action :require_owner!
      before_action :set_evaluation

      rescue_from JudgeCalibration::Refused do |error|
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      # GET /api/evaluations/:evaluation_id/calibration
      def show
        render json: { calibration: report }
      end

      # POST /api/evaluations/:evaluation_id/calibration
      #
      # Queues a check. It spends the evaluation owner's provider credits on
      # judge calls: one per example and llm_judge criterion, and one per
      # criterion it proposes rewording.
      #
      # Params:
      #   limit  at most this many rated traces, JudgeCalibration::DEFAULT_LIMIT when absent
      #   days   how far back to read, JudgeCalibration::DEFAULT_WINDOW_DAYS when absent
      def create
        JudgeCalibration.start!(
          @evaluation,
          limit: clamped_param(:limit, default: JudgeCalibration::DEFAULT_LIMIT, min: 1, max: JudgeCalibration::MAX_LIMIT),
          days: clamped_param(:days, default: JudgeCalibration::DEFAULT_WINDOW_DAYS, min: 1, max: JudgeCalibration::MAX_WINDOW_DAYS)
        )
        render json: { calibration: report }, status: :accepted
      end

      # POST /api/evaluations/:evaluation_id/calibration/apply
      #
      # Writes one suggestion into the evaluation's criteria.
      #
      # Params:
      #   key  the suggestion's criterion key
      def apply
        criterion = JudgeCalibration.apply!(@evaluation, params[:key])
        render json: { criterion: criterion, criteria: @evaluation.criteria, calibration: report }
      end

      private

      def set_evaluation
        @evaluation = Evaluation.joins(:agent).where(agent: owner_agents).find(params[:evaluation_id])
      end

      def report
        JudgeCalibration.report(@evaluation.reload, owned_traces)
      end
    end
  end
end
