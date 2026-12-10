# frozen_string_literal: true

module ActionAgent
  module Api
    # What a caller may read and change of the grades of saved traces.
    #
    # A result is the caller's only through both of its halves: its trace is
    # one of the caller's traces (owned_traces) and its evaluation belongs to
    # one of the caller's agents (owner_agents). A trace is looked up by its
    # record id alone, never by an external id or a prefix of one.
    #
    # Every method is private: a public method of a controller concern would
    # be an action.
    module TraceEvaluationScope
      private

      # The grades the caller may read.
      def trace_evaluation_results
        owned_trace_results.where(evaluation_id: visible_evaluations.select(:id))
      end

      # The grades of the caller's traces, whatever their evaluation.
      #
      # The trace is asked for with a correlated EXISTS on its id, not an IN
      # over every id of owned_traces: a database without statistics (a
      # SQLite install that never ran ANALYZE) would otherwise start from
      # the traces and look up grades for each of them, so a report would
      # cost time in proportion to every trace stored rather than to the
      # grades it reads.
      def owned_trace_results
        traces = owned_traces
        same_trace = traces.arel_table[:id].eq(TraceEvaluationResult.arel_table[:telemetry_trace_id])
        TraceEvaluationResult.where(traces.where(same_trace).select(1).arel.exists)
      end

      # The evaluations of the caller's agents. The same expression as the
      # MCP facade's private dashboard_evaluations, defined here because the
      # JSON controllers do not include that concern.
      def visible_evaluations
        Evaluation.joins(:agent).where(agent: owner_agents)
      end

      # The caller's trace with record id +id+. Anything but digits raises
      # ActiveRecord::RecordNotFound without a query, so "12ab" is never
      # read as record 12.
      #
      # @return [TelemetryTrace]
      def find_owned_trace!(id)
        raise ActiveRecord::RecordNotFound, "Couldn't find the trace" unless record_id?(id)

        owned_traces.find(id)
      end

      # The caller's evaluation with record id +id+, which must be one
      # value of digits alone: a list, or "3abc", raises
      # ActiveRecord::RecordNotFound without a query rather than being read
      # as records or as record 3.
      #
      # @return [Evaluation]
      def find_visible_evaluation!(id)
        raise ActiveRecord::RecordNotFound, "Couldn't find the evaluation" unless record_id?(id)

        visible_evaluations.find(id)
      end

      # A before_action for the JSON controllers (it renders): an install
      # that has not created the trace evaluation tables answers
      # `{ available: false }` to a read and 503 to a write.
      def require_trace_grading!
        return if TraceGrading.available?

        if request.get?
          render json: { available: false }
        else
          render json: { error: TraceEvaluationSerializer.refusal("unavailable"), code: "unavailable" }, status: :service_unavailable
        end
      end

      def record_id?(value)
        (value.is_a?(String) || value.is_a?(Integer)) && value.to_s.match?(/\A\d+\z/)
      end
    end
  end
end
