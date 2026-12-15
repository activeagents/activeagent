# frozen_string_literal: true

module ActiveAgent
  class CLI
    # `activeagent traces ...`. list and get read through the MCP facade's
    # trace tools; evaluate grades a saved trace with an evaluation
    # (traces_evaluate) and evaluations reports those grades over a range of
    # days (trace_evaluations_report); export reads one trace whole as the
    # payload trace ingest takes (traces_export), and import posts such a
    # payload to <mount>/api/traces with the ingest key, so a trace moves
    # between dashboards the way a run report does with `evals report` and
    # `evals import`.
    module TraceCommands
      DURATION = /\A(\d+)([smhd]?)\z/
      DURATION_MINUTES = { "" => 1, "m" => 1, "h" => 60, "d" => 24 * 60 }.freeze
      # The fewest characters `traces evaluate` takes as a whole trace id;
      # listings print the first 8.
      WHOLE_TRACE_ID = 16
      TRACE_GRADE_INTERVAL = 2
      TRACE_GRADE_WAIT = 120
      TRACE_GRADE_SOURCES = %w[manual auto].freeze
      TRACE_GRADE_OUTCOMES = %w[passed failed unscorable error pending].freeze
      TRACE_GRADE_PAGE = 50
      TRACE_GRADE_TABLES_MISSING = "This dashboard has not created its trace evaluation tables; run its install generator and migrate"

      private

      def traces_list(argv)
        arguments = {}
        argv = parse(argv, "traces list [--agent NAME] [--since 24h] [--status error|ok] [--limit N]") do |p|
          p.on("--agent AGENT", "An agent class name or a dashboard agent's slug") { |v| arguments[:agent] = v }
          p.on("--since DURATION", "How far back: minutes, or 30m, 6h, 7d (default 24h)") { |v| arguments[:since_minutes] = since_minutes(v) }
          p.on("--status STATUS", %w[error ok], "Only failed (error) or successful (ok) traces") { |v| arguments[:status] = v }
          p.on("--service NAME", "Only this reporting service") { |v| arguments[:service] = v }
          p.on("--limit N", "At most N traces (max 100)") { |v| arguments[:limit] = positive_integer(v, "--limit") }
        end
        return EXIT_SUCCESS unless argv
        raise Error.new("unexpected arguments: #{argv.join(" ")}", exit_code: EXIT_USAGE) unless argv.empty?

        payload = client.tool("traces_search", arguments)
        traces = payload.fetch("traces", [])
        emit(payload) do
          table(traces, {
            "TRACE" => ->(t) { t["short_id"] },
            "TIME" => ->(t) { t["timestamp"] },
            "AGENT" => ->(t) { [ t["agent"], t["action"] ].compact.join("#") },
            "MODEL" => ->(t) { t["model"] },
            "STATUS" => ->(t) { t["status"] },
            "MS" => ->(t) { t["duration_ms"] },
            "TOKENS" => ->(t) { t.dig("tokens", "total") }
          }, empty: "No traces in the last #{payload["window_minutes"]} minutes.")
          @out.puts "(more traces match; raise --limit or narrow the filters)" if payload["truncated"]
        end
      end

      # The traces that most need a look, worst first (traces_attention):
      # those with negative feedback or a failure, and why.
      def traces_attention(argv)
        arguments = {}
        argv = parse(argv, "traces attention [--agent SLUG] [--since 7d] [--limit N]") do |p|
          p.on("--agent SLUG", "A dashboard agent's slug") { |v| arguments[:agent] = v }
          p.on("--since DURATION", "How far back: minutes, or 30m, 6h, 7d (default 7d)") { |v| arguments[:since_minutes] = since_minutes(v) }
          p.on("--limit N", "At most N traces (max 100)") { |v| arguments[:limit] = positive_integer(v, "--limit") }
        end
        return EXIT_SUCCESS unless argv
        raise Error.new("unexpected arguments: #{argv.join(" ")}", exit_code: EXIT_USAGE) unless argv.empty?

        payload = client.tool("traces_attention", arguments)
        emit(payload) do
          table(payload.fetch("traces", []), {
            "TRACE" => ->(t) { t["short_id"] },
            "TIME" => ->(t) { t["timestamp"] },
            "AGENT" => ->(t) { [ t["agent"], t["action"] ].compact.join("#") },
            "SCORE" => ->(t) { t.dig("attention", "score") },
            "WHY" => ->(t) { Array(t.dig("attention", "reasons")).join(", ") },
            "USER" => ->(t) { t.dig("attention", "user_reference") }
          }, empty: "Nothing needs attention in the last #{payload["window_minutes"]} minutes.")
          @out.puts "(more traces match; raise --limit or narrow the window)" if payload["truncated"]
        end
      end

      # One trace as the dashboard's trace page shows it: its spans, tool
      # calls and errors, with long values cut (traces_get).
      def traces_get(argv)
        argv = parse(argv, "traces get TRACE")
        return EXIT_SUCCESS unless argv

        trace_id = require_argument(argv, "TRACE (a trace id, or its first 8 characters)", "traces get TRACE")
        payload = client.tool("traces_get", trace_id: trace_id)
        emit(payload) do
          @out.puts "Trace #{payload["trace_id"]}: #{[ payload["agent"], payload["action"] ].compact.join("#")} " \
                    "on #{payload["model"] || "-"} (#{payload["status"]}, #{payload["duration_ms"]} ms, " \
                    "#{payload.dig("tokens", "total")} tokens)"
          @out.puts "Error: #{payload["error"]}" if payload["error"]
          table(Array(payload["spans"]), {
            "SPAN" => ->(s) { s["span_id"] },
            "TYPE" => ->(s) { s["type"] },
            "NAME" => ->(s) { s["name"] },
            "START" => ->(s) { s["start"] },
            "MS" => ->(s) { s["duration"] },
            "STATUS" => ->(s) { s["status"] }
          }, empty: "No spans.")
          omitted = payload["spans_omitted"].to_i
          @out.puts "(#{omitted} more spans; `activeagent traces export #{payload["trace_id"]}` has them all)" if omitted.positive?
        end
      end

      # Writes the trace, whole, as the payload POST <mount>/api/traces
      # ingests ({ traces: [trace], sdk }), which `traces import` sends.
      def traces_export(argv)
        output = nil
        argv = parse(argv, "traces export TRACE [-o FILE]") do |p|
          p.on("-o", "--output FILE", "Write to FILE instead of standard output") { |v| output = v }
        end
        return EXIT_SUCCESS unless argv

        trace_id = require_argument(argv, "TRACE (a trace id, or its first 8 characters)", "traces export TRACE")
        payload = client.tool("traces_export", trace_id: trace_id)
        write_output(JSON.pretty_generate(payload), output) do
          "Wrote trace #{payload.dig("traces", 0, "trace_id")} to #{output}."
        end
      end

      # Posts a saved trace payload to the dashboard's trace ingest with the
      # ingest key. FILE is what `traces export` writes, or one trace object,
      # or the batch a reporter would send. A trace_id the dashboard already
      # holds is skipped there, so importing the same file twice stores
      # nothing more.
      def traces_import(argv)
        argv = parse(argv, "traces import FILE")
        return EXIT_SUCCESS unless argv

        path = require_argument(argv, "FILE", "traces import FILE")
        document = read_json_file(path)
        payload = document.key?("traces") ? document : { "traces" => [ document ] }
        traces = payload["traces"]
        unless traces.is_a?(Array) && traces.any? && traces.all? { |trace| trace.is_a?(Hash) && trace["trace_id"].is_a?(String) }
          raise Error.new("#{path} holds no traces: it is the { \"traces\": [...] } payload `traces export` writes, " \
                          "or one trace with a trace_id", exit_code: EXIT_USAGE)
        end
        payload["sdk"] = { "name" => "activeagent-cli", "version" => self.class.version } unless payload["sdk"].is_a?(Hash) && !payload["sdk"].empty?

        client.post("/api/traces", JSON.generate(payload))
        trace_ids = traces.map { |trace| trace["trace_id"] }
        emit(accepted: true, trace_ids: trace_ids, endpoint: client.traces_endpoint) do
          @out.puts "Sent #{trace_ids.size} trace#{"s" unless trace_ids.size == 1} to #{client.traces_endpoint}: #{trace_ids.join(", ")}."
        end
      end

      # Grades one saved trace with one evaluation, without running the
      # agent again (traces_evaluate). TRACE is the whole trace id, never the
      # 8-character short id listings print, so a short id that happens to
      # be all digits cannot name another trace; --id takes the record id
      # instead. A new result is graded in the background, and asking again
      # returns the same result, so --wait asks again until it is complete.
      # Exits EXIT_GATE for every completed outcome but passed, so a gate on
      # content criteria fails while the trace's content was not captured.
      def traces_evaluate(argv)
        record_id = evaluation_id = nil
        wait = false
        usage = "traces evaluate TRACE --evaluation ID [--wait], or traces evaluate --id N --evaluation ID [--wait]"
        argv = parse(argv, usage) do |p|
          p.on("--id N", "The trace's record id, instead of TRACE") { |v| record_id = positive_integer(v, "--id") }
          p.on("--evaluation ID", "The id of the evaluation to grade it with (required)") { |v| evaluation_id = positive_integer(v, "--evaluation") }
          p.on("--wait", "Ask again every #{TRACE_GRADE_INTERVAL}s, for up to #{TRACE_GRADE_WAIT}s, until the grade is complete") { wait = true }
        end
        return EXIT_SUCCESS unless argv
        raise Error.new("unexpected arguments: #{argv.drop(1).join(" ")}", exit_code: EXIT_USAGE) if argv.size > 1

        trace = argv.first
        raise Error.new("give TRACE or --id, not both. Usage: activeagent #{usage}", exit_code: EXIT_USAGE) if trace && record_id
        raise Error.new("missing TRACE (the whole trace id) or --id N. Usage: activeagent #{usage}", exit_code: EXIT_USAGE) unless trace || record_id
        if trace && trace.length < WHOLE_TRACE_ID
          raise Error.new("TRACE must be the whole trace id; `activeagent traces get` prints it. Use --id for a record id.", exit_code: EXIT_USAGE)
        end
        raise Error.new("missing --evaluation ID. Usage: activeagent #{usage}", exit_code: EXIT_USAGE) unless evaluation_id

        arguments = (record_id ? { trace_id: record_id } : { trace: trace }).merge(evaluation_id: evaluation_id)
        payload = grade_trace(arguments)
        payload = wait_for_trace_grade(arguments, payload) if wait
        result = payload.fetch("result", {})
        emit(payload) { print_trace_grade(result) }
        return EXIT_SUCCESS unless result["status"] == "complete"

        result["outcome"] == "passed" ? EXIT_SUCCESS : EXIT_GATE
      end

      # The grades of the key's traces over a range of UTC days, placed by
      # when each trace arrived (trace_evaluations_report): counts by source
      # and outcome, the judge's calls and cost, and a page of results.
      def traces_evaluations(argv)
        arguments = {}
        usage = "traces evaluations --from DATE --to DATE [--agent SLUG] [--evaluation ID] [--source S] [--outcome O] [--page N]"
        argv = parse(argv, usage) do |p|
          p.on("--from DATE", "The first day, YYYY-MM-DD (required)") { |v| arguments[:from] = v }
          p.on("--to DATE", "The last day, YYYY-MM-DD, included (required)") { |v| arguments[:to] = v }
          p.on("--agent SLUG", "Only this agent's evaluations, by slug or id") { |v| arguments[:agent] = v }
          p.on("--evaluation ID", "Only this evaluation") { |v| arguments[:evaluation_id] = positive_integer(v, "--evaluation") }
          p.on("--source SOURCE", TRACE_GRADE_SOURCES, "Only results graded #{TRACE_GRADE_SOURCES.join(" or ")}") { |v| arguments[:source] = v }
          p.on("--outcome OUTCOME", TRACE_GRADE_OUTCOMES, "Only results with this outcome: #{TRACE_GRADE_OUTCOMES.join(", ")}") do |v|
            arguments[:outcome] = v
          end
          p.on("--page N", "This page of results, #{TRACE_GRADE_PAGE} to a page") { |v| arguments[:page] = positive_integer(v, "--page") }
        end
        return EXIT_SUCCESS unless argv
        raise Error.new("unexpected arguments: #{argv.join(" ")}", exit_code: EXIT_USAGE) unless argv.empty?

        %i[from to].each do |name|
          raise Error.new("missing --#{name} DATE. Usage: activeagent #{usage}", exit_code: EXIT_USAGE) if arguments[name].to_s.empty?
        end

        payload = client.tool("trace_evaluations_report", arguments)
        if payload["available"] == false
          raise Error.new(TRACE_GRADE_TABLES_MISSING, exit_code: EXIT_UNAVAILABLE)
        end
        emit(payload) { print_trace_grades(payload) }
      end

      def wait_for_trace_grade(arguments, payload)
        deadline = @clock.call + TRACE_GRADE_WAIT
        until payload.dig("result", "status") == "complete"
          if @clock.call >= deadline
            raise Error, "Result #{payload.dig("result", "id")} is still #{payload.dig("result", "status") || "not graded"} " \
                         "after #{TRACE_GRADE_WAIT}s; run the same command again later to read it"
          end
          @sleeper.call(TRACE_GRADE_INTERVAL)
          payload = grade_trace(arguments)
        end
        payload
      end

      # Calls traces_evaluate. A dashboard that has the tool but not the
      # trace evaluation tables refuses with the code unavailable; that
      # exits EXIT_UNAVAILABLE, as traces evaluations does on the same
      # dashboard, rather than as an ordinary failed request.
      def grade_trace(arguments)
        client.tool("traces_evaluate", arguments)
      rescue Error => e
        raise unless e.exit_code == EXIT_FAILURE && e.message.start_with?("traces_evaluate: unavailable:")

        raise Error.new(TRACE_GRADE_TABLES_MISSING, exit_code: EXIT_UNAVAILABLE)
      end

      def print_trace_grade(result)
        evaluation = result.fetch("evaluation", {})
        trace = result.fetch("trace", {})
        @out.puts "Evaluation #{evaluation["name"]} (version #{evaluation["version"].to_s[0, 12]}) " \
                  "on trace #{trace["trace_id"] || trace["id"]}"
        unless result["status"] == "complete"
          return @out.puts "Result #{result["id"]}: pending. Run the same command again, or add --wait, to read the grade."
        end

        @out.puts "Result #{result["id"]}: #{result["outcome"]}#{" (score #{result["score"]})" if result["score"]}"
        table(Array(result["criteria"]), {
          "CRITERION" => ->(c) { c["key"] },
          "STATE" => ->(c) { c["state"] },
          "SCORE" => ->(c) { c["score"] },
          "REASON" => ->(c) { c["reason"] },
          "DETAIL" => ->(c) { c["detail"] }
        }, empty: "No criteria.")
      end

      def print_trace_grades(payload)
        @out.puts "Trace grades from #{payload["from"]} to #{payload["to"]}, by when each trace arrived"
        history = payload["history_starts_at"].to_s
        if !history.empty? && history[0, 10] > payload["from"].to_s
          @out.puts "(the oldest trace still kept arrived #{history}; grades of traces deleted before then are not counted)"
        end
        sources = payload.fetch("sources", {})
        table(sources.map { |name, counts| [ name, counts ] }, {
          "SOURCE" => ->((name, _)) { name },
          "TOTAL" => ->((_, counts)) { counts["total"] },
          "PASSED" => ->((_, counts)) { counts["passed"] },
          "FAILED" => ->((_, counts)) { counts["failed"] },
          "UNSCORABLE" => ->((_, counts)) { counts["unscorable"] },
          "ERROR" => ->((_, counts)) { counts["error"] },
          "PENDING" => ->((_, counts)) { counts["pending"] }
        })
        judge = payload.fetch("judge", {})
        unpriced = judge["unpriced_calls"].to_i
        @out.puts "Judge: #{judge["calls"].to_i} calls, #{judge["input_tokens"].to_i} input and #{judge["output_tokens"].to_i} " \
                  "output tokens, $#{judge["cost_usd"] || 0}#{" (#{unpriced} unpriced calls not costed)" if unpriced.positive?}"
        @out.puts
        rows = Array(payload["rows"])
        table(rows, {
          "RESULT" => ->(r) { r["id"] },
          "TRACE" => ->(r) { r.dig("trace", "trace_id") },
          "RECEIVED" => ->(r) { r.dig("trace", "received_at") },
          "EVALUATION" => ->(r) { r.dig("evaluation", "name") },
          "SOURCE" => ->(r) { r["source"] },
          "OUTCOME" => ->(r) { r["outcome"] || r["status"] },
          "SCORE" => ->(r) { r["score"] }
        }, empty: "No graded traces match.")
        per_page = payload["per_page"].to_i.positive? ? payload["per_page"].to_i : TRACE_GRADE_PAGE
        pages = (payload["total_rows"].to_i + per_page - 1) / per_page
        page = payload["page"].to_i
        @out.puts "(page #{page} of #{pages}, #{payload["total_rows"]} results; --page #{page + 1} for the next)" if page < pages
      end

      # Minutes in a duration such as 90, 30m, 6h or 7d; seconds round up
      # to a whole minute.
      def since_minutes(value)
        match = DURATION.match(value.to_s.strip.downcase)
        raise Error.new("--since must be minutes or a duration such as 30m, 6h or 7d", exit_code: EXIT_USAGE) unless match

        amount = match[1].to_i
        minutes = match[2] == "s" ? (amount / 60.0).ceil : amount * DURATION_MINUTES.fetch(match[2])
        raise Error.new("--since must be at least a minute", exit_code: EXIT_USAGE) unless minutes.positive?

        minutes
      end
    end

    include TraceCommands
  end
end
