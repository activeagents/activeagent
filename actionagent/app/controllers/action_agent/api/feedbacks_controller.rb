# frozen_string_literal: true

module ActionAgent
  module Api
    class FeedbacksController < BaseController
      before_action :require_owner!

      def index
        traces = owned_traces
        traces = owner_agents.find(params[:agent_id]).telemetry_traces(traces) if params[:agent_id].present?
        traces = traces.where(id: find_trace(traces, params[:trace]).id) if params[:trace].present?
        scope = InteractionFeedback.where(telemetry_trace_id: traces.select(:id))
        if params[:source].present?
          return render(json: { error: "Invalid source" }, status: :bad_request) unless InteractionFeedback::SOURCES.include?(params[:source])
          scope = scope.from_source(params[:source])
        end
        if params[:rating].present?
          return render(json: { error: "Invalid rating" }, status: :bad_request) unless %w[positive negative].include?(params[:rating])
          scope = scope.where(rating: params[:rating])
        end
        scope = scope.where("created_at >= ?", date_start(params[:from])) if params[:from].present?
        scope = scope.where("created_at < ?", date_start(params[:to]) + 1.day) if params[:to].present?
        counts = scope.group(:rating).count
        total = counts.values.sum
        page = clamped_param(:page, default: 1, min: 1, max: 100_000)
        rows = scope.order(created_at: :desc, id: :desc).offset((page - 1) * 50).limit(50)
        trace_ids = ActionAgent.trace_model.where(id: rows.map(&:telemetry_trace_id)).pluck(:id, :trace_id).to_h
        render json: {
          feedback: rows.map { |row| serialize(row).merge("trace_id" => trace_ids[row.telemetry_trace_id]) },
          page: page, total: total, positive: counts.fetch("positive", 0), negative: counts.fetch("negative", 0),
          positive_percentage: total.zero? ? nil : (100.0 * counts.fetch("positive", 0) / total).round(1)
        }
      rescue Date::Error
        render json: { error: "Dates must use YYYY-MM-DD" }, status: :bad_request
      end

      DEFAULT_ATTENTION_MINUTES = 60 * 24 * 7
      MAX_ATTENTION_MINUTES = 60 * 24 * 90

      # GET /api/feedback/attention
      #
      # The traces that most need a look, with the end users and sessions
      # they belong to (FeedbackAttention).
      #
      # Params:
      #   minutes   the window in minutes, DEFAULT_ATTENTION_MINUTES when absent
      #   agent_id  an agent the caller can see; 404 otherwise
      #   limit     at most this many traces
      def attention
        traces = owned_traces
        traces = owner_agents.find(params[:agent_id]).telemetry_traces(traces) if params[:agent_id].present?
        window = clamped_param(:minutes, default: DEFAULT_ATTENTION_MINUTES, min: 1, max: MAX_ATTENTION_MINUTES)
        to = Time.current
        limit = clamped_param(:limit, default: FeedbackAttention::DEFAULT_LIMIT, min: 1, max: FeedbackAttention::MAX_LIMIT)
        report = FeedbackAttention.new(traces, from: to - window.minutes, to: to, limit: limit)
        render json: report.as_json.merge(window_minutes: window)
      end

      private

      # +row+ as the dashboard reads it. `mine` marks the caller's own review.
      def serialize(row)
        row.as_json.merge("mine" => row.source == "reviewer" && row.feedback_id == InteractionFeedback.review_id_for(current_user))
      end

      # The trace +id+ names among +traces+: its record id or its external
      # trace_id.
      def find_trace(traces, id)
        traces.find_by(trace_id: id.to_s) || traces.find(id)
      end

      def date_start(value)
        date = Date.iso8601(value.to_s)
        Time.zone.local(date.year, date.month, date.day)
      end
    end
  end
end
