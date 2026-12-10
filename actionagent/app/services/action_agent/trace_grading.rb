# frozen_string_literal: true

require "digest"
require "json"

module ActionAgent
  # Grading a saved telemetry trace with an evaluation: the limits every part
  # of it shares, and the two identities a grade is stored under.
  #
  # A grade reads what the trace stored and runs nothing again. It names the
  # version of the evaluation that scored it (#digest, of #snapshot) and the
  # spans it scored (#fingerprint), so a result can be told from one made
  # after the evaluation's criteria changed, or after the trace grew.
  module TraceGrading
    # Part of an evaluation's version: raised when the way a criterion is
    # scored from a trace changes, so results scored the earlier way are not
    # read as the same version's.
    SCORER_VERSION = 1

    # The most judge calls one result makes in its lifetime, retries included.
    MAX_JUDGE_CALLS_PER_RESULT = 12
    # How many times a result is claimed for grading before it is completed
    # with what it has; a retry starts the count again.
    MAX_ATTEMPTS = 3
    # How long a claim holds a result before another delivery may take it.
    LEASE = 5.minutes
    # Seconds one judge call may take.
    JUDGE_TIMEOUT = 60

    # A trace that arrived over OpenTelemetry's protocol grows over several
    # requests; it counts as whole once its row has not changed for this long.
    OTLP_SETTLE = 2.minutes
    # A trace whose own timestamp is this much older than its arrival is
    # history being imported, not traffic to grade as it arrives.
    BACKDATED_AFTER = 24.hours
    # The adapter attribute family (llm.completion, llm.prompt, tool.result
    # and the like) cuts a value at this many characters and leaves no marker.
    ADAPTER_CONTENT_LIMIT = 4_000

    # The reasons an unscorable criterion is decided again on a retry: what
    # stopped the judge from being asked may have been put right since.
    RETRYABLE_REASONS = %w[judge_unavailable quota_denied].freeze
    # How many of a policy's stalled results one automatic grade picks up.
    SWEEP_LIMIT = 5
    # The kind a judge call is reported under to ActionAgent.usage_recorder,
    # and asked about of ActionAgent.quota_checker.
    USAGE_KIND = :trace_evaluation
    # The denial #quota_denial answers with when the host's checker raised.
    QUOTA_CHECK_FAILED = "The quota check failed"

    # The criterion types one trace can answer. The telemetry types aggregate
    # over a window of traces and do not apply to a single one.
    SINGLE_TRACE_TYPES = (Evaluation::RULE_CRITERION_TYPES + Evaluation::TRACE_CRITERION_TYPES + %w[llm_judge]).freeze

    class << self
      # Whether the tables a grade is stored in exist. The answer comes from
      # the schema cache, which keeps a negative one: a process that was
      # running before the migration answers false until it restarts.
      #
      # @return [Boolean]
      def available?
        [ TraceEvaluationPolicy, TraceEvaluationResult, TraceEvaluationCriterionResult ].all?(&:table_exists?)
      end

      # What a grade of +evaluation+ is scored by: its criteria, its judge
      # and the pass bar. The judge model is the one pinned on the
      # evaluation, nil when none is, so the snapshot does not move when an
      # unpinned judge resolves to another provider or model.
      #
      # @return [Hash] JSON-safe, with string keys
      def snapshot(evaluation)
        {
          "criteria" => evaluation.criteria.as_json,
          "judge_kind" => evaluation.judge_kind,
          "judge_model" => evaluation.judge_model.presence,
          "pass_threshold" => EvaluationRunnerService::PASS_THRESHOLD,
          "scorer" => SCORER_VERSION
        }
      end

      # The version of +evaluation+: the lowercase SHA-256 hex digest of its
      # snapshot as JSON with the keys sorted at every level, so two
      # snapshots that differ only in key order are one version.
      #
      # @return [String] 64 hex characters
      def digest(evaluation)
        Digest::SHA256.hexdigest(JSON.generate(canonical(snapshot(evaluation))))
      end

      # Identifies the spans of +trace+ as they are now: a trace that gained
      # a later segment, or later-arriving spans, has another fingerprint.
      #
      # Every object's keys are sorted first, as for #digest: a jsonb column
      # returns an object's keys in its own order, not the one the record
      # that wrote them holds in memory, and the two must not read as
      # different spans. The order of the spans themselves is kept.
      #
      # @return [String] 64 hex characters
      def fingerprint(trace)
        Digest::SHA256.hexdigest(JSON.generate(canonical(trace.spans)))
      end

      # The trace with record id +trace_record_id+ if it is one of the
      # traces of +evaluation+'s agent (Agent#telemetry_traces), read inside
      # the tenant of the agent's owner; nil otherwise.
      #
      # @return [TelemetryTrace, nil]
      def trace_for(evaluation, trace_record_id)
        agent = evaluation&.agent
        return nil if agent.nil?

        traces = ActionAgent.trace_model.for_account(ActionAgent.tenant_for(agent.owner))
        agent.telemetry_traces(traces).find_by(id: trace_record_id)
      end

      # Whether the installed activeagent lets a generation run untraced. A
      # trace's judge must not be traced itself, or each judge call would
      # store a trace of its own; without the opt-out the judge is not asked.
      #
      # activeagent does not autoload its providers: the base provider is
      # loaded with ActiveAgent::Base or a provider file, which a process
      # that has graded nothing yet may not have touched. It is loaded here.
      def untraced_judge_supported?
        require "active_agent/providers/_base_provider"
        ActiveAgent::Providers::BaseProvider.method_defined?(:instrumentation_enabled)
      end

      # What the host's quota checker says about +owner+ asking the judge
      # about a trace (ActionAgent.quota_checker, kind USAGE_KIND): nil when
      # allowed, else the denial. A checker that raises denies: the error is
      # logged and the answer is QUOTA_CHECK_FAILED.
      #
      # @return [String, Hash, nil]
      def quota_denial(owner)
        ActionAgent.quota_denial(owner, USAGE_KIND)
      rescue StandardError => e
        Rails.logger.error("[ActionAgent] trace grading quota check failed: #{e.class}: #{e.message}")
        QUOTA_CHECK_FAILED
      end

      private

      # +value+ with every Hash's keys as sorted strings. Array order is
      # kept: the order of an evaluation's criteria is part of its version.
      def canonical(value)
        case value
        when Hash then value.map { |key, entry| [ key.to_s, canonical(entry) ] }.sort_by(&:first).to_h
        when Array then value.map { |entry| canonical(entry) }
        else value
        end
      end
    end
  end
end
