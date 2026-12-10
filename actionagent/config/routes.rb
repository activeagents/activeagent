# frozen_string_literal: true

ActionAgent::Engine.routes.draw do
  # The React dashboard's entry point. Its own paths (/traces, /metrics,
  # /agents/1/edit, ...) are matched by the catch-all at the bottom of this
  # file, so deep links and the browser's back button both work wherever the
  # engine is mounted.
  root to: "dashboard#index"

  # The server-rendered console. Same data, no JavaScript — useful when the
  # bundle can't run, and the surface the dashboard shipped with before the
  # React app moved into the engine.
  scope :console do
    resources :traces, only: [ :index, :show ], controller: "traces" do
      collection do
        get :metrics
      end
    end
  end

  # The dashboard's own JSON API, read and written by the React app.
  namespace :api do
    resource :dashboard_assistant, only: [ :show, :create ], controller: "dashboard_assistant"

    # Telemetry ingestion, relative to wherever the engine is mounted:
    # <mount>/api/traces (e.g. /activeagents/api/traces at the default mount).
    # Authenticated with a bearer token, not a session.
    resources :traces, only: [ :create ]

    # The same ingest for OpenTelemetry exporters given a base endpoint
    # (OTEL_EXPORTER_OTLP_ENDPOINT=<mount>/api/otlp), which append
    # /v1/traces to it. The controller reads OTLP at either path.
    post "otlp/v1/traces", to: "traces#create"

    # The collector for evaluation reports an application ran itself
    # (ActiveAgent::Evals::Publisher), at <mount>/api/evaluation_reports.
    # Authenticated like trace ingest, with a bearer token. GET
    # <mount>/api/evaluation_reports/:run_id exports a stored run in the
    # envelope the collector takes. A run_id may hold dots, so the path has
    # no format extension.
    resources :evaluation_reports, only: [ :create ]
    get "evaluation_reports/:run_id", to: "evaluation_reports#show", as: :evaluation_report,
                                      constraints: { run_id: %r{[^/]+} }, format: false

    post "feedback", to: "feedback_ingest#create"
    get "feedback", to: "feedbacks#index"
    get "feedback/attention", to: "feedbacks#attention"

    # A JSON API has no :new or :edit forms to serve.
    resources :agents, except: [ :new, :edit ] do
      member do
        get :versions
        post :restore
        get :runs
        post :execute
        post :test
        post :duplicate
        get :export
        get :analytics
        # The Tools tab's roster: offerable tools and MCP services, each
        # with what the window recorded for it.
        get :tool_roster
        # The runner's conversation picker: this agent's persisted contexts,
        # and a fresh one to pin a first message to.
        get :conversations
        post :conversations, action: :create_conversation
        # The evaluation form's models field: the model names this agent's
        # generations were recorded under.
        get :recorded_models
      end
      collection do
        get :presets
        # The builder's roster for an agent not created yet.
        get :tool_roster, action: :new_tool_roster
      end
    end

    resources :templates, only: [ :index, :show ] do
      member do
        post :use
      end
    end

    resources :runs, controller: "agent_runs", only: [ :index, :show ] do
      member do
        post :cancel
      end
    end

    # What paused runs are waiting on a person for, and the answers that
    # resume them.
    resources :input_requests, only: [ :index ] do
      member do
        post :answer
        post :decline
      end
    end

    # Sandboxes. The engine ships the in-memory and local backends; an
    # operator registers the rest (see ActionAgent.sandbox_backends).
    resources :sandboxes, param: :id, only: [ :index, :create, :show, :destroy ] do
      collection do
        post :compare
      end
      member do
        post :run
        # A checkout's boot: its steps, a step's log, and continuing a
        # failed boot the backend kept.
        get :boot
        get :boot_log
        post :resume_boot
      end
      # Claude Code sessions in an app_runtime sandbox's checkout.
      resources :code_sessions, only: [ :index, :create, :show ] do
        member do
          post :cancel
          # Another turn of the session's conversation.
          post :messages
        end
      end
      resource :claude_login, only: [ :show, :create, :destroy ], controller: "claude_logins" do
        post :code
      end
      # The checkout's browser (SandboxBrowser), and tickets into its live view.
      resource :browser, only: [ :show, :create, :destroy ], controller: "sandbox_browsers" do
        resources :tickets, only: [ :create ], controller: "sandbox_browser_tickets"
      end

      # A pull request opened from the checkout's changes, its preview, and
      # the patch to download instead.
      resource :pull_request, only: [ :show, :create ], controller: "draft_pull_requests" do
        post :preview
        get :patch
      end
    end
    scope "evaluations/:evaluation_id/runs/:run_id/results/:result_id" do
      get :transcript, to: "evaluation_annotations#index"
      post :annotations, to: "evaluation_annotations#create"
      delete "annotations/:id", to: "evaluation_annotations#destroy"
    end
    get "evaluations/:evaluation_id/runs/:run_id/fixes", to: "evaluation_fixes#index"

    # Projects: a repository booted in a checkout sandbox and evaluated,
    # with the secrets its boot needs (names only in responses).
    resources :projects, only: [ :index, :show, :create, :update, :destroy ] do
      collection do
        get :capabilities
        get :repositories
        get :preflight
        get :discover_secrets
      end
      member do
        post :boot
        get :boot, action: :boot_status
        get :boot_log
        get :synced_agents
        patch :target
        post :run_evaluation
      end
      put :secrets, to: "project_secrets#upsert"
      resources :secrets, controller: "project_secrets", only: [ :index, :update, :destroy ], param: :name
      # The setup assistant, the requests for input waiting on the project's
      # agents, and the models the App assistant may read.
      post :setup, to: "project_setup#start"
      post "setup/claude_code", to: "project_setup#fix_with_claude_code", as: :setup_claude_code
      patch :setup, to: "project_setup#update"
      get :input_requests, to: "project_setup#input_requests"
      get :app_models, to: "project_setup#app_models"
      put :schema_tools, to: "project_setup#schema_tools"
      # The pull request that installs the engine in the repository.
      resource :install_pull_request, only: [ :show, :create ], controller: "project_install_pull_requests" do
        post :preview
        get :patch
      end

      # The explorer agent's start, and how the project's browser signs in.
      resources :explorations, controller: "project_explorations", only: [ :create ]
      resource :sign_in, controller: "project_sign_ins", only: [ :show, :update, :destroy ] do
        post :check
        post :save_browser
      end
    end

    # Explorations: candidate scenarios found by walking a project's app,
    # reviewed and accepted into its evaluation (see Exploration).
    resources :explorations, only: [ :index, :show, :create ] do
      member do
        post :accept
        post :stop
        patch "candidates/:candidate_id", action: :update_candidate, as: :candidate
      end
    end

    # Tool inventory — auto-detected from the tool roster each generation
    # request offered, telemetry tool spans, and solid_agent records.
    resources :tools, only: [ :index ]

    # MCP services — detected servers unioned with the default catalog
    # (MCPCatalog), plus on-demand sandbox provisioning. Keys are catalog
    # slugs like "sequential-thinking", so the id segment allows dashes.
    resources :mcp_servers, only: [ :index, :show ], id: /[^\/]+/ do
      member do
        post :launch
      end
    end

    # The caller's own remote MCP servers, enabled on agents as
    # "custom:<id>". Header values are write-only; test runs tools/list.
    resources :mcp_server_configs, only: [ :index, :create, :update, :destroy ] do
      post :test, on: :member
    end

    resources :instance_tiers, only: [ :index, :show ] do
      collection do
        get :recommend
        get :pricing
      end
    end

    # create is the Run Agent workbench's recording of a conversation.
    resources :session_recordings, only: [ :index, :show, :create, :destroy ] do
      member do
        # A recorder holding the recording's ingest token posts its events
        # here without a dashboard session; any other post is a dashboard
        # session's, checked for forgery like the rest of the API.
        post :events, to: "recording_event_ingest#create",
          constraints: ->(request) { request.authorization.to_s.match?(/\ABearer\s/i) }
        post :events, action: :create_events
        get :events
        get :timeline
        get :actions
        get "snapshot/:action_id", action: :snapshot, as: :snapshot
        post :export
        post :handoff
        post :record_action
        post :complete, action: :complete_session
      end
      collection do
        get :recent
        post :start_user_session
      end
    end

    # The sessions a caller can replay, and the timeline of a conversation,
    # a run or an evaluation scenario's replay, with or without a recording.
    get "sessions", to: "sessions#index", as: :sessions
    get "sessions/:kind/:id/timeline", to: "sessions#timeline", as: :session_timeline,
      constraints: { kind: /context|run|scenario_result/ }

    resource :analytics, only: [], controller: "analytics" do
      get "/", action: :index
    end

    # Reading traces is the same path as ingesting them, separated by verb:
    # POST is the SDK's authenticated-by-token ingest above, GET is the
    # dashboard's session-authenticated read.
    resources :traces, only: [ :index, :show ], controller: "trace_reports", as: :trace_reports
    # The signed-in user's own good/bad mark on a trace.
    put "traces/:trace_id/review", to: "trace_reviews#update", as: :trace_review
    delete "traces/:trace_id/review", to: "trace_reviews#destroy"
    # One saved trace graded with one evaluation, by the trace's record id.
    get "traces/:trace_id/evaluations", to: "trace_evaluations#index", constraints: { trace_id: /\d+/ }
    post "traces/:trace_id/evaluations", to: "trace_evaluations#create", constraints: { trace_id: /\d+/ }
    get "trace_evaluations", to: "trace_evaluations#report"
    get "trace_evaluations/:id", to: "trace_evaluations#show", constraints: { id: /\d+/ }
    post "trace_evaluations/:id/retry", to: "trace_evaluations#retry", constraints: { id: /\d+/ }
    resource :metrics, only: [ :show ], controller: "metrics"

    # Conversations (contexts, messages, generations) behind Interactions.
    # The runner edits a conversation in place — seeds, fixes or drops a
    # turn — so the next run sees exactly the history it should.
    resources :interactions, only: [ :index, :show ] do
      resources :messages, only: [ :create, :update, :destroy ], controller: "interaction_messages"
    end

    # Agent output evaluations. A scenario suite also manages its scenarios
    # here, and exposes each run's per-scenario, per-model results.
    resources :evaluations, only: [ :index, :show, :create, :update, :destroy ] do
      member do
        post :run
        get "runs/:run_id", action: :show_run, as: :run_result
        get "runs/:run_id/report", action: :run_report, as: :run_report
        get :scenarios
        put :scenarios, action: :replace_scenarios
        patch "scenarios/:scenario_id", action: :update_scenario, as: :scenario
        delete "scenarios/:scenario_id", action: :destroy_scenario
      end
    end

    # An evaluation's judge checked against the people who rated its agent's
    # traces, and the reworded criteria that check proposes.
    get "evaluations/:evaluation_id/calibration", to: "evaluation_calibrations#show", as: :evaluation_calibration
    post "evaluations/:evaluation_id/calibration", to: "evaluation_calibrations#create"
    post "evaluations/:evaluation_id/calibration/apply", to: "evaluation_calibrations#apply"
    # An evaluation's standing order to grade its agent's incoming traces.
    get "evaluations/:evaluation_id/trace_policy", to: "trace_evaluation_policies#show", as: :evaluation_trace_policy
    put "evaluations/:evaluation_id/trace_policy", to: "trace_evaluation_policies#update"

    # Scenario catalogs: YAML catalogs of scenarios (products, sets), imported
    # from a document, a file or a connected repository, exported as YAML,
    # synced to Active Storage, and run one set at a time as an evaluation.
    # The dashboard's Scenarios page edits them entry by entry
    # (ScenarioCatalogEntriesController) and previews an import before it
    # is applied.
    resources :scenario_catalogs, only: [ :index, :show, :create, :update, :destroy ] do
      post :preview, on: :collection
      member do
        get :export
        post :sync
        post "sets/:set_id/run", action: :run_set, as: :run_set
        post "sets/:set_id/materialize", action: :materialize_set, as: :materialize_set
      end
    end
    scope "scenario_catalogs/:id", controller: "scenario_catalog_entries", as: :scenario_catalog do
      post "products", action: :create_product, as: :products
      patch "products/:product_id", action: :update_product, as: :product
      delete "products/:product_id", action: :destroy_product
      post "products/:product_id/sets", action: :create_set, as: :product_sets
      patch "sets/:set_id", action: :update_set, as: :set
      delete "sets/:set_id", action: :destroy_set
      post "sets/:set_id/scenarios", action: :create_scenario, as: :set_scenarios
      patch "sets/:set_id/scenarios/:scenario_id", action: :update_scenario, as: :set_scenario
      delete "sets/:set_id/scenarios/:scenario_id", action: :destroy_scenario
    end

    # Credentials: dashboard API keys (token shown once on create) and the
    # owner's own LLM provider credentials, both encrypted at rest.
    resources :api_keys, only: [ :index, :create, :destroy ]
    resources :provider_keys, only: [ :index, :create, :destroy ], param: :provider do
      # Reachability + model list for host-based providers (Ollama), for a
      # submitted or the stored host. Read-only.
      post :test, on: :collection
    end

    # The owner's GitHub connection: the OAuth web flow (connect redirects to
    # GitHub, which returns to callback) and the repositories it makes
    # available to checkout sandboxes.
    resource :github_connection, only: [ :show, :update, :destroy ], controller: "github_connections" do
      get :repositories
      get :connect
      get :callback
    end

    # The owner's GitHub App installations: install sends the admin to GitHub,
    # which returns to callback; each installation's repositories are chosen
    # with PATCH, and DELETE unlinks one (the App stays installed on GitHub).
    resources :github_installations, only: [ :index, :update, :destroy ] do
      collection do
        get :install
        get :callback
      end
      member do
        get :repositories
      end
    end

    # The GitHub App's webhook deliveries. Authenticated by GitHub's
    # signature (github_app_webhook_secret), not a session; the App's
    # Webhook URL is <mount>/api/github_app/webhooks.
    post "github_app/webhooks", to: "github_app_webhooks#create", as: :github_app_webhooks

    # Creating the GitHub App from a manifest on a self-hosted dashboard.
    resource :github_app_manifest, only: [ :create ] do
      get :callback
    end

    # Model catalogs for the agent builder (Ollama queried live from the
    # configured host; hosted providers curated).
    resources :provider_models, only: [ :index ]

    # The plan meter the Organization view and the Run Agents quota banner
    # read. The engine meters nothing itself: a host that tracks usage
    # against a plan answers through ActionAgent.usage_resolver, and a bare
    # mount reports unlimited rather than 404.
    resource :usage, only: [ :show ], controller: "usage"

    # The Organization view's Team Members table. The host lists them
    # through ActionAgent.members_resolver; without one it is the signed-in
    # user alone.
    resources :members, only: [ :index ]

    # The owner's trace ingest key, read by the Organization view.
    resource :telemetry_key, only: [ :show ], controller: "telemetry_keys"
  end

  # The account's agents presented as an authenticated MCP server (tools +
  # agent:// resources) over Streamable HTTP JSON-RPC. Authenticated with a
  # dashboard API key rather than a session, so it sits outside the api
  # namespace's session-authenticated controllers.
  post "mcp", to: "api/mcp#create"
  match "mcp", to: ->(_env) { [ 405, { "Allow" => "POST" }, [] ] },
    via: [ :get, :delete ],
    constraints: ->(request) { request.delete? || !request.format.html? }

  # MCP Streamable HTTP (2025-03-26): a client MAY open the server-to-client
  # SSE stream with GET, and ends a session with DELETE. This facade offers
  # no stream and keeps no sessions, so both answer 405 with Allow: POST —
  # the clean "not offered" signal SDK clients expect, instead of the
  # dashboard's HTML page parsed as an event stream. A browser's GET (Accept
  # prefers HTML) is the MCP Services view's deep link, and falls through to
  # the catch-all below like any other client-side route.
  match "mcp", to: "api/mcp#unsupported", via: [ :get, :delete ],
    constraints: ->(request) { request.delete? || !ActionAgent::Engine.html_request?(request) }

  # The frame the session player runs in, holding the replay bundle and no
  # data. See SessionPlayerController.
  get "session_player", to: "session_player#show", as: :session_player

  # Shareable evaluation links: an evaluation, one of its runs, or one
  # scenario result of a run. The React app reads these paths like any other
  # client-side route; they are matched here first so the page itself is
  # checked against the caller's scope, and a link to an evaluation outside
  # it answers 404 whether or not the evaluation exists.
  get "evaluations/:evaluation_id(/runs/:run_id(/results/:result_id))", to: "dashboard#evaluation",
    as: :evaluation_link, format: false,
    constraints: { evaluation_id: /\d+/, run_id: /\d+/, result_id: /\d+/ }

  # Older report bookmarks open the same scoped run.
  get "evaluations/:evaluation_id/runs/:run_id/report", to: "dashboard#evaluation", format: false,
    constraints: { evaluation_id: /\d+/, run_id: /\d+/ }

  # Everything else under the mount is a client-side route: render the
  # dashboard and let the browser resolve it. Anchored last so it can only
  # ever catch what the routes above did not, and refuses /api paths so a
  # mistyped endpoint answers as an API would rather than returning a page.
  get "*path", to: "dashboard#index", constraints: ->(request) { !request.path.include?("/api/") }
end
