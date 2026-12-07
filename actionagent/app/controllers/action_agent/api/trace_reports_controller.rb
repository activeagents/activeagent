# frozen_string_literal: true

module ActionAgent
  module Api
    # Read API for telemetry traces, backing the dashboard's Traces view.
    #
    # Query logic mirrors the server-rendered TracesController (same scopes
    # on ActionAgent.trace_model), scoped to the caller's tenant.
    # Named apart from Api::TracesController because that one is the ingest
    # endpoint: same /api/traces path, different verb and different auth.
    class TraceReportsController < BaseController
      before_action :require_owner!

      DEFAULT_WINDOW_MINUTES = 60
      MAX_WINDOW_MINUTES = 60 * 24 * 90
      DEFAULT_LIMIT = 500

      # GET /api/traces
      #
      # Params:
      #   minutes   the window in minutes, DEFAULT_WINDOW_MINUTES when absent
      #   agent_id  an agent the caller can see. Everything in the response,
      #             `agents` and `agent_ids` included, is narrowed to that
      #             agent's traces (Agent#telemetry_traces). 404 for an agent
      #             the caller cannot see.
      #   agent     an agent_class, narrowing `traces` only
      #   service   a service_name, narrowing `traces` only
      #   status    "error" for failed traces only
      def index
        window = clamped_param(:minutes, default: DEFAULT_WINDOW_MINUTES, min: 1, max: MAX_WINDOW_MINUTES)
        to = Time.current
        from = to - window.minutes
        window_scope = agent_scope(traces_scope).where(timestamp: from...to)

        scope = window_scope
        scope = scope.for_agent(params[:agent]) if params[:agent].present?
        scope = scope.for_service(params[:service]) if params[:service].present?
        scope = scope.with_errors if params[:status] == "error"

        limit = clamped_param(:limit, default: DEFAULT_LIMIT, min: 1, max: 1000)
        traces = scope.recent.limit(limit).to_a
        report = TraceWindowReport.new(scope, from: from, to: to, bucket_seconds: integer_param(:bucket_seconds, default: 60)).as_json

        feedback = feedback_counts(traces.map(&:id))
        render json: {
          traces: traces.map { |trace| TelemetryTraceSerializer.summary(trace).merge(feedback: feedback[trace.id]) },
          agents: window_scope.distinct.pluck(:agent_class).compact.sort,
          # agent_class => platform Agent id, so the Traces view can link a
          # trace back to the agent it belongs to (AgentRegistrar attributes
          # SDK-reported traces to an Agent record on ingest).
          agent_ids: agent_ids_by_class(window_scope),
          window_minutes: window,
          returned_count: traces.size,
          truncated: report[:total_count] > traces.size
        }.merge(report)
      end

      # GET /api/traces/:id — accepts the record id or the OTel trace_id
      # (full or 8-char short form), so generation refs can deep-link.
      def show
        trace = traces_scope.find_by(trace_id: params[:id]) ||
          traces_scope.where("trace_id LIKE ?", "#{ActionAgent.trace_model.sanitize_sql_like(params[:id].to_s)}%").first ||
          traces_scope.find(params[:id])
        render json: { trace: TelemetryTraceSerializer.detail(trace).merge(feedback: feedback_counts([ trace.id ])[trace.id]) }
      end

      private

      # trace id => { positive:, negative: }, the feedback each trace holds
      # from every source. Empty on an install that has not migrated the
      # feedback table.
      def feedback_counts(trace_ids)
        counts = Hash.new { |hash, id| hash[id] = { positive: 0, negative: 0 } }
        return counts unless InteractionFeedback.table_exists?

        InteractionFeedback.where(telemetry_trace_id: trace_ids).group(:telemetry_trace_id, :rating).count.each do |(id, rating), count|
          counts[id][rating.to_sym] = count
        end
        counts
      end

      def traces_scope
        ActionAgent.trace_model.for_account(current_account)
      end

      # +scope+ narrowed to the traces of the agent `agent_id` names, looked
      # up among the agents the caller can see.
      def agent_scope(scope)
        agent_id = integer_param(:agent_id)
        return scope unless agent_id

        owner_agents.find(agent_id).telemetry_traces(scope)
      end

      # One grouped query. A class can appear under several agent records
      # (same class, different action); the most recently active one wins,
      # since that's what the operator most likely means by "this agent".
      def agent_ids_by_class(scope)
        scope
          .where.not(agent_id: nil, agent_class: nil)
          .group(:agent_class)
          .maximum(:agent_id)
      end
    end
  end
end
