# frozen_string_literal: true

module ActionAgent
  module Api
    # Server-to-server submission; end-user apps authenticate their own users
    # and proxy feedback rather than exposing the ingest key in a browser.
    class FeedbackIngestController < ActionController::API
      include IngestAuthentication

      def create
        envelope = params.require(:feedback)
        raise ActionController::ParameterMissing, :feedback unless envelope.is_a?(ActionController::Parameters)

        input = envelope.permit(:trace_id, :feedback_id, :rating, :comment, :span_id, :user_reference, :source, :signal)
        if input.key?(:source) && InteractionFeedback::REPORTED_SOURCES.exclude?(input[:source])
          return render(json: { error: [ "Source must be one of #{InteractionFeedback::REPORTED_SOURCES.join(", ")}" ] },
            status: :unprocessable_entity)
        end
        unless InteractionFeedback.sources?
          if input[:source] == "implicit"
            return render(json: { error: [ InteractionFeedback::PENDING_MIGRATION ] }, status: :unprocessable_entity)
          end
          input = input.except(:source, :signal)
        end
        trace = ActionAgent.trace_model.for_account(@account).find_by!(trace_id: input.delete(:trace_id))
        record = nil
        # Serialize concurrent changes and use the unique index for first-write
        # races. Reusing an ID deliberately replaces the prior rating/comment.
        trace.with_lock do
          record = InteractionFeedback.find_or_initialize_by(
            telemetry_trace_id: trace.id, feedback_id: input[:feedback_id])
          # A dashboard user's review is theirs to change; the ingest key
          # cannot overwrite it by reusing its feedback_id.
          record.update!(input) unless record.source == "reviewer"
        end
        if record.source == "reviewer"
          return render(json: { error: [ "Feedback ID is reserved for a dashboard review" ] }, status: :unprocessable_entity)
        end
        render json: { feedback: record.as_json }, status: :ok
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Trace not found; retry after trace ingestion completes" }, status: :not_found
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: e.record.errors.full_messages }, status: :unprocessable_entity
      rescue ActionController::ParameterMissing => e
        render json: { error: e.message }, status: :bad_request
      end
    end
  end
end
