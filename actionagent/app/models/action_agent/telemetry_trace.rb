# frozen_string_literal: true

module ActionAgent
  # Stores telemetry traces from ActiveAgent clients.
  #
  # Each trace represents a complete generation lifecycle, including prompt
  # preparation, LLM calls, tool invocations, and error handling.
  #
  # This model supports two modes:
  # - Local mode: No account association (single-tenant, self-hosted)
  # - Multi-tenant mode: With account association (for activeagents.ai platform)
  #
  # @example Creating a trace from ingested data (local mode)
  #   ActionAgent::TelemetryTrace.create_from_payload(trace_payload, sdk_info)
  #
  # @example Creating a trace with account (multi-tenant mode)
  #   ActionAgent::TelemetryTrace.create_from_payload(trace_payload, sdk_info, account: account)
  #
  class TelemetryTrace < ApplicationRecord
    # Fixed rather than derived from ActionAgent.table_name_prefix: the
    # telemetry migration the install generator writes creates this table
    # under its literal name, whatever prefix the host sets.
    self.table_name = "active_agent_telemetry_traces"

    # Optional account association for multi-tenant mode
    # The host app can add: belongs_to :account if needed
    if ActionAgent.multi_tenant?
      belongs_to :account, class_name: ActionAgent.account_class
    end

    # Status values for traces
    STATUS_OK = "OK"
    STATUS_ERROR = "ERROR"
    STATUS_UNSET = "UNSET"

    validates :trace_id, presence: true

    # Scopes
    scope :recent, -> { order(timestamp: :desc) }
    scope :with_errors, -> { where(status: STATUS_ERROR) }
    scope :for_service, ->(name) { where(service_name: name) }
    scope :for_environment, ->(env) { where(environment: env) }
    scope :for_agent, ->(agent_class) { where(agent_class: agent_class) }
    scope :for_date_range, ->(start_date, end_date) { where(timestamp: start_date..end_date) }
    # The dashboard agent this trace was attributed to on ingest, if any.
    belongs_to :agent, class_name: "ActionAgent::Agent", optional: true
    # The release of the agent this trace came from (see #attach_agent_version!).
    belongs_to :agent_version, class_name: "ActionAgent::AgentVersion", optional: true

    # The tenant's traces in multi-tenant mode; every trace otherwise. The
    # account is matched by class, as Ownable.for_owner matches an owner: a
    # user maps to its tenant through ActionAgent.tenant_for, and nil or any
    # other class scopes to nothing.
    scope :for_account, lambda { |account|
      next unless ActionAgent.multi_tenant?

      account = tenant_account(account)
      account ? where(account_id: account.id) : none
    }

    # +account+ as an instance of the configured account class, or nil.
    def self.tenant_account(account)
      return nil if account.nil?

      account_class = ActionAgent.account_class.presence&.safe_constantize
      return nil if account_class.nil?
      return account if account.is_a?(account_class)

      tenant = ActionAgent.tenant_for(account)
      tenant if tenant.is_a?(account_class)
    end

    # Creates a TelemetryTrace from an ingested trace payload.
    #
    # Extracts relevant data from the trace payload and stores it in a
    # normalized format for querying and analysis.
    #
    # @param trace [Hash] The trace payload from ActiveAgent::Telemetry
    # @param sdk_info [Hash] SDK metadata
    # @param account [Object, nil] Optional account for multi-tenant mode
    # @return [TelemetryTrace] The created trace
    # Plucks [llm_model, *columns] per trace, where llm_model comes from the
    # first llm span. PostgreSQL digs into the spans jsonb in SQL so span
    # payloads never reach Ruby; other adapters read the column back and dig
    # in Ruby, which costs more but keeps the dashboard adapter-agnostic.
    def self.pluck_with_llm_model(scope, *columns)
      if postgres?
        scope.pluck(llm_span_attribute_sql("llm.model"), *columns)
      else
        scope.pluck(:spans, *columns).map do |spans, *rest|
          [ first_llm_span(spans)&.dig("attributes", "llm.model"), *rest ]
        end
      end
    end

    # Plucks [llm_model, llm_provider, *columns] per trace: as
    # pluck_with_llm_model, with the provider the first llm span recorded
    # beside its model, for a caller that prices the tokens (ModelPricing
    # looks a model up under the provider that served it).
    def self.pluck_with_llm_model_and_provider(scope, *columns)
      if postgres?
        scope.pluck(llm_span_attribute_sql("llm.model"), llm_span_attribute_sql("llm.provider"), *columns)
      else
        scope.pluck(:spans, *columns).map do |spans, *rest|
          llm = first_llm_span(spans)
          [ llm&.dig("attributes", "llm.model"), llm&.dig("attributes", "llm.provider"), *rest ]
        end
      end
    end

    # The first llm span's +attribute+, read in SQL. spans is cast rather
    # than assumed to be jsonb: the column is json on every install created
    # before the migration template started picking jsonb per adapter, and
    # jsonb_array_elements rejects a json argument outright.
    def self.llm_span_attribute_sql(attribute)
      Arel.sql(
        "(SELECT s.value -> 'attributes' ->> '#{attribute}' " \
        "FROM jsonb_array_elements(spans::jsonb) AS s " \
        "WHERE s.value ->> 'type' = 'llm' LIMIT 1)"
      )
    end
    private_class_method :llm_span_attribute_sql

    def self.first_llm_span(spans)
      Array(spans).find { |span| span.is_a?(Hash) && span["type"].to_s == "llm" }
    end
    private_class_method :first_llm_span

    # The trace columns the Metrics report reads, in the order
    # pluck_metrics_rows returns them (before the span-derived fields).
    METRICS_COLUMNS = %i[
      timestamp agent_class agent_action total_duration_ms status error_message
      total_input_tokens total_output_tokens
    ].freeze

    # Plucks one row per trace with everything the Metrics report needs, so
    # a window is read once:
    #
    #   [timestamp, agent_class, agent_action, total_duration_ms, status,
    #    error_message, total_input_tokens, total_output_tokens,
    #    llm_model, llm_provider, tool_calls, tool_errors]
    #
    # llm_model and llm_provider come from the first llm span; tool_calls
    # and tool_errors count the trace's tool spans and those whose status is
    # ERROR. Same split as pluck_with_llm_model: PostgreSQL digs into the
    # spans jsonb in SQL, other adapters read the column back and count in
    # Ruby.
    def self.pluck_metrics_rows(scope)
      if postgres?
        scope.pluck(
          *METRICS_COLUMNS,
          # spans is cast for the same reason as in pluck_with_llm_model:
          # the column is json on older installs.
          Arel.sql(
            "(SELECT s.value -> 'attributes' ->> 'llm.model' " \
            "FROM jsonb_array_elements(spans::jsonb) AS s " \
            "WHERE s.value ->> 'type' = 'llm' LIMIT 1)"
          ),
          Arel.sql(
            "(SELECT s.value -> 'attributes' ->> 'llm.provider' " \
            "FROM jsonb_array_elements(spans::jsonb) AS s " \
            "WHERE s.value ->> 'type' = 'llm' LIMIT 1)"
          ),
          Arel.sql(
            "(SELECT COUNT(*) FROM jsonb_array_elements(spans::jsonb) AS s " \
            "WHERE s.value ->> 'type' = 'tool')"
          ),
          Arel.sql(
            "(SELECT COUNT(*) FROM jsonb_array_elements(spans::jsonb) AS s " \
            "WHERE s.value ->> 'type' = 'tool' AND s.value ->> 'status' = '#{STATUS_ERROR}')"
          )
        )
      else
        scope.pluck(:spans, *METRICS_COLUMNS).map do |spans, *rest|
          spans = Array(spans).grep(Hash)
          llm = spans.find { |span| span["type"].to_s == "llm" }
          tools = spans.select { |span| span["type"].to_s == "tool" }
          [
            *rest,
            llm&.dig("attributes", "llm.model"),
            llm&.dig("attributes", "llm.provider"),
            tools.size,
            tools.count { |span| span["status"].to_s == STATUS_ERROR }
          ]
        end
      end
    end

    # Per-tool call count, error count and summed duration over the tool
    # spans of every trace in +scope+:
    #
    #   { "web_search" => { calls: 12, errors: 1, total_ms: 7680.0 }, ... }
    #
    # A tool is named by its span's tool.name attribute, or by the span name
    # minus its "tool." prefix — the same rule as #tool_usage. PostgreSQL
    # groups in SQL over the unnested spans jsonb; other adapters read the
    # spans back and tally in Ruby.
    def self.tool_span_stats(scope)
      if postgres?
        name_sql = "COALESCE(s.value -> 'attributes' ->> 'tool.name', " \
                   "regexp_replace(COALESCE(s.value ->> 'name', ''), '^tool\\.', ''))"

        scope
          .joins("CROSS JOIN LATERAL jsonb_array_elements(#{table_name}.spans::jsonb) AS s")
          .where("s.value ->> 'type' = 'tool'")
          .group(Arel.sql(name_sql))
          .pluck(
            Arel.sql(name_sql),
            Arel.sql("COUNT(*)"),
            Arel.sql("SUM(CASE WHEN s.value ->> 'status' = '#{STATUS_ERROR}' THEN 1 ELSE 0 END)"),
            Arel.sql("SUM(COALESCE((s.value ->> 'duration_ms')::float, 0))")
          )
          .to_h do |name, calls, errors, total_ms|
            [ name, { calls: calls.to_i, errors: errors.to_i, total_ms: total_ms.to_f } ]
          end
      else
        scope.pluck(:spans).each_with_object({}) do |spans, stats|
          Array(spans).each do |span|
            next unless span.is_a?(Hash) && span["type"].to_s == "tool"

            attributes = span["attributes"] || {}
            name = attributes["tool.name"] || span["name"].to_s.delete_prefix("tool.")
            entry = (stats[name] ||= { calls: 0, errors: 0, total_ms: 0.0 })
            entry[:calls] += 1
            entry[:errors] += 1 if span["status"].to_s == STATUS_ERROR
            entry[:total_ms] += span["duration_ms"].to_f
          end
        end
      end
    end

    # The most spans one OpenTelemetry trace may hold. A trace arrives over
    # many requests and nothing says which is the last, so a span beyond
    # this is dropped rather than letting one runaway trace grow a row
    # without bound.
    MAX_OTLP_SPANS = 2_000

    def self.create_from_payload(trace, sdk_info = {}, account: nil, agent: nil)
      spans = trace["spans"] || []

      attrs = {
        trace_id: trace["trace_id"],
        service_name: trace["service_name"],
        environment: trace["environment"],
        timestamp: Time.parse(trace["timestamp"]),
        spans: spans,
        resource_attributes: trace["resource_attributes"],
        sdk_info: sdk_info,
        **derived_attributes(spans)
      }

      # Add account if in multi-tenant mode
      attrs[:account] = account if ActionAgent.multi_tenant? && account

      # A trace the dashboard recorded for one of its own runs belongs to the
      # agent it ran, which only the caller that ran it may name (+agent+,
      # passed by AgentExecutionService). Attribute it up front: left to the
      # registrar, the run's class and action match no authored record —
      # those carry no service_name or agent_class_name — and every dashboard
      # run would register an "observed" twin of the agent that produced it.
      #
      # Never taken from the trace itself. A payload's resource attributes are
      # whatever the reporter sent, and ingest is unauthenticated on a
      # single-tenant install with no ActionAgent.ingest_api_key, so trusting
      # an id from there would let any reporter bind its traces to any
      # dashboard-authored agent by guessing a primary key.
      attrs[:agent_id] = agent&.id

      create!(attrs).tap do |record|
        AgentRegistrar.call(record)
        record.attach_agent_version!
        # Then offered to automatic trace grading, which only enqueues and never raises.
        TraceGrading::Trigger.call(record)
      end
    end


    # The columns a trace derives from its spans: totals, status, the agent
    # it belongs to and the first error.
    #
    # @return [Hash]
    # @api private
    def self.derived_attributes(spans)
      root_span = spans.find { |s| s["parent_span_id"].nil? } || spans.first || {}
      total_input, total_output, total_thinking = token_totals(spans)

      # Extract agent info from root span attributes
      attributes = root_span["attributes"] || {}

      # Find any error message
      error_span = spans.find { |s| s["status"] == STATUS_ERROR }

      {
        total_duration_ms: root_span["duration_ms"],
        total_input_tokens: total_input,
        total_output_tokens: total_output,
        total_thinking_tokens: total_thinking,
        status: root_span["status"] || STATUS_UNSET,
        agent_class: attributes["agent.class"],
        agent_action: attributes["agent.action"],
        error_message: error_span&.dig("attributes", "error.message")
      }
    end

    # Stores a trace that arrived over OpenTelemetry's protocol (decoded by
    # ActiveAgents::Telemetry::OTLP), or adds its spans to the trace already
    # stored under that id.
    #
    # Unlike the native reporter, which sends a trace once and whole, an
    # OpenTelemetry exporter sends spans as they end: one trace arrives over
    # several requests, children before their parents. So a second arrival
    # is more of the same trace, not a duplicate to skip.
    #
    # @param trace [Hash] one of OTLP.decode's traces
    # @param sdk_info [Hash] the decode result's sdk
    # @param account [Object, nil] the tenant, in multi-tenant mode
    # @return [TelemetryTrace]
    def self.ingest_otlp(trace, sdk_info = {}, account: nil)
      scope = where(trace_id: trace["trace_id"])
      scope = scope.where(account: account) if ActionAgent.multi_tenant? && account

      existing = scope.first
      existing ||= begin
        return create_from_payload(trace, sdk_info, account: account)
      rescue ActiveRecord::RecordNotUnique
        # Another request carrying spans of this trace stored it first.
        scope.first!
      end

      # Only a trace that itself arrived over OTLP grows. One the native
      # reporter or a dashboard run stored is complete, and a second arrival
      # under its id is skipped, as native ingest skips it.
      return existing unless existing.otlp?

      existing.absorb_otlp_spans!(trace["spans"])
    end

    # Whether this trace arrived over OpenTelemetry's protocol.
    def otlp?
      sdk_info.is_a?(Hash) && sdk_info["protocol"] == "otlp"
    end

    # Adds later-arriving spans of this OpenTelemetry trace and recomputes
    # everything derived from them. Locks the row: two requests carrying
    # spans of one trace are often processed at the same moment.
    #
    # @param incoming [Array<Hash>] spans in the native format
    # @return [self]
    def absorb_otlp_spans!(incoming)
      with_lock do
        known = Array(spans).to_h { |span| [ span["span_id"], true ] }
        room = [ MAX_OTLP_SPANS - known.size, 0 ].max
        fresh = Array(incoming).reject { |span| known[span["span_id"]] }.first(room)
        replaced = Array(incoming).select { |span| known[span["span_id"]] }

        merged = ActiveAgents::Telemetry::OTLP::Assembler.merge(
          { "trace_id" => trace_id, "service_name" => service_name, "spans" => spans },
          replaced + fresh
        )
        update!(
          spans: merged["spans"],
          timestamp: Time.parse(merged["timestamp"]),
          **self.class.derived_attributes(merged["spans"])
        )
      end

      AgentRegistrar.call(self)
      attach_agent_version!
      self
    end

    # The input, output and thinking tokens +spans+ add up to.
    #
    # Instrumentation mirrors LLM token usage onto the root span for display,
    # so summing every span double-counts. When child spans carry token data,
    # they are the source of truth; the root span only counts for
    # single-span traces.
    #
    # @return [Array(Integer, Integer, Integer)]
    # @api private
    def self.token_totals(spans)
      counted = spans.reject { |s| s["parent_span_id"].nil? }
      counted = spans if counted.none? { |s| span_token_sum(s).positive? }

      counted.each_with_object([ 0, 0, 0 ]) do |span, totals|
        tokens = span["tokens"] || {}
        totals[0] += (tokens["input"] || 0)
        totals[1] += (tokens["output"] || 0)
        totals[2] += (tokens["thinking"] || 0)
      end
    end

    # Adds a later execution segment of the same run to this trace: a run that
    # paused for input records its resumed segment under the same trace id.
    # The segment's root span becomes a child of this trace's root, and the
    # totals, status and error cover both.
    #
    # @param segment [Array<Hash>] the segment's flattened spans
    # @return [self]
    def append_segment!(segment)
      parent_id = root_span&.dig("span_id")
      segment = Array(segment).map do |span|
        span = span.to_h.stringify_keys
        span["parent_span_id"].nil? && parent_id ? span.merge("parent_span_id" => parent_id) : span
      end
      combined = Array(spans) + segment
      input, output, thinking = self.class.token_totals(combined)
      segment_root = segment.find { |span| span["parent_span_id"] == parent_id }
      error_span = segment.find { |span| span["status"] == STATUS_ERROR }

      update!(
        spans: combined,
        total_input_tokens: input,
        total_output_tokens: output,
        total_thinking_tokens: thinking,
        total_duration_ms: total_duration_ms.to_f + segment_root&.dig("duration_ms").to_f,
        status: error_span ? STATUS_ERROR : status,
        error_message: error_message.presence || error_span&.dig("attributes", "error.message")
      )
      self
    end

    # Sums a span's token counts (used to decide which spans carry the
    # authoritative token data during ingestion).
    #
    # @api private
    def self.span_token_sum(span)
      tokens = span["tokens"] || {}
      tokens.fetch("input", 0).to_i + tokens.fetch("output", 0).to_i + tokens.fetch("thinking", 0).to_i
    end

    # Pins this trace to the version of its agent that produced it. The
    # instrumentation stamps the root span with `agent.version` — the digest
    # ActiveAgent::Release computes from the class — and a release cut on
    # deploy carries the same digest, so the two meet here. A trace from a
    # dashboard run carries no digest and takes the agent's latest version.
    #
    # @return [AgentVersion, nil]
    def attach_agent_version!
      return if agent_version_id.present? || agent_id.blank?

      digest = root_span&.dig("attributes", "agent.version").presence
      version = if digest
        AgentVersion.find_by(agent_id: agent_id, release_digest: digest)
      else
        AgentVersion.where(agent_id: agent_id).order(version_number: :desc).first
      end
      return unless version

      update_columns(agent_version_id: version.id)
      version
    end

    # Returns the root span of this trace.
    #
    # @return [Hash, nil] The root span or nil
    def root_span
      spans&.find { |s| s["parent_span_id"].nil? }
    end

    # Returns all LLM spans in this trace.
    #
    # @return [Array<Hash>] LLM spans
    def llm_spans
      spans&.select { |s| s["type"] == "llm" } || []
    end

    # Returns all tool call spans in this trace.
    #
    # @return [Array<Hash>] Tool spans
    def tool_spans
      spans&.select { |s| s["type"] == "tool" } || []
    end

    # Returns each tool call in this trace, normalized for display.
    #
    # Tool spans are tagged with their origin at instrumentation time
    # (ActiveAgent::Telemetry::ToolOrigin), but traces ingested before that
    # shipped — or sent by another SDK — only carry +tool.name+. Those are
    # classified on read from the same naming convention, so a dashboard
    # sees consistent attribution across old and new traces.
    #
    # @return [Array<Hash>] one entry per tool span with :name, :base_name,
    #   :origin, :mcp_server, :duration_ms, :status, :error, :arguments and
    #   :result
    def tool_usage
      tool_spans.map do |span|
        attributes = span["attributes"] || {}
        name = attributes["tool.name"] || span["name"].to_s.delete_prefix("tool.")
        classification = classify_tool(name, attributes)

        {
          name: name,
          base_name: attributes["tool.base_name"] || classification[:tool],
          origin: attributes["tool.origin"] || classification[:origin],
          mcp_server: attributes["tool.mcp_server"] || classification[:server],
          duration_ms: span["duration_ms"],
          status: span["status"],
          error: attributes["error.message"],
          # Two key families: the framework's instrumentation records
          # tool.input.args / tool.output.result, the activeagents-telemetry
          # ruby_llm adapter records tool.arguments / tool.result. The
          # Interactions serializer already reads both; the Tools view's
          # sample arguments come from here and were blank for adapter traffic.
          arguments: attributes["tool.input.args"] || attributes["tool.arguments"],
          result: attributes["tool.output.result"] || attributes["tool.result"]
        }
      end
    end

    # Returns the tools this trace's generation request OFFERED the
    # provider, whether or not the model went on to call any of them.
    #
    # Instrumentation records the roster on the prompt span as
    # +prompt.input.tools+ (name, description, parameter keys), which is
    # the agent's declared tool surface for that generation. Reading it
    # here is what lets a dashboard show a tool that exists but has never
    # been invoked — a state that tool spans alone can't express.
    #
    # @return [Array<Hash>] entries with :name, :description, :parameters,
    #   :origin and :mcp_server
    def declared_tools
      Array(tool_roster).filter_map do |tool|
        next unless tool.is_a?(Hash)

        name = (tool["name"] || tool[:name]).to_s
        next if name.empty?

        classification = ActiveAgent::Telemetry::ToolOrigin.classify(name)
        {
          name: name,
          description: (tool["description"] || tool[:description]).presence,
          parameters: normalize_parameters(tool["parameters"] || tool[:parameters]),
          origin: classification[:origin],
          mcp_server: classification[:server]
        }
      end
    end

    # Returns the distinct MCP servers this trace touched — both the ones
    # it called and the ones it was merely offered.
    #
    # @return [Array<String>] server names, in first-seen order
    def mcp_servers
      (tool_usage.filter_map { |tool| tool[:mcp_server] } +
        declared_tools.filter_map { |tool| tool[:mcp_server] }).uniq
    end

    # Returns total token count.
    #
    # @return [Integer] Total tokens used
    def total_tokens
      (total_input_tokens || 0) + (total_output_tokens || 0) + (total_thinking_tokens || 0)
    end

    # Returns whether this trace had an error.
    #
    # @return [Boolean]
    def error?
      status == STATUS_ERROR
    end

    # Returns display name for the trace.
    #
    # @return [String] Display name (e.g., "WeatherAgent.forecast")
    def display_name
      if agent_class && agent_action
        "#{agent_class}.#{agent_action}"
      elsif agent_class
        agent_class
      else
        trace_id&.first(8)
      end
    end

    # Returns formatted duration.
    #
    # @return [String] Duration in ms or s
    def formatted_duration
      return "—" unless total_duration_ms

      if total_duration_ms >= 1000
        "#{(total_duration_ms / 1000.0).round(2)}s"
      else
        "#{total_duration_ms.round(0)}ms"
      end
    end

    # Returns formatted token count.
    #
    # @return [String] Token count with K suffix for large numbers
    def formatted_tokens
      count = total_tokens
      return "0" if count.zero?

      if count >= 1000
        "#{(count / 1000.0).round(1)}K"
      else
        count.to_s
      end
    end

    # Returns the provider used (from LLM spans).
    #
    # @return [String, nil] Provider name
    def provider
      llm_span = llm_spans.first
      return nil unless llm_span

      llm_span.dig("attributes", "llm.provider")
    end

    # Returns the model used (from LLM spans).
    #
    # @return [String, nil] Model name
    def model
      llm_span = llm_spans.first
      return nil unless llm_span

      llm_span.dig("attributes", "llm.model")
    end

    private

    # The offered roster, as stored. Instrumentation writes JSON onto the
    # prompt span; +llm.tools+ is accepted as an alias because some SDK
    # versions put the roster on the llm span instead, and a payload that
    # arrived already decoded is passed straight through.
    def tool_roster
      raw = spans.to_a.filter_map do |span|
        attributes = span["attributes"] || {}
        attributes["prompt.input.tools"].presence || attributes["llm.tools"].presence
      end.first
      return nil if raw.blank?
      return raw unless raw.is_a?(String)

      JSON.parse(raw)
    rescue JSON::ParserError
      nil
    end

    # The roster records parameters as a name list, but a raw JSON Schema
    # arrives instead when an SDK forwards tool definitions verbatim.
    def normalize_parameters(parameters)
      return [] if parameters.blank?
      return parameters.map(&:to_s) if parameters.is_a?(Array)

      if parameters.is_a?(Hash)
        properties = parameters["properties"] || parameters[:properties]
        return properties.keys.map(&:to_s) if properties.is_a?(Hash)
      end

      []
    end

    # Recovers a tool's origin for traces that predate origin tagging.
    # Prefers an explicit server attribute when the SDK sent one, then
    # falls back to the shared name-convention classifier.
    def classify_tool(name, attributes)
      explicit = attributes["mcp.server"] || attributes["tool.server"]
      return { origin: "mcp", server: explicit, tool: name } if explicit.present?

      ActiveAgent::Telemetry::ToolOrigin.classify(name)
    end
  end
end
