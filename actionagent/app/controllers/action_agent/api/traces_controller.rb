# frozen_string_literal: true

require "stringio"
require "zlib"

module ActionAgent
  module Api
    # Telemetry ingestion endpoint.
    #
    # Receives traces from ActiveAgent::Telemetry::Reporter and stores them
    # for analysis and visualization in the dashboard.
    #
    # Supports two modes:
    # - Local mode: synchronous processing; unauthenticated unless
    #   ActionAgent.ingest_api_key is set (set it whenever the
    #   mount is reachable beyond your own machine)
    # - Multi-tenant mode: per-account Bearer token auth, async processing
    #   via job
    #
    # @example Local mode request
    #   POST <mount>/api/traces  (e.g. /activeagents/api/traces)
    #   Content-Type: application/json
    #
    #   {
    #     "traces": [...],
    #     "sdk": { "name": "activeagent", "version": "0.5.0" }
    #   }
    #
    # @example Multi-tenant mode request
    #   POST <mount>/api/traces  (e.g. /activeagents/api/traces)
    #   Authorization: Bearer <api_key>
    #   Content-Type: application/json
    #
    #   {
    #     "traces": [...],
    #     "sdk": { "name": "activeagent", "version": "0.5.0" }
    #   }
    #
    # The same endpoint takes OpenTelemetry's protocol (OTLP over HTTP), so an
    # application in any language can report with its OpenTelemetry exporter
    # and no ActiveAgent gem. A request is read as OTLP when its body is
    # protobuf, or JSON holding "resourceSpans". The path
    # <mount>/api/otlp/v1/traces answers too, for exporters configured with
    # a base endpoint (OTEL_EXPORTER_OTLP_ENDPOINT), which append /v1/traces.
    #
    # @example OpenTelemetry request
    #   POST <mount>/api/traces
    #   Authorization: Bearer <api_key>
    #   Content-Type: application/x-protobuf
    #   Content-Encoding: gzip
    #
    #   <ExportTraceServiceRequest>
    #
    class TracesController < ActionController::API
      include IngestAuthentication

      OTLP_PROTOBUF = "application/x-protobuf"

      # The largest JSON body accepted once inflated.
      MAX_INFLATED_BYTES = 32 * 1024 * 1024

      before_action :enforce_ingest_quota!

      # POST <mount>/api/traces  (e.g. /activeagents/api/traces)
      #
      # Every trace in the request is accepted. The reporter flushes its
      # whole buffer once it reaches batch_size (which is configurable), so
      # a single POST legitimately carries more than a hundred traces; this
      # used to keep the first hundred and answer 202 for the rest, which
      # were silently gone. ProcessTelemetryTracesJob bounds its own work by
      # slicing and re-enqueueing the remainder.
      def create
        return create_from_otlp if otlp_request?

        traces = Array(params[:traces])
        sdk_info = params[:sdk] || {}

        return head :accepted if traces.empty?

        store(traces, sdk_info)
        head :accepted
      rescue ActionController::ParameterMissing => e
        render json: { error: e.message }, status: :bad_request
      rescue StandardError => e
        Rails.logger.error("[ActionAgent] Trace ingestion error: #{e.message}")
        render json: { error: "Internal server error" }, status: :internal_server_error
      end

      private

      # OpenTelemetry exporters commonly gzip the body. Rails parses a JSON
      # body while it is still logging the request, before any callback,
      # action or rescue_from runs, and a compressed one fails there with a
      # 400. So a gzipped JSON body is inflated before Rails looks at it. A
      # protobuf body needs none of this: Rails does not parse it, and the
      # decoder inflates it.
      def process_action(*)
        inflate_gzipped_json!
        super
      end

      # Whether the request is an OpenTelemetry export rather than the native
      # envelope. Decided without touching `params` for anything but plain
      # JSON: a protobuf or gzipped body is not something Rails can parse.
      def otlp_request?
        return true if request.media_type == OTLP_PROTOBUF

        body = request.request_parameters
        body.key?("resourceSpans") || body.key?("resource_spans")
      end

      # Replaces a gzipped JSON body with its contents. Reads no more than
      # the limit, so a small request cannot expand without bound; a body
      # that is over it, or is not gzip at all, is left for Rails to refuse
      # as unparseable JSON.
      def inflate_gzipped_json!
        return unless request.headers["Content-Encoding"].to_s.strip.casecmp?("gzip")
        return unless request.media_type == "application/json"

        body = Zlib::GzipReader.new(request.body).read(MAX_INFLATED_BYTES + 1).to_s
        return if body.bytesize > MAX_INFLATED_BYTES

        request.env["rack.input"] = StringIO.new(body)
        request.env["CONTENT_LENGTH"] = body.bytesize.to_s
        request.env.delete("HTTP_CONTENT_ENCODING")
      rescue Zlib::Error
        nil
      end

      # POST <mount>/api/traces or <mount>/api/otlp/v1/traces with an OTLP
      # body. Answers 200 with an empty ExportTraceServiceResponse, as the
      # protocol asks, in the encoding the request used.
      def create_from_otlp
        unless defined?(ActiveAgents::Telemetry::OTLP)
          return render json: { error: "OpenTelemetry ingest needs activeagents-telemetry 0.4 or later" },
                        status: :unsupported_media_type
        end

        result = ActiveAgents::Telemetry::OTLP.decode(
          request.raw_post,
          content_type: request.media_type.presence || OTLP_PROTOBUF,
          content_encoding: request.headers["Content-Encoding"]
        )
        store(result.traces, result.sdk) if result.traces.any?

        if request.media_type == OTLP_PROTOBUF
          send_data "", type: OTLP_PROTOBUF, disposition: "inline", status: :ok
        else
          render json: {}, status: :ok
        end
      rescue ActiveAgents::Telemetry::OTLP::DecodeError => e
        render json: { error: e.message }, status: :bad_request
      rescue StandardError => e
        Rails.logger.error("[ActionAgent] OTLP ingestion error: #{e.class}: #{e.message}")
        render json: { error: "Internal server error" }, status: :internal_server_error
      end

      # Hands traces in the native format to the job, or stores them now.
      def store(traces, sdk_info)
        if ActionAgent.multi_tenant?
          # Multi-tenant mode: process in background
          ActionAgent::ProcessTelemetryTracesJob.perform_later(
            account_id: @account&.id,
            traces: traces.as_json,
            sdk_info: sdk_info.as_json,
            received_at: Time.current.iso8601(6)
          )
        else
          # Local mode: process synchronously
          process_traces_synchronously(traces, sdk_info)
        end
      end

      # The host app's quota checker, asked with kind :trace_ingest.
      def enforce_ingest_quota!
        enforce_ingest_quota_for!(:trace_ingest, "Trace ingest limit reached")
      end

      # Counts the request against the tenant, when its account model
      # defines the hook.
      def record_ingest_request
        @account.increment_telemetry_usage! if @account.respond_to?(:increment_telemetry_usage!)
      end

      # Process traces synchronously for local development.
      def process_traces_synchronously(traces, sdk_info)
        model = ActionAgent.trace_model

        traces.each do |trace|
          # Spans of an OpenTelemetry trace arrive over several requests.
          if trace["format"] == "otlp" && model.respond_to?(:ingest_otlp)
            model.ingest_otlp(trace, sdk_info)
            next
          end

          # Skip if trace already exists (idempotency)
          next if model.exists?(trace_id: trace["trace_id"])

          model.create_from_payload(trace, sdk_info)
        rescue StandardError => e
          Rails.logger.error(
            "[ActionAgent] Failed to process trace #{trace['trace_id']}: " \
            "#{e.class} - #{e.message}"
          )
        end
      end
    end
  end
end
