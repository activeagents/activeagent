# frozen_string_literal: true

module ActionAgent
  module TraceGrading
    # Whether a stored trace may be graded: automatically, as it arrives
    # (#reason), or by an operator who picked it (#manual_refusal).
    #
    # Automatic grading spends a policy's budget on the agent's own finished
    # traffic, so it passes over anything else: a trace with no agent, one
    # still arriving over OpenTelemetry's protocol, a failed or unfinished
    # run, the dashboard's own runs, an evaluation's replays, the judge's own
    # calls, and history imported long after it happened. An operator may
    # grade most of those on purpose; only a judge trace, a run waiting for
    # input and a trace still arriving are refused.
    module Eligibility
      # The prefix of the attributes an evaluation run puts on its own spans.
      EVALUATION_ATTRIBUTE_PREFIX = "eval."

      class << self
        # Why +trace+ is not graded automatically, or nil when it is
        # eligible. The checks run in a fixed order and the first that fails
        # answers:
        #
        #   no_agent_class    the trace names no agent class
        #   otlp              it arrived over OpenTelemetry's protocol
        #   not_ok            its status is not OK
        #   awaiting_input    its latest segment waits for input
        #   dashboard_run     it was stored under the dashboard's service name
        #   evaluation_trace  a span carries an `eval.` attribute
        #   judge_trace       it is the judge's own trace, or +agent+ is the
        #                     judge's registered agent
        #   backdated         its own timestamp is more than BACKDATED_AFTER
        #                     before it arrived
        #
        # Reads the loaded row only: it makes no query.
        #
        # @param agent [Agent, nil] the agent being graded for, when known
        # @return [String, nil]
        def reason(trace, agent: nil)
          return "no_agent_class" if trace.agent_class.blank?
          return "otlp" if trace.otlp?
          return "not_ok" unless trace.status == TelemetryTrace::STATUS_OK

          inputs = Inputs.new(trace)
          return "awaiting_input" if inputs.awaiting_input?
          return "dashboard_run" if inputs.dashboard_run?
          return "evaluation_trace" if evaluation_trace?(trace)
          return "judge_trace" if judge_trace?(trace) || agent&.reported_agent_class == judge_agent_name
          return "backdated" if backdated?(trace)

          nil
        end

        # Why an operator may not grade +trace+, or nil when they may:
        # judge_trace, awaiting_input or still_arriving (an OpenTelemetry
        # trace whose row changed less than OTLP_SETTLE ago).
        #
        # @return [String, nil]
        def manual_refusal(trace)
          return "judge_trace" if judge_trace?(trace)
          return "awaiting_input" if Inputs.new(trace).awaiting_input?
          return "still_arriving" if still_arriving?(trace)

          nil
        end

        # Whether +trace+ is whole: its latest segment does not wait for
        # input, and, when it arrived over OpenTelemetry's protocol, its row
        # has not changed for OTLP_SETTLE.
        def completed?(trace)
          !Inputs.new(trace).awaiting_input? && !still_arriving?(trace)
        end

        private

        def judge_agent_name
          EvaluationRunnerService::JUDGE_AGENT_NAME
        end

        def judge_trace?(trace)
          trace.agent_class == judge_agent_name
        end

        # Whether any span carries an attribute an evaluation run sets on the
        # traces of its own replays.
        def evaluation_trace?(trace)
          spans = trace.spans.is_a?(Array) ? trace.spans : []
          spans.any? do |span|
            attributes = span.is_a?(Hash) ? span["attributes"] : nil
            attributes.is_a?(Hash) && attributes.each_key.any? { |key| key.to_s.start_with?(EVALUATION_ATTRIBUTE_PREFIX) }
          end
        end

        def backdated?(trace)
          return false if trace.timestamp.nil? || trace.created_at.nil?

          trace.created_at - trace.timestamp > BACKDATED_AFTER
        end

        def still_arriving?(trace)
          trace.otlp? && trace.updated_at.present? && trace.updated_at > OTLP_SETTLE.ago
        end
      end
    end
  end
end
