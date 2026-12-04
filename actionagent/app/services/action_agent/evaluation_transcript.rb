# frozen_string_literal: true

module ActionAgent
  class EvaluationTranscript
    def initialize(result, traces:)
      @result = result
      @agent = result.evaluation_run.evaluation.agent
      @traces = traces
    end

    def detail
      run = @result.agent_run
      if run && run.agent_id == @agent.id
        messages = RunTranscript.messages(run, current_instructions: false)
        return { source: "conversation", messages: messages } if messages.any?
      end

      trace_id = @result.replay_metadata["trace_id"].presence || (run.trace_id if run && run.agent_id == @agent.id)
      if trace_id && (trace = agent_traces.find_by(trace_id: trace_id))
        messages = TraceInteractionSerializer.detail(trace)[:messages]
        return { source: "trace", messages: messages } if messages.any?
      end

      { source: "scenario", messages: scenario_messages }
    end

    private

    def agent_traces
      @traces.where(agent_id: @agent.id).or(@agent.unattributed_telemetry_traces(@traces))
    end

    def scenario_messages
      messages = []
      prompt = @result.evaluated_scenario["prompt"]
      messages << { id: "prompt", role: "user", content: prompt } if prompt.present?
      @result.tool_calls.each_with_index do |call, index|
        call = { "name" => call } unless call.is_a?(Hash)
        messages << { id: "tool-#{index}", role: "tool", tool_name: call["name"],
          tool_arguments: call["arguments"], tool_result: call["result"], content: call["detail"] }
      end
      messages << { id: "answer", role: "assistant", content: @result.output } if @result.output.present?
      messages
    end
  end
end
