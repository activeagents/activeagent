# frozen_string_literal: true

module ActionAgent
  # One grade of one saved telemetry trace by one version of an evaluation.
  #
  # `source` says who asked for it: an operator ("manual") or the
  # evaluation's policy ("auto"). A trace holds at most one automatic result
  # per evaluation and one manual result per version of it, which is what
  # `identity_key` and its unique index say (.claim!).
  #
  # The version is `evaluation_digest`, kept with the `evaluation_snapshot`
  # it is the digest of (TraceGrading.digest), so a result still says what
  # scored it after the evaluation's criteria change. `trace_fingerprint`
  # identifies the spans that were graded, and `inputs` describes what they
  # held, never the content itself.
  #
  # `status` moves from pending through running to complete; `outcome` and
  # `score` are set when it completes (#derive_outcome). While a grading job
  # works on a result it holds the lease (`lease_token`, `lease_expires_at`).
  # The agent columns and `trace_received_at` are copies of the trace's own,
  # for display and for reporting by the time the trace arrived.
  #
  # A result is deleted with its trace and with its evaluation by the
  # database's foreign keys; neither model has an association to it, so an
  # install that has not created the tables never reads them.
  class TraceEvaluationResult < ApplicationRecord
    SOURCES = %w[manual auto].freeze
    STATUSES = %w[pending running complete].freeze
    OUTCOMES = %w[passed failed unscorable error].freeze
    # How much of the trace's action a result keeps. The copy is for display,
    # and the traces table holds an action of any length on a database that
    # does not bound a string column.
    AGENT_ACTION_LIMIT = 255

    belongs_to :telemetry_trace, class_name: "ActionAgent::TelemetryTrace"
    belongs_to :evaluation
    belongs_to :policy, class_name: "ActionAgent::TraceEvaluationPolicy", optional: true
    has_many :criterion_results, -> { order(:position) }, class_name: "ActionAgent::TraceEvaluationCriterionResult",
      foreign_key: :trace_evaluation_result_id, inverse_of: :result, dependent: :delete_all

    validates :source, inclusion: { in: SOURCES }
    validates :status, inclusion: { in: STATUSES }
    validates :outcome, inclusion: { in: OUTCOMES }, allow_nil: true

    # Finds or creates the result of grading +trace+ with +evaluation+ as it
    # is now. The only place a result is created.
    #
    # The row is inserted first and looked up only when the unique index
    # refuses it, so two callers asking at once get the one row. The insert
    # runs in its own transaction (a savepoint, when the caller holds one
    # open): on PostgreSQL a refused insert would otherwise leave the
    # caller's transaction unusable.
    #
    # @param trace [TelemetryTrace]
    # @param evaluation [Evaluation]
    # @param source [String] "manual" or "auto"
    # @param policy [TraceEvaluationPolicy, nil] the policy asking, for "auto"
    # @param requested_by [Object, nil] the user asking, for "manual"
    # @return [Array(TraceEvaluationResult, Boolean)] the result and whether
    #   this call created it; `[nil, false]` when the trace, the evaluation
    #   or the policy no longer exists
    def self.claim!(trace:, evaluation:, source:, policy: nil, requested_by: nil)
      digest = TraceGrading.digest(evaluation)
      identity_key = identity_key_for(source, digest)
      attributes = {
        telemetry_trace: trace, evaluation: evaluation, policy: policy, source: source.to_s, identity_key: identity_key,
        evaluation_digest: digest, evaluation_snapshot: TraceGrading.snapshot(evaluation), policy_snapshot: policy&.snapshot,
        agent_id: trace.agent_id, agent_version_id: trace.agent_version_id,
        agent_action: trace.agent_action&.first(AGENT_ACTION_LIMIT),
        trace_received_at: trace.created_at, requested_by_id: requested_by.try(:id)
      }

      [ transaction(requires_new: true) { create!(attributes) }, true ]
    rescue ActiveRecord::RecordNotUnique
      [ find_by(telemetry_trace_id: trace.id, evaluation_id: evaluation.id, identity_key: identity_key), false ]
    rescue ActiveRecord::InvalidForeignKey
      [ nil, false ]
    end

    # "auto" for the one automatic result a trace has per evaluation;
    # "manual:" and the first 16 characters of the version for a manual one.
    def self.identity_key_for(source, digest)
      source.to_s == "auto" ? "auto" : "manual:#{digest.first(16)}"
    end

    # The ids among +result_ids+ of the results holding a criterion the
    # judge may be asked about again (#retryable?), read in one statement.
    #
    # @return [Set<Integer>]
    def self.redecidable_ids(result_ids)
      redecidable_rows(TraceEvaluationCriterionResult.where(trace_evaluation_result_id: result_ids))
        .distinct.pluck(:trace_evaluation_result_id).to_set
    end

    # The criterion rows among +rows+ that may come out differently if the
    # judge is asked again: the call failed, or the judge could not be asked
    # for a reason in TraceGrading::RETRYABLE_REASONS.
    def self.redecidable_rows(rows)
      rows.where(state: "judge_error").or(rows.where(state: "unscorable", reason: TraceGrading::RETRYABLE_REASONS))
    end

    # The results that never completed, are held by no live lease and have
    # not changed for TraceGrading::LEASE: their grading job was lost, or has
    # waited in the queue that long. A claim, a release and every write of a
    # grade touch `updated_at`, so a result whose job raised and waits
    # TraceEvaluationJob::RETRY_WAIT for its next try is not among them.
    # The automatic job's sweep and a repeat grade request both enqueue
    # these again.
    def self.stalled(now = Time.current)
      where(status: %w[pending running])
        .where("lease_expires_at IS NULL OR lease_expires_at <= ?", now)
        .where(updated_at: ...(now - TraceGrading::LEASE))
    end

    def complete?
      status == "complete"
    end

    # The outcome the criterion rows add up to. Rows that are
    # not_applicable decide nothing; over the rest, the first that holds:
    #
    #   failed      a criterion failed
    #   error       the judge failed on a criterion, or a criterion of the
    #               snapshot has no row at all
    #   unscorable  a criterion could not be scored
    #   passed      every criterion that applies was scored and passed
    #
    # Read from the database, so rows another delivery wrote are counted.
    #
    # @return [String] one of OUTCOMES
    def derive_outcome
      states = stored_criterion_results.pluck(:state)
      return "failed" if states.include?("failed")
      return "error" if states.include?("judge_error") || states.size < snapshot_criteria.size
      return "unscorable" if states.include?("unscorable")

      "passed"
    end

    # Whether a grading job holds this result now.
    def lease_live?(now = Time.current)
      lease_expires_at.present? && lease_expires_at > now
    end

    # Whether grading this result again could change it:
    #
    #   - it never completed and no grading job holds it;
    #   - it completed with a criterion the judge may now be asked about (the
    #     call failed, or the judge could not be asked for a reason in
    #     TraceGrading::RETRYABLE_REASONS), and the result has judge calls
    #     left;
    #   - it is a manual result and +trace+, when given, has changed since it
    #     was graded. An automatic result grades the trace as it arrived.
    #
    # +redecidable+ is whether the result holds such a criterion, when the
    # caller already read it (.redecidable_ids); otherwise it is read here.
    def retryable?(trace: nil, redecidable: nil)
      return true if !complete? && !lease_live?
      calls_left = complete? && judge_calls < TraceGrading::MAX_JUDGE_CALLS_PER_RESULT
      return true if calls_left && (redecidable.nil? ? redecidable_criteria? : redecidable)

      trace.present? && source == "manual" && trace_changed?(trace)
    end

    # Whether +trace+ holds other spans than the ones this result graded.
    # False for a result that has not read its trace yet.
    def trace_changed?(trace)
      trace_fingerprint.present? && trace_fingerprint != TraceGrading.fingerprint(trace)
    end

    private

    # The criterion rows as stored, whatever the association has loaded.
    def stored_criterion_results
      TraceEvaluationCriterionResult.where(trace_evaluation_result_id: id)
    end

    def snapshot_criteria
      snapshot = evaluation_snapshot
      snapshot.is_a?(Hash) ? Array(snapshot["criteria"]) : []
    end

    def redecidable_criteria?
      self.class.redecidable_rows(stored_criterion_results).exists?
    end
  end
end
