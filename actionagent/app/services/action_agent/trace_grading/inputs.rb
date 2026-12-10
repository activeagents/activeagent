# frozen_string_literal: true

module ActionAgent
  module TraceGrading
    # What one stored trace holds for a grade to read: the answer, the
    # prompt, the instructions, the tool calls and the two metrics, each with
    # a state that says whether it can be scored.
    #
    # A value is one of
    #
    #   present    the attribute holds a non-blank value
    #   truncated  the value was cut where it was recorded: it ends with the
    #              instrumentation's marker, which gives the full length, or
    #              it is an adapter-family value exactly at the adapter's
    #              limit, which leaves no marker and no length
    #   redacted   the value is "[REDACTED]" or contains "[FILTERED]": what
    #              was said was replaced before it was recorded
    #   empty      (the answer only) none was stored, and the trace shows one
    #              would have been: content was captured, the generation
    #              succeeded, and the writer puts its answer on a span
    #   absent     none was stored and nothing shows one would have been; the
    #              answer carries the cause
    #
    # Reading never raises. A span that is not a Hash is skipped, attributes
    # that are not a Hash read as none, and a reader that still fails
    # answers +absent+.
    class Inputs
      # +state+ is one of the states above. +text+ is what was captured,
      # without the instrumentation's truncation marker, nil unless present
      # or truncated. +chars+ is the full length: the text's own when
      # present, the marker's when it gave one, nil when unknown. +cause+ is
      # set only for an absent answer.
      Value = Struct.new(:state, :text, :chars, :cause)

      # The attributes a reporter writes only when it captures message
      # bodies. A trace carrying any of them was captured.
      BODY_KEYS = %w[
        prompt.input.messages prompt.input.instructions llm.output.message
        llm.prompt llm.instructions llm.completion
        tool.input.args tool.arguments tool.output.result tool.result
      ].freeze
      # The adapter family's attributes, which cut a long value at
      # ADAPTER_CONTENT_LIMIT characters without a marker.
      ADAPTER_KEYS = %w[llm.completion llm.prompt llm.instructions tool.arguments tool.result].freeze
      REDACTED = "[REDACTED]"
      FILTERED = "[FILTERED]"
      # The marker the instrumentation appends to a value it cut; the number
      # is the value's full length.
      TRUNCATION = /… \(truncated, (\d+) chars total\)\z/

      # The answer, native family first: the instrumentation writes
      # llm.output.message on the llm span, the adapter family
      # llm.completion on the root span.
      ANSWER_KEYS = %w[llm.output.message llm.completion].freeze
      # A tool call's arguments and result, native family first, as
      # TelemetryTrace#tool_usage reads them.
      ARGUMENT_KEYS = %w[tool.input.args tool.arguments].freeze
      RESULT_KEYS = %w[tool.output.result tool.result].freeze

      # The order a list of tool bodies takes the state of its worst member.
      LIST_STATES = %w[redacted truncated present].freeze

      ABSENT = Value.new("absent", nil, nil, nil).freeze

      attr_reader :trace

      def initialize(trace)
        @trace = trace
      end

      # "on" when any span carries a message body, "off" otherwise.
      def capture
        @capture ||= safely("off") do
          spans.any? { |span| BODY_KEYS.any? { |key| !attributes(span)[key].nil? } } ? "on" : "off"
        end
      end

      def capture?
        capture == "on"
      end

      # The latest generation's answer.
      #
      # When llm spans carry answers, as a trace with one llm span per model
      # call does, the model call that started last decides: an earlier
      # call's text is not the answer of a trace whose last call failed or
      # said nothing. Within that call the request that started last
      # decides in the same way, unless a span wrapping it carries the
      # answer itself (#model_call_spans). Only when no llm span carries one
      # is the root's read, where the adapter family writes it.
      #
      # @return [Value]
      def answer
        @answer ||= safely(ABSENT) do
          call = model_call_spans
          found = if latest_on(llm_spans, ANSWER_KEYS)
            latest_on(call.last(1), ANSWER_KEYS)
          else
            latest_on(generation_spans, ANSWER_KEYS)
          end
          found ? read(*found) : missing_answer(call)
        end
      end

      # What the generation was asked: llm.prompt on a generation span, else
      # the last user turn of the outbound messages.
      #
      # @return [Value]
      def prompt
        @prompt ||= safely(ABSENT) do
          found = latest_on(generation_spans, %w[llm.prompt])
          found ? read(*found) : last_user_turn
        end
      end

      # The instructions the generation was given: llm.instructions on a
      # generation span, else prompt.input.instructions on any span.
      #
      # @return [Value]
      def instructions
        @instructions ||= safely(ABSENT) do
          found = latest_on(generation_spans, %w[llm.instructions]) || latest_on(spans, %w[prompt.input.instructions])
          found ? read(*found) : ABSENT
        end
      end

      # Each tool call, as TelemetryTrace#tool_usage gives it, with what was
      # captured of it and whether it failed.
      #
      #   :arguments_state, :result_state  a Value state
      #   :errored        the span's status is ERROR, or its attributes mark
      #                   tool.error; never for a call awaiting input
      #   :error_signal   "span_status", "tool_error_attribute" or nil
      #   :awaiting_input the call stopped to ask a person
      #
      # @return [Array<Hash>]
      def tool_calls
        @tool_calls ||= safely([]) do
          # tool_usage is read over the tool spans alone, each with its
          # attributes as a Hash: over the stored spans it would raise on an
          # entry that is not a Hash, and index a String's substrings.
          tool_spans = spans.select { |span| span["type"] == "tool" }.map { |span| span.merge("attributes" => attributes(span)) }
          usage = trace.class.new(spans: tool_spans).tool_usage
          tool_spans.each_with_index.map do |span, index|
            tool_call(usage[index] || {}, span)
          end
        end
      end

      # The trace's duration in milliseconds, nil when it was not recorded.
      #
      # @return [Float, nil]
      def duration_ms
        safely(nil) do
          duration = trace.total_duration_ms
          duration.nil? || duration.to_f.zero? ? nil : duration.to_f
        end
      end

      # The output tokens the trace reports, nil when no span reports any:
      # the column alone reads 0 for a trace that never counted them. A
      # span starts with every count at zero and keeps them when the
      # provider reports no usage or the call raises, so only a count above
      # zero shows that usage was reported. Only output (or thinking) counts
      # show it for the output: an embeddings request beside a model call
      # that reported nothing counts input alone.
      #
      # @return [Integer, nil]
      def output_tokens
        safely(nil) do
          reported = spans.any? do |span|
            span["tokens"].is_a?(Hash) && (span["tokens"]["output"].to_i + span["tokens"]["thinking"].to_i).positive?
          end
          reported ? trace.total_output_tokens.to_i : nil
        end
      end

      # Whether the run stopped to wait for a person: of the spans naming an
      # agent action, the one that started last is marked awaiting input. A
      # resumed run appends a later segment, so the latest one decides.
      def awaiting_input?
        safely(false) do
          segments = spans.reject { |span| attributes(span)["agent.action"].nil? }
          latest = latest_of(segments)
          latest ? attributes(latest)["agent.awaiting_input"] == true : false
        end
      end

      # Whether the dashboard stored the trace for one of its own runs.
      def dashboard_run?
        trace.service_name == AgentExecutionService::SERVICE_NAME
      end

      def fingerprint
        TraceGrading.fingerprint(trace)
      end

      # What was captured, item by item, with no captured text in it: states,
      # counts, lengths and tool names only.
      #
      # @return [Hash] JSON-safe, with string keys
      def report
        preview = dashboard_run? ? { "preview" => true } : {}
        calls = tool_calls

        {
          "capture" => capture,
          "dashboard_run" => dashboard_run?,
          "items" => [
            { "key" => "answer", "state" => answer.state, "cause" => answer.cause, "chars" => answer.chars },
            { "key" => "prompt", "state" => prompt.state, "chars" => prompt.chars, **preview },
            { "key" => "instructions", "state" => instructions.state, "chars" => instructions.chars, **preview },
            {
              "key" => "tool_calls", "state" => "present", "count" => calls.size,
              "names" => calls.map { |call| call[:name] }.compact.uniq, "errors" => calls.count { |call| call[:errored] }
            },
            list_item("tool_arguments", calls.map { |call| call[:arguments_state] }).merge(preview),
            list_item("tool_results", calls.map { |call| call[:result_state] }).merge(preview),
            { "key" => "duration", "state" => duration_ms ? "present" : "absent", "ms" => duration_ms },
            { "key" => "output_tokens", "state" => output_tokens ? "present" : "absent", "tokens" => output_tokens }
          ],
          "fingerprint" => fingerprint
        }
      end

      private

      # The trace's spans that are Hashes.
      def spans
        @spans ||= trace.spans.is_a?(Array) ? trace.spans.select { |span| span.is_a?(Hash) } : []
      end

      def attributes(span)
        span["attributes"].is_a?(Hash) ? span["attributes"] : {}
      end

      # Every llm span and the root span: the adapter family writes the
      # generation's content on the root.
      def generation_spans
        @generation_spans ||= begin
          root = spans.find { |span| span["parent_span_id"].nil? }
          spans.select { |span| span["type"] == "llm" || span.equal?(root) }
        end
      end

      def llm_spans
        @llm_spans ||= spans.select { |span| span["type"] == "llm" }
      end

      # The llm spans from the model call that started last down to the
      # request that decides its answer, outermost first, or none. An llm
      # span under another llm span is part of that call, not a later one:
      # two instrumentations often cover one request (a framework's llm span
      # around the provider SDK's), and a call that called a tool makes a
      # request before the tool and another after it. Of the llm spans with
      # no llm span above them, the one that started last is the call.
      # Going down, a span that carries an answer decides (the wrapping span
      # records the request's final answer); otherwise, of the llm spans
      # directly beneath it, the one that started last is followed, so a
      # request that failed or said nothing is not covered by an earlier
      # request's text. An llm span reached through another kind of span
      # (an agent a tool ran) is not part of the call.
      #
      # Each span's parent is looked up once, so the work grows with the
      # number of spans however deep they nest.
      def model_call_spans
        above = llm_above
        calls = llm_spans.reject { |span| above[span] }
        call = latest_of(calls.presence || llm_spans)
        return [] unless call

        beneath = llm_spans.each_with_object({}.compare_by_identity) { |span, index| (index[parent_of(span)] ||= []) << span }
        path = [ call ]
        seen = { call => true }.compare_by_identity
        until latest_on(path.last(1), ANSWER_KEYS)
          inner = latest_of(beneath[path.last] || [])
          break if inner.nil? || seen.key?(inner)

          seen[inner] = true
          path << inner
        end
        path
      end

      # The span +span+'s parent_span_id names, when it is in the trace and
      # is not +span+ itself; of spans sharing an id, the first in the trace.
      def parent_of(span)
        @spans_by_id ||= spans.each_with_object({}) { |entry, index| index[entry["span_id"]] ||= entry unless entry["span_id"].nil? }
        parent = @spans_by_id[span["parent_span_id"]]
        parent unless parent.equal?(span)
      end

      # Whether an llm span is above each span, following parent_span_id
      # until a parent is not in the trace or the chain comes back on
      # itself, keyed by the span itself. One walk over the spans: a walk
      # stops at a span already answered and reuses its answer. In a chain
      # that comes back on itself every span is above every other, so a
      # span there has an llm span above it when another span of the loop
      # is an llm span.
      def llm_above
        @llm_above ||= begin
          above = {}.compare_by_identity
          # Whether the span or one above it is an llm span.
          reaches = {}.compare_by_identity
          llm = ->(span) { span["type"] == "llm" }

          spans.each do |start|
            walk = []
            position = {}.compare_by_identity
            current = start
            while current && !reaches.key?(current) && !position.key?(current)
              position[current] = walk.size
              walk << current
              current = parent_of(current)
            end

            if current && position.key?(current)
              ring = walk.slice!(position[current]..)
              count = ring.count(&llm)
              ring.each do |span|
                reaches[span] = count.positive?
                above[span] = (count - (llm.call(span) ? 1 : 0)).positive?
              end
            end
            walk.reverse_each do |span|
              parent = parent_of(span)
              above[span] = parent ? reaches[parent] : false
              reaches[span] = llm.call(span) || above[span]
            end
          end
          above
        end
      end

      # Of +candidates+, the one that started last; a span with no readable
      # start time counts as the earliest, and of two that started together
      # the later in the trace wins.
      def latest_of(candidates)
        candidates.each_with_index.max_by { |span, index| [ start_time(span) || Time.at(0), index ] }&.first
      end

      # [value, key] of the span among +candidates+ that started last and
      # carries a non-blank value under one of +keys+ (the first key it has),
      # or nil.
      def latest_on(candidates, keys)
        carrying = candidates.filter_map do |span|
          key = keys.find { |name| !blank_value?(attributes(span)[name]) }
          [ span, key ] if key
        end
        span, key = carrying.each_with_index.max_by { |(entry, _), index| [ start_time(entry) || Time.at(0), index ] }&.first
        span && [ attributes(span)[key], key ]
      end

      def start_time(span)
        value = span["start_time"]
        value.present? ? Time.zone.parse(value.to_s) : nil
      rescue ArgumentError, TypeError, RangeError
        nil
      end

      def blank_value?(value)
        value.nil? || (value.respond_to?(:empty?) && value.empty?) || (value.is_a?(String) && value.strip.empty?)
      end

      # The Value of a captured, non-blank +raw+ read from +key+.
      def read(raw, key)
        text = raw.is_a?(String) ? raw : raw.to_json
        return Value.new("redacted", nil, nil, nil) if text == REDACTED || text.include?(FILTERED)

        if (marker = TRUNCATION.match(text))
          return Value.new("truncated", text[0, marker.begin(0)], marker[1].to_i, nil)
        end
        if ADAPTER_KEYS.include?(key) && text.length == ADAPTER_CONTENT_LIMIT
          return Value.new("truncated", text, nil, nil)
        end

        Value.new("present", text, text.length, nil)
      end

      # The answer when no generation span carries one: empty when the trace
      # shows an answer would have been stored, otherwise absent with the
      # first cause that explains why none was. The latest model call
      # failed when the request that decides it, or a span wrapping that
      # request (+call+), is not OK; a request it retried does not count.
      def missing_answer(call)
        return Value.new("absent", nil, nil, "capture_off") unless capture?
        return Value.new("absent", nil, nil, "not_stored_by_dashboard_runs") if dashboard_run?

        failed = trace.status != TelemetryTrace::STATUS_OK || call.any? { |span| span["status"] != TelemetryTrace::STATUS_OK }
        return Value.new("absent", nil, nil, "generation_failed") if failed

        Value.new("empty", nil, 0, nil)
      end

      # The last turn with role user, or no role, of the outbound messages
      # on the span that started last among those carrying them.
      def last_user_turn
        found = latest_on(spans, %w[prompt.input.messages])
        return ABSENT unless found

        # A tracer that redacts the attribute replaces the whole list. A
        # [FILTERED] inside it belongs to one message, read below.
        return Value.new("redacted", nil, nil, nil) if found.first == REDACTED

        entries = found.first.is_a?(String) ? JSON.parse(found.first) : found.first
        return ABSENT unless entries.is_a?(Array)

        turn = entries.reverse_each.find do |entry|
          entry.is_a?(Hash) && (entry["role"].blank? || entry["role"] == "user") && !blank_value?(entry["content"])
        end
        turn ? read(turn["content"], "prompt.input.messages") : ABSENT
      rescue JSON::ParserError
        ABSENT
      end

      def tool_call(usage, span)
        attrs = attributes(span)
        awaiting = attrs["tool.awaiting_input"] == true
        signal = error_signal(span, attrs) unless awaiting

        usage.merge(
          arguments_state: body_state(attrs, ARGUMENT_KEYS),
          result_state: body_state(attrs, RESULT_KEYS),
          errored: !signal.nil?,
          error_signal: signal,
          awaiting_input: awaiting
        )
      end

      # How a tool span shows it failed: the instrumentation records a raise
      # as status ERROR; a dashboard run marks a failed tool `tool.error` and
      # leaves the status alone.
      def error_signal(span, attrs)
        if span["status"] == TelemetryTrace::STATUS_ERROR
          "span_status"
        elsif attrs["tool.error"] == true
          "tool_error_attribute"
        end
      end

      # The state of the first of +keys+ that +attrs+ holds, absent with none.
      def body_state(attrs, keys)
        key = keys.find { |name| !attrs[name].nil? }
        return "absent" if key.nil? || blank_value?(attrs[key])

        read(attrs[key], key).state
      end

      # A list of tool bodies: absent when no call carries one, otherwise the
      # worst state among those that do.
      def list_item(key, states)
        captured = states.reject { |state| state == "absent" }
        state = LIST_STATES.find { |candidate| captured.include?(candidate) } || "absent"
        { "key" => key, "state" => state, "count" => states.size, "captured" => captured.size }
      end

      def safely(fallback)
        yield
      rescue StandardError => e
        Rails.logger.debug { "[TraceGrading::Inputs] trace #{trace.try(:id)}: #{e.class}: #{e.message}" }
        fallback
      end
    end
  end
end
