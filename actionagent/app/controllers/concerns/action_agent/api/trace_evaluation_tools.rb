# frozen_string_literal: true

module ActionAgent
  module Api
    # The MCP facade's tools for grading saved traces: `traces_evaluate`
    # grades one trace with one evaluation, as
    # POST /api/traces/:trace_id/evaluations does, and
    # `trace_evaluations_report` reads the grades over a range of days, as
    # GET /api/trace_evaluations does. Both read under the key's owner
    # through TraceEvaluationScope, so a trace or an evaluation outside the
    # owner's reads exactly as a nonexistent one.
    #
    # A trace is named by its record id (`trace_id`) or by its whole
    # external trace id (`trace`), never by a prefix: listings print the
    # first characters of an external id, and a prefix made only of digits
    # must not be read as some other trace's record id.
    #
    # A grade that is refused comes back as a tool error whose message starts
    # with the refusal's code (the codes the JSON API answers with), then a
    # colon and the sentence.
    #
    # Like every tool method of the facade, these take no arguments and read
    # theirs with tool_argument (MCPDashboardTools). Every method is private.
    module TraceEvaluationTools
      include TraceEvaluationScope

      private

      # Grades the trace `trace_id` or `trace` names with the evaluation
      # `evaluation_id` names, checked in the order the JSON API checks a
      # grade: the trace, the evaluate_trace permission (subject: the trace),
      # the host's quota, the evaluation, then what TraceGrading.request
      # refuses. Asking again for the same trace and version returns the
      # result it has, so a client waits by calling again. A quota denial
      # stops only a new result: the result a client is waiting for is
      # still returned once the quota is used up, since this tool is the
      # facade's only way to read it. It is not enqueued again then, even
      # when its job was lost: grading it under a denied quota would only
      # record quota_denied on its judge criteria, which neither this tool
      # nor the command line can redo. Once the quota frees, the next call
      # enqueues it (TraceGrading.request).
      def traces_evaluate_tool
        refuse_trace_tool!("unavailable") unless TraceGrading.available?

        trace = find_tool_graded_trace!
        unless ActionAgent.permitted?(current_user, :evaluate_trace, trace)
          raise MCPDashboardTools::ToolError, "forbidden: This key's user may not grade traces (evaluate_trace)"
        end
        if (denial = TraceGrading.quota_denial(current_owner)).present?
          if (existing = existing_manual_result(trace))
            return { result: TraceEvaluationSerializer.detail(existing, trace: trace), created: false }
          end

          message = denial.is_a?(Hash) ? denial[:message] || denial["message"] : denial
          raise MCPDashboardTools::ToolError, "quota_denied: #{message.presence || 'Plan limit reached'}"
        end

        evaluation = find_tool_graded_evaluation!(required_tool_argument!(:evaluation_id))
        result, created = TraceGrading.request(evaluation: evaluation, trace: trace, requested_by: current_user)
        { result: TraceEvaluationSerializer.detail(result, trace: trace), created: created }
      rescue TraceGrading::Refused => e
        refuse_trace_tool!(e.code)
      rescue ActiveRecord::RecordNotFound => e
        raise MCPDashboardTools::ToolError, e.message
      end

      # The report of the grades of the owner's traces over a range of days
      # (TraceEvaluationReport), narrowed as GET /api/trace_evaluations
      # narrows it: `agent` (slug or id) to that agent's evaluations,
      # `evaluation_id` to one evaluation; `source`, `outcome` and `page`
      # narrow the rows only. The body is the API's, bounded as the other
      # tools bound theirs. Without the trace evaluation tables it answers
      # what the API's read answers, `{ "available": false }`.
      def trace_evaluations_report_tool
        return { "available" => false } unless TraceGrading.available?

        evaluations = visible_evaluations
        named = false
        if (agent = tool_argument(:agent).presence)
          evaluations = evaluations.where(agent_id: resolve_tool_agent!(agent).id)
          named = true
        end
        if (id = tool_argument(:evaluation_id)).present?
          evaluations = evaluations.where(id: find_tool_graded_evaluation!(id).id)
          named = true
        end

        report = TraceEvaluationReport.new(
          results: owned_trace_results.where(evaluation_id: evaluations.select(:id)),
          evaluations: evaluations, traces: owned_traces, from: tool_argument(:from), to: tool_argument(:to),
          source: tool_argument(:source), outcome: tool_argument(:outcome), page: tool_argument(:page).to_s,
          focus: named ? TraceEvaluationPolicy.where(evaluation_id: evaluations.select(:id)) : nil
        )
        body = { "available" => true }.merge(report.as_json).merge("open_ingest" => TraceEvaluationPolicy.open_ingest?)
        PayloadBounds.bound(body, max_string: MCPDashboardTools::MAX_STRING, max_items: MCPDashboardTools::MAX_RESULT_LIMIT)
      rescue TraceEvaluationReport::InvalidRange => e
        raise MCPDashboardTools::ToolError, "invalid_range: #{e.message}"
      end

      # The owner's trace named by exactly one of `trace_id` (its record
      # id) and `trace` (its whole external trace id, matched exactly).
      def find_tool_graded_trace!
        record_id = tool_argument(:trace_id)
        external_id = tool_argument(:trace)
        if record_id.present? == external_id.present?
          raise MCPDashboardTools::ToolError, "Give exactly one of trace_id (the trace's record id) and trace (its whole trace id)"
        end

        if record_id.present?
          unless record_id?(record_id)
            raise MCPDashboardTools::ToolError, "trace_id is a trace's record id, digits only; give a trace id as trace"
          end

          owned_traces.find_by(id: record_id) or
            raise MCPDashboardTools::ToolError, "No trace with record id #{record_id.to_s.truncate(32)} was found"
        else
          owned_traces.find_by(trace_id: external_id.to_s) or
            raise MCPDashboardTools::ToolError, "No trace #{external_id.to_s.truncate(64)} was found"
        end
      end

      # The owner's evaluation with record id +id+, which must be digits
      # alone, so "3abc" is never read as evaluation 3.
      def find_tool_graded_evaluation!(id)
        (record_id?(id) && visible_evaluations.find_by(id: id)) or
          raise MCPDashboardTools::ToolError, "No evaluation #{id.to_s.truncate(32)} was found"
      end

      # The manual result +trace+ already has for the evaluation
      # `evaluation_id` names, at that evaluation's current version; nil
      # when there is none or the evaluation is not the owner's. Read
      # without creating or enqueuing anything.
      def existing_manual_result(trace)
        id = tool_argument(:evaluation_id)
        evaluation = record_id?(id) && visible_evaluations.find_by(id: id)
        return nil unless evaluation

        identity_key = TraceEvaluationResult.identity_key_for("manual", TraceGrading.digest(evaluation))
        trace_evaluation_results.find_by(telemetry_trace_id: trace.id, evaluation_id: evaluation.id, identity_key: identity_key)
      end

      def refuse_trace_tool!(code)
        raise MCPDashboardTools::ToolError, "#{code}: #{TraceEvaluationSerializer.refusal(code)}"
      end
    end
  end
end
