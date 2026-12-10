# frozen_string_literal: true

module ActionAgent
  module TraceGrading
    # Offers a trace that was just stored to the active policies that cover
    # it: for each, an AutoTraceEvaluationJob is enqueued, and the job does
    # the grading.
    #
    # It runs inside trace ingest, so it must never slow ingest down or make
    # it fail. It writes nothing and calls no provider. A trace with no agent
    # class costs no query, and one no active policy matches costs one
    # indexed lookup: that is all an install without a policy ever pays.
    # Whatever goes wrong is logged and swallowed. When an enqueue fails
    # (the queue backend is down, in practice), no trace is offered for
    # ENQUEUE_BACKOFF seconds, so the failure is paid for once rather than
    # once per trace.
    module Trigger
      # Seconds the trigger stands down after an enqueue failed.
      ENQUEUE_BACKOFF = 30

      class << self
        # Enqueues an AutoTraceEvaluationJob for +trace+ and each active
        # policy that grades it: the trace is eligible (Eligibility.reason),
        # the policy covers it (TraceEvaluationPolicy#covers?) and its
        # loaded counters show no cap reached (Budget.exhausted).
        #
        # Nothing is enqueued while jobs run inline, since grading would
        # then run inside ingest. On a multi-tenant install a class name can
        # belong to several tenants, so the matched policies are first
        # confirmed against their own tenant's traces, and the policies of
        # every tenant whose traces hold the trace are kept (#in_own_tenant).
        #
        # @param trace [TelemetryTrace] a stored trace, already attributed
        # @return [nil]
        def call(trace)
          # First, before any query: .matching would compare a nil class.
          return if trace.agent_class.blank?
          return if backing_off?

          policies = guarded do
            next [] unless TraceEvaluationPolicy.table_exists?

            found = TraceEvaluationPolicy.matching(trace).to_a
            next [] if found.empty?
            next [] if inline_queue?
            next [] if Eligibility.reason(trace)

            found = found.select { |policy| policy.covers?(trace) && !Budget.exhausted(policy) }
            ActionAgent.multi_tenant? ? in_own_tenant(trace, found) : found
          end
          enqueue(trace.id, policies.map(&:id)) if policies.any?
          nil
        rescue StandardError => e
          Rails.logger.warn("[ActionAgent] trace grading trigger skipped: #{e.class}: #{e.message}")
          nil
        end

        # Forgets a failed enqueue and the note about inline jobs, as a
        # process that just started would.
        def reset!
          @failed_at = nil
          @inline_noted = false
        end

        private

        # Enqueues a job for the trace and each of +policy_ids+ once every
        # transaction the caller holds open has committed, and at once when
        # none is open. A queue that defers its own enqueue to the commit
        # (enqueue_after_transaction_commit) would otherwise raise from the
        # caller's commit, after the trace was stored and out of reach of
        # any rescue here. A trace whose transaction rolls back is never
        # offered.
        #
        # The backoff is asked again when the enqueue runs: traces stored
        # in one transaction all wait for its commit, and once one of them
        # fails the rest stand down rather than each failing in turn.
        #
        # A queue that cannot take the job raises ActiveJob::EnqueueError,
        # which ActiveJob rescues onto the job and turns into a false answer
        # from perform_later, so that error counts as a failed enqueue too
        # and is logged with the queue's own message. A false answer with
        # no error is an enqueue callback that aborted the job on purpose:
        # that job is skipped, and the queue is not taken to be down.
        def enqueue(trace_id, policy_ids)
          ActiveRecord.after_all_transactions_commit do
            next if backing_off?

            policy_ids.each do |policy_id|
              job = nil
              next if AutoTraceEvaluationJob.perform_later(trace_id, policy_id) { |attempted| job = attempted }
              raise job.enqueue_error if job.enqueue_error
            rescue StandardError => e
              @failed_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
              Rails.logger.warn("[ActionAgent] trace grading enqueue failed: #{e.class}: #{e.message}")
            end
          end
        end

        # The +policies+ of every tenant whose traces hold +trace+.
        #
        # Matching already applied each policy's agent; what is left to ask
        # is whose traces this is. The policies are grouped by their
        # agent's tenant, so a trace costs one lookup per tenant with a
        # policy on its class rather than one per policy. Every tenant is
        # asked: a host's tenant scopes may overlap (a parent account whose
        # traces include its child accounts'), and then each of them grades
        # the trace with its own policies.
        def in_own_tenant(trace, policies)
          return policies if policies.empty?

          ActiveRecord::Associations::Preloader.new(records: policies, associations: { evaluation: :agent }).call
          policies = policies.select { |policy| policy.evaluation&.agent }
          owners = owners_of(policies.map { |policy| policy.evaluation.agent })
          tenants = policies.group_by { |policy| ActionAgent.tenant_for(owners[policy.evaluation.agent_id]) }
          tenants.flat_map do |tenant, held|
            ActionAgent.trace_model.for_account(tenant).exists?(id: trace.id) ? held : []
          end
        end

        # Each agent's owner by agent id, as Agent#owner reads it, in one
        # query.
        def owners_of(agents)
          association = Agent.owner_association
          owner_class = Agent.owner_class_for(association)
          return {} if owner_class.nil?

          column = :"#{association}_id"
          found = owner_class.where(id: agents.filter_map { |agent| agent[column] }.uniq).index_by(&:id)
          agents.to_h { |agent| [ agent.id, found[agent[column]] ] }
        end

        # A caller may hold a transaction open (the sample data is seeded
        # inside one). A failed statement would leave that transaction
        # unusable on PostgreSQL even though Ruby rescued the error, so the
        # work runs in a savepoint then.
        def guarded(&block)
          if TraceEvaluationPolicy.connection.transaction_open?
            TraceEvaluationPolicy.transaction(requires_new: true, &block)
          else
            block.call
          end
        end

        # Whether an enqueue failed less than ENQUEUE_BACKOFF seconds ago.
        def backing_off?
          @failed_at.present? && Process.clock_gettime(Process::CLOCK_MONOTONIC) - @failed_at < ENQUEUE_BACKOFF
        end

        # Whether grading jobs would run inline, inside ingest. Said once
        # per process in the log, since it explains why nothing is graded.
        def inline_queue?
          return false unless AutoTraceEvaluationJob.queue_adapter_name.to_s == "inline"

          unless @inline_noted
            @inline_noted = true
            Rails.logger.info("[ActionAgent] trace grading skipped: jobs run inline, so grading would run inside trace ingest")
          end
          true
        end
      end
    end
  end
end
