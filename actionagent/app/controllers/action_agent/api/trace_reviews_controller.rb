# frozen_string_literal: true

module ActionAgent
  module Api
    # A dashboard user's own good/bad mark on a trace, stored as
    # InteractionFeedback with source "reviewer". Each user holds one review
    # per trace.
    class TraceReviewsController < BaseController
      before_action :require_owner!
      before_action :require_feedback_sources!
      before_action :set_trace

      # PUT /api/traces/:trace_id/review
      #
      # Params:
      #   rating   "positive" or "negative"
      #   comment  optional note, kept for either rating
      def update
        review = nil
        @trace.with_lock do
          review = InteractionFeedback.find_or_initialize_by(
            telemetry_trace_id: @trace.id, feedback_id: InteractionFeedback.review_id_for(current_user))
          review.update!(source: "reviewer", reviewer_id: current_user&.id, rating: params[:rating].to_s,
            comment: params[:comment].presence&.to_s)
        end
        render json: { feedback: review.as_json.merge("mine" => true, "trace_id" => @trace.trace_id) }
      end

      # DELETE /api/traces/:trace_id/review
      def destroy
        InteractionFeedback.where(telemetry_trace_id: @trace.id, source: "reviewer",
          feedback_id: InteractionFeedback.review_id_for(current_user)).destroy_all
        head :no_content
      end

      private

      def require_feedback_sources!
        return if InteractionFeedback.sources?

        render json: { error: InteractionFeedback::PENDING_MIGRATION }, status: :unprocessable_entity
      end

      def set_trace
        @trace = owned_traces.find_by(trace_id: params[:trace_id].to_s) || owned_traces.find(params[:trace_id])
      end
    end
  end
end
