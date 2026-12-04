# frozen_string_literal: true

module ActionAgent
  module Api
    class EvaluationAnnotationsController < BaseController
      before_action :require_owner!, :set_result

      def index
        render json: transcript.merge(annotations: @result.annotations.order(:id).map(&:summary))
      end

      def create
        attributes = params.require(:annotation).permit(:request_key, :purpose, :message_key, :body)
        key = attributes[:message_key].presence
        note = find_or_create(attributes[:request_key]) do |record|
          record.purpose = attributes[:purpose]
          record.body = attributes[:body].to_s.strip
          record.user_reference = current_user&.id
          if key
            messages = transcript[:messages]
            index = messages.index { |message| message[:id].to_s == key }
            unless index
              record.errors.add(:message_key, "must identify a turn in this replay")
              raise ActiveRecord::RecordInvalid, record
            end

            record.message_key = key
            message = messages[index]
            label = message[:tool_name].presence || message[:role]
            record.message_label = "Turn #{index + 1} · #{label}"
          end
        end
        render json: { annotation: note.summary }, status: :created
      end

      def destroy
        @result.annotations.find(params[:id]).destroy!
        head :no_content
      end

      private

      # A retried request carries the key of the first, and gets its note
      # back. The insert goes first and the unique index decides, so two
      # requests that arrive together cannot both miss a lookup and leave
      # the second with an error.
      def find_or_create(request_key, &block)
        @result.annotations.create_or_find_by!(request_key: request_key, &block)
      end

      def set_result
        evaluation = Evaluation.where(agent: owner_agents).find(params[:evaluation_id])
        @result = evaluation.evaluation_runs.find(params[:run_id]).scenario_results.find(params[:result_id])
      end

      def transcript
        EvaluationTranscript.new(@result, traces: owned_traces).detail
      end
    end
  end
end
