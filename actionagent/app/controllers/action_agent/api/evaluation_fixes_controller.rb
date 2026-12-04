# frozen_string_literal: true

module ActionAgent
  module Api
    class EvaluationFixesController < BaseController
      before_action :require_owner!

      def index
        evaluation = Evaluation.where(agent: owner_agents).find(params[:evaluation_id])
        run = evaluation.evaluation_runs.find(params[:run_id])
        project = Project.for_evaluation(evaluation)
        scope = owned(SandboxSession)
        scope = scope.where(account_id: current_account.id) if current_account
        checkouts = project ? scope.where(project_id: project.id, sandbox_type: "app_runtime") : scope.none
        sessions = CodeSession.where(evaluation_run_id: run.id, sandbox_session_id: checkouts.select(:id))
          .includes(:sandbox_session, :verification_run, :previous_code_session).recent.to_a
        sandboxes = checkouts.recent.limit(20).to_a | sessions.map(&:sandbox_session)
        roots = sessions.index_with(&:fix_root)
        pulls = DraftPullRequest.where(sandbox_session_id: checkouts.select(:id), code_session_id: roots.values.map(&:id))
          .includes(:sandbox_session).recent.group_by(&:code_session_id)
        orchestrator = SandboxOrchestrator.new
        render json: {
          browser_modes: orchestrator.browser_modes,
          project: project && { id: project.id, name: project.name, repository: project.repository },
          sandboxes: sandboxes.map { |sandbox| sandbox.summary.merge(claude_login: ClaudeCodeAuth.sandbox_status(sandbox, user_id: current_user&.id)) },
          code_sessions: sessions.map do |session|
            pull = pulls[roots.fetch(session).id]&.first
            session.details(after: session.events.size).merge(pull_request: pull&.summary)
          end,
          runners: runner_options(orchestrator),
          auth_mode: ClaudeCodeAuth.mode,
          supported: orchestrator.supports?(:refresh_runtime),
          refusal: ("Link this evaluation to a checkout project before implementing a fix." unless project)
        }
      end

      private

      def runner_options(orchestrator)
        keys = owned(ProviderKey)
        { claude_code: ClaudeCodeAuth, codex: CodexAuth }.to_h do |name, auth|
          status = auth.status(keys)
          refusal = auth.backend_refusal(orchestrator)
          supported = orchestrator.supports_code_runner?(name.to_s)
          [ name, status.except(:sandboxes).merge(supported: supported && refusal.nil?, refusal: refusal) ]
        end
      end
    end
  end
end
