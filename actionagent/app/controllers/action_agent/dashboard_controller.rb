# frozen_string_literal: true

module ActionAgent
  # Serves the React dashboard.
  #
  # Every path under the mount renders this one action; routing below it
  # happens in the browser. Initial state is handed over as a JSON data
  # attribute rather than through Inertia, so the engine works in any host
  # app without adding a frontend framework to it.
  #
  # The props carry no credential, because anything that reads the page's
  # markup reads them, a session recorder included. A view that shows a key
  # fetches it from its own endpoint (Api::TelemetryKeysController).
  class DashboardController < ApplicationController
    # The session recorder's bundle, imported by the dashboard while the Run
    # Agent workbench is open.
    RECORDER_BUNDLE = "action_agent_recorder.js"

    # The React dashboard brings its own chrome, so it does not use the
    # server-rendered layout the traces views share.
    layout -> { ActionAgent.layout || "action_agent/react" }

    def index
      render "action_agent/dashboard/index", locals: { props: props }
    end

    # A shareable link to an evaluation, one of its runs, or one scenario
    # result of that run (/evaluations/:id/runs/:run_id/results/:result_id).
    # The page is the dashboard either way; what the link names is checked
    # against the caller's agents, the scope the evaluations API reads, so a
    # member of the owning account opens it and anyone else gets a 404 —
    # the same answer a link to nothing gets, so it says nothing about what
    # another account has. The dashboard still renders, and its own request
    # for the evaluation reports it unavailable. A telemetry-only install,
    # with no evaluations table, has nothing to link to either.
    def evaluation
      linked_evaluation_records
      index
    rescue ActiveRecord::RecordNotFound, ActiveRecord::StatementInvalid
      render "action_agent/dashboard/index", locals: { props: props }, status: :not_found
    end

    private

    # Raises RecordNotFound unless the evaluation is the caller's, the run
    # is one of its runs and the result one of that run's results.
    def linked_evaluation_records
      evaluation = Evaluation.joins(:agent).where(agent: owner_agents).find(params[:evaluation_id])
      return unless params[:run_id]

      run = evaluation.evaluation_runs.find(params[:run_id])
      run.scenario_results.find(params[:result_id]) if params[:result_id]
    end

    def props
      {
        user: current_user_props,
        account: current_account_props,
        initialAgents: serialize_agents(owner_agents.order(updated_at: :desc).limit(20)),
        meta: meta_props,
        mountPath: active_agent_dashboard_mount_path,
        # Billing is the host app's business; the dashboard renders no
        # subscription chrome unless it is told about one
        # (ActionAgent.subscription_resolver).
        subscription: ActionAgent.subscription_for(current_owner)
      }
    end

    def owner_agents
      ActionAgent.agents_for(current_owner)
    end

    def meta_props
      {
        activeagentVersion: ActiveAgent::VERSION,
        providers: Agent::PROVIDERS,
        presetTypes: Agent::PRESET_TYPES,
        instructionSets: Agent::INSTRUCTION_SETS,
        availableTools: Agent.available_tools,
        executionEnabled: ActionAgent.execution_enabled?,
        assistantEnabled: ActionAgent.assistant_enabled?,
        multiTenant: ActionAgent.multi_tenant?,
        upgradeUrl: ActionAgent.upgrade_url,
        memberInviteUrl: ActionAgent.member_invite_url,
        providerKeyScope: ActionAgent.provider_key_scope,
        personalProviderKeys: ProviderKey.personal_keys_enabled?,
        signOutPath: ActionAgent.sign_out_path,
        userMenuLinks: ActionAgent.user_menu_links_for(current_user, current_owner),
        # Named here rather than by the layout, so a host layout
        # (ActionAgent.layout) does not have to know about it. Nil when the
        # host turned capture off, and the dashboard then loads no recorder.
        recorderUrl: (helpers.asset_path(RECORDER_BUNDLE) if ActionAgent.capture_dashboard_sessions?)
      }
    end

    def serialize_agents(agents)
      agents = agents.to_a
      scorecards = AgentScorecard.for_agents(agents, traces: ActionAgent.trace_model.for_account(current_owner))

      agents.map do |agent|
        {
          id: agent.id,
          name: agent.name,
          slug: agent.slug,
          description: agent.description,
          provider: agent.provider,
          model: agent.model,
          status: agent.status,
          presetType: agent.preset_type,
          appearance: agent.appearance,
          versionCount: agent.version_count,
          createdAt: agent.created_at,
          updatedAt: agent.updated_at,
          stats: scorecards[agent.id]
        }
      end
    rescue ActiveRecord::StatementInvalid
      # Telemetry-only installs have the traces table but not the rest of
      # the dashboard schema; the app still boots and shows an empty list.
      []
    end

    def current_user_props
      return { name: "Guest" } unless current_user

      {
        id: current_user.id,
        name: current_user.try(:display_name) || current_user.try(:name) || current_user.try(:email_address),
        email: current_user.try(:email_address) || current_user.try(:email)
      }
    end

    def current_account_props
      return nil unless current_owner

      { id: current_owner.id, name: current_owner.try(:name) }
    end

    # Where the engine is mounted, so the React app can build API URLs
    # without assuming a path.
    def active_agent_dashboard_mount_path
      request.script_name.presence || "/"
    end
  end
end
