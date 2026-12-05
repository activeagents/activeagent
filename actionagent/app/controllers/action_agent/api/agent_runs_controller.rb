# frozen_string_literal: true

module ActionAgent
  module Api
    class AgentRunsController < BaseController
      before_action :set_run, only: [ :show, :cancel ]

      # GET /api/runs/:id
      def show
        @run.expire_overdue_input_requests!
        @run.expire_if_lost!
        render json: {
          run: run_json(@run),
          messages: RunTranscript.messages(@run),
          agent: {
            id: @run.agent.id,
            name: @run.agent.name,
            slug: @run.agent.slug
          }
        }
      end

      # POST /api/runs/:id/cancel
      def cancel
        @run.cancel!
        render json: { run: @run.summary }
      end

      # GET /api/runs
      def index
        # Scoped to the caller's own agents: this listed (and counted) every
        # run in the database regardless of who owned it.
        # A run whose worker was lost is listed as failed, not as running.
        AgentRun.expire_lost!(AgentRun.where(agent: owner_agents))
        scope = AgentRun.includes(:agent, :pending_input_requests).with_attachments.where(agent: owner_agents).recent

        scope = scope.where(agent_id: params[:agent_id]) if params[:agent_id].present?
        scope = scope.where(status: params[:status]) if params[:status].present?

        page = integer_param(:page, default: 1)
        per_page = integer_param(:per_page, default: 20)
        total = scope.count
        runs = scope.offset((page - 1) * per_page).limit(per_page)

        render json: {
          runs: runs.map { |run| run_json(run, include_agent: true) },
          meta: {
            page: page,
            per_page: per_page,
            total: total
          }
        }
      end

      private

      def set_run
        @run = AgentRun.where(agent: owner_agents).find(params[:id])
      end

      def run_json(run, include_agent: false)
        json = {
          id: run.id,
          status: run.status,
          input_prompt: run.input_prompt,
          input_params: run.input_params,
          output: run.output,
          output_metadata: run.output_metadata,
          duration_ms: run.calculated_duration_ms,
          input_tokens: run.input_tokens,
          output_tokens: run.output_tokens,
          total_tokens: run.total_tokens,
          error_message: run.error_message,
          input_requests: run.pending_input_requests.map { |request| InputRequestSerializer.call(request) },
          trace_id: run.trace_id,
          attachments: run.attachment_manifest,
          context_id: run.context_id,
          logs: run.logs,
          started_at: run.started_at,
          completed_at: run.completed_at,
          created_at: run.created_at
        }

        if include_agent
          json[:agent] = {
            id: run.agent.id,
            name: run.agent.name,
            slug: run.agent.slug
          }
        end

        json
      end
    end
  end
end
