# frozen_string_literal: true

module ActionAgent
  # Raised as the engine loads for a configuration it cannot run with.
  class ConfigurationError < StandardError; end

  class << self
    # Table name prefix for the engine's models. The engine's own
    # migrations create `active_agent_*` tables, so the default matches.
    #
    # A host app that already owns these tables under different names (the
    # activeagents.ai platform grew them unprefixed) sets this to "" rather
    # than renaming production tables. The engine's migrations read the same
    # value, so the schema and the models never disagree.
    #
    # Defined before the engine is required on purpose: Rails' isolate_namespace
    # installs its own table_name_prefix on an on_load(:active_record) hook
    # unless the module already has one, and that hook would win over any
    # definition made afterwards.
    attr_writer :table_name_prefix

    def table_name_prefix
      global = defined?(::ActiveRecord::Base) ? ::ActiveRecord::Base.table_name_prefix : ""
      "#{global}#{@table_name_prefix ||= "active_agent_"}"
    end

    # Which keyword the installed solid_agent uses to switch has_context's
    # auto-context off: `contextable:` up to 0.1, `contextual:` from 0.2. The
    # gemspec floor admits both, and passing the wrong one raises an
    # ArgumentError deep inside a run rather than at boot — so
    # AgentExecutionService asks rather than assumes.
    #
    # Covered by test/integration/solid_agent, which runs this engine against
    # solid_agent's main branch as well as the released gem.
    def solid_agent_auto_context_keyword
      @solid_agent_auto_context_keyword ||= begin
        keywords = ::SolidAgent::HasContext::ClassMethods
          .instance_method(:has_context).parameters
          .select { |type, _| [ :key, :keyreq ].include?(type) }
          .map(&:last)

        keywords.include?(:contextual) ? :contextual : :contextable
      end
    end
  end
end

# Both are hard requirements, and both must be loaded here rather than left to
# the host app's Gemfile. Bundler.require only requires the gems an app lists
# directly, so a transitive dependency is installed and activated but never
# loaded:
#
#   * active_agent — Compatibility.install! below dereferences ::ActiveAgent at
#     load time. An app whose Gemfile happens to list actionagent first (which
#     RuboCop's Bundler/OrderedGems will produce, since it sorts before
#     activeagent) would otherwise die at Bundler.require.
#   * solid_agent — AgentExecutionService includes SolidAgent::HasContext in the
#     agent class it builds for every run, so without this every Run fails with
#     an uninitialized-constant error on any install that does not list the gem
#     itself.
require "active_agent"
require "solid_agent"

require "action_agent/version"
require "action_agent/engine"
require "action_agent/compatibility"
require "action_agent/secret_requests"

# Dashboard engine for visualizing telemetry data and managing agents.
#
# Mount the engine in your routes to access the full dashboard:
#
#   # config/routes.rb
#   mount ActionAgent::Engine => "/activeagents"
#
# The dashboard provides:
# - Agent management: Create, edit, version, and execute agents
# - Traces view: See all agent invocations with spans, timing, and token usage
# - Metrics view: Aggregate statistics and charts
# - Sandbox execution: Run agents in isolated environments
# - Session recordings: Capture and replay browser sessions
#
# = Configuration Modes
#
# == Local Mode (default)
# For self-hosted, single-tenant deployments:
#
#   ActionAgent.configure do |config|
#     config.authentication_method = ->(controller) { controller.authenticate_admin! }
#     # Sandboxes run in the in-memory mock unless the app registers a real
#     # backend (see sandbox_backends) and names it here:
#     config.sandbox_backends = { "incus" => "IncusSandboxService" }
#     config.sandbox_service = :incus
#   end
#
# == Multi-tenant Mode
# For SaaS platforms with multiple accounts:
#
#   ActionAgent.configure do |config|
#     config.multi_tenant = true
#     config.account_class = "Account"
#     config.user_class = "User"
#     config.current_account_method = :current_account
#     config.current_user_method = :current_user
#     config.authentication_method = ->(controller) { controller.authenticate_user! }
#     config.sandbox_service = :cloud_run  # Managed
#     config.use_inertia = true
#   end
#
module ActionAgent
  # What ActionAgent.claude_code_auth may be set to.
  CLAUDE_CODE_AUTH_MODES = %i[api_key local_login sandbox_login].freeze

  # What ActionAgent.codex_auth may be set to.
  CODEX_AUTH_MODES = %i[api_key local_login].freeze

  # What ActionAgent.provider_key_scope may be set to.
  PROVIDER_KEY_SCOPES = %i[organization personal_override].freeze

  # The privileged actions ActionAgent.permission_checker is asked about:
  #
  #   :manage_credentials     store, test or delete an organization provider
  #                           credential, hand the organization's to a
  #                           project's code, or store or test a member's
  #                           personal Ollama host (the subject is that
  #                           personal key); a member's other personal keys
  #                           need none
  #   :manage_github          connect, disconnect, or choose the repositories of
  #                           the GitHub connection or a GitHub App
  #                           installation; link or unlink an installation;
  #                           create a GitHub App from a manifest; read a
  #                           repository the connection has not selected
  #   :manage_api_keys        create or revoke a dashboard API key
  #   :publish_pull_request   open a pull request from a sandbox's changes
  #   :answer_input_request   answer or decline a run's request for input
  #   :manage_project_secrets set or remove a project's secrets, change the ref
  #                           they are handed to, or delete a project that has
  #                           them
  #   :take_over_browser      drive a run's browser by hand
  #   :chat_code_session      send a message to a Claude Code or Codex
  #                           conversation someone may have started (the
  #                           subject is its first session)
  #   :manage_recordings      delete a session recording
  #   :replace_scenarios      replace or merge an evaluation's scenarios
  PERMISSION_ACTIONS = %i[
    manage_credentials
    manage_github
    manage_api_keys
    publish_pull_request
    answer_input_request
    manage_project_secrets
    take_over_browser
    chat_code_session
    manage_recordings
    replace_scenarios
  ].freeze

  # The keys of a subscription, a payment method and an invoice that reach
  # the browser.
  SUBSCRIPTION_KEYS = %i[plan_name status price renews_on cancel_at_period_end manage_url].freeze
  SUBSCRIPTION_PAYMENT_METHOD_KEYS = %i[brand last4 expires].freeze
  SUBSCRIPTION_INVOICE_KEYS = %i[id date amount status url].freeze

  # How many invoices the Billing tab is handed; the host's own billing
  # page (manage_url) has the rest.
  SUBSCRIPTION_INVOICE_LIMIT = 24

  class << self
    # Deprecation warnings for this gem, routed through Rails' machinery so a
    # host app can silence or escalate them like any other.
    def deprecator
      @deprecator ||= ActiveSupport::Deprecation.new("2.0", "ActionAgent")
    end

    # Authentication method to call on controllers
    # @return [Proc, nil] A proc that receives the controller instance
    attr_accessor :authentication_method

    # Enable multi-tenant mode (requires account association)
    # @return [Boolean]
    attr_accessor :multi_tenant

    # Class name for the Account model (multi-tenant mode)
    # @return [String, nil]
    attr_accessor :account_class

    # Class name for the User model
    # @return [String, nil]
    attr_accessor :user_class

    # Method to call on controller to get current account (multi-tenant mode).
    # Only usable when the host app has mixed that method into the engine's
    # controllers; otherwise use current_account_resolver.
    # @return [Symbol, nil]
    attr_accessor :current_account_method

    # Method to call on controller to get current user. Same caveat as
    # current_account_method — see current_user_resolver.
    # @return [Symbol, nil]
    attr_accessor :current_user_method

    # Resolves the signed-in user from the controller. Preferred over
    # current_user_method: the engine's controllers are their own base
    # class, so a host app's `current_user` helper is not on them unless
    # the app deliberately put it there.
    # @return [Proc, nil]
    attr_accessor :current_user_resolver

    # Resolves the caller an agent run executes on behalf of — what reaches
    # +ActiveAgent::Base#current_user+, a SchemaTools +scope+ block, and any
    # authorization gem an agent calls from its callbacks.
    #
    # Called with the controller, so the same seam covers a browser session
    # and an MCP request. Whatever it returns is passed through untouched:
    # the engine never interprets an actor, and never widens one.
    #
    #   config.agent_actor_resolver = ->(controller) { controller.current_user }
    #
    # Unset means the dashboard's signed-in user, and, for the MCP endpoint,
    # the user who created the API key, else the key's owner — the identity
    # that authenticated the call. A host whose keys are issued per end user
    # overrides this to return that user.
    #
    # Returning nil runs the agent unattributed, which a correctly written
    # host scope reads as "no access". That is the safe direction, and it is
    # why this is never defaulted to something more privileged.
    # @return [Proc, nil]
    attr_accessor :agent_actor_resolver

    # Resolves the current tenant from the controller. See
    # current_user_resolver.
    # @return [Proc, nil]
    attr_accessor :current_account_resolver

    # The tenant whose telemetry relates to +owner+. Traces belong to
    # accounts while agents may belong to users, so the two are not always
    # the same record and a host app says how to get from one to the other.
    # @return [Proc, nil]
    attr_accessor :tenant_resolver

    # The agents an owner can reach. Defaults to the ones that owner owns.
    # A host app where those differ — the platform's agents belong to users
    # while its API keys belong to accounts — supplies its own scope.
    # @return [Proc, nil]
    attr_accessor :agent_scope_resolver

    # Custom trace model class (for host app overrides)
    # @return [String, nil]
    attr_accessor :trace_model_class

    # Enable React/Inertia frontend instead of ERB
    # @return [Boolean]
    attr_accessor :use_inertia

    # Custom layout for the dashboard
    # @return [String, nil]
    attr_accessor :layout

    # Which sandbox backend to provision with: :mock (an in-memory fake that
    # runs nothing), :local (checkouts cloned and booted as child processes
    # of the dashboard itself — see local_sandboxes_enabled), or the name of
    # a backend the host registered in sandbox_backends. An unregistered name
    # falls back to :mock with a logged warning.
    # @return [Symbol]
    attr_accessor :sandbox_service

    # Custom sandbox limits (overrides defaults)
    # @return [Hash, nil]
    attr_accessor :sandbox_limits

    # Caps on the events a browser may post to a session recording, merged
    # over RecordingEvent::DEFAULT_LIMITS. Keys:
    #
    #   batch_events      events in one batch
    #   batch_bytes       bytes in one batch's request body
    #   recording_events  events stored on one recording
    #   recording_bytes   bytes of event JSON stored on one recording
    #
    # A batch over any of them is refused and counted on the recording.
    # @return [Hash, nil]
    attr_accessor :recording_limits

    # Active Storage in the engine. The engine attaches files in a few
    # places: the files uploaded with a run (AgentRun attachments), a session
    # recording's snapshots and oversized event payloads, and a scenario
    # catalog's YAML. Three settings:
    #
    #   :auto   (the default) use Active Storage when the host app has it
    #           loaded and its tables migrated; otherwise those features keep
    #           their metadata-only form (runs refuse files, recordings keep
    #           events inline, catalogs live in the database alone).
    #   true    require it: the first engine model to load raises
    #           ConfigurationError when Active Storage is not loaded, so a
    #           host that depends on attachments finds out at boot.
    #   false   never attach, even when the host has Active Storage.
    #
    # Decided as the models load, so set it in an initializer.
    # @return [Symbol, Boolean]
    attr_accessor :active_storage

    # The Active Storage service the engine's attachments are written to, by
    # its name in config/storage.yml (`:recordings`, `:gcs`). nil, the
    # default, uses the host's default service. Rails checks the name as the
    # models load, so a misspelling fails at boot rather than on the first
    # upload.
    # @return [Symbol, String, nil]
    attr_accessor :active_storage_service

    # Whether the engine's models apply their Active Storage macros
    # (has_one_attached and friends), per +active_storage+.
    # @raise [ConfigurationError] when the option is true and Active Storage
    #   is not loaded
    # @return [Boolean]
    def active_storage_macros?(loaded: defined?(::ActiveStorage) ? true : false)
      case active_storage
      when true
        return true if loaded

        raise ConfigurationError,
          "ActionAgent.active_storage is true but Active Storage is not loaded: add `require \"active_storage/engine\"` " \
          "to config/application.rb and run `bin/rails active_storage:install`, or set the option to :auto or false"
      when false, nil then false
      else loaded
      end
    end

    # Whether an attachment can be written right now: the macros applied and
    # the blobs table migrated. Never raises, so a host that skipped
    # `rails active_storage:install` still runs agents; it just cannot
    # attach files to them.
    # @return [Boolean]
    def active_storage_available?
      return false unless active_storage_macros?

      ::ActiveStorage::Blob.table_exists?
    rescue StandardError
      false
    end

    # The options the engine's attachment macros are declared with.
    # @return [Hash]
    def attachment_options
      active_storage_service.present? ? { service: active_storage_service.to_sym } : {}
    end

    # Bearer token required in single-tenant mode by the endpoints other
    # applications post to: trace ingest (<mount>/api/traces) and published
    # evaluation reports (<mount>/api/evaluation_reports). When unset both
    # accept unauthenticated posts, so set it whenever the mount is reachable
    # beyond your own machine. Trace ingest also takes a form post, which any
    # web page open in a browser on that machine can send it; the report
    # collector takes only application/json, which a page cannot send
    # cross-site. (Multi-tenant mode authenticates per-account keys instead.)
    # @return [String, nil]
    attr_accessor :ingest_api_key

    # Concerns included into ActionAgent::ApplicationRecord as it loads, and
    # through it into every engine model. An entry is a Module or the name
    # of one. A name is resolved when the class
    # loads, so an initializer can refer to a constant the host has not
    # autoloaded yet, and a name that resolves to nothing raises NameError
    # there rather than being skipped.
    #
    #   ActionAgent.configure do |config|
    #     config.model_concerns = ["MyApp::ConnectionSwitching"]
    #   end
    #
    # The class loads after the initializers have run, so set this in an
    # initializer; a concern added later is not applied.
    # @return [Array<Module, String>]
    attr_accessor :model_concerns

    # Concerns included into ActionAgent::ApplicationController as it loads,
    # and through it into every dashboard controller: the React dashboard
    # and its JSON API, the server-rendered console and the MCP facade.
    # They are included ahead of the engine's own callbacks, so a concern's
    # before_action or around_action runs before the dashboard
    # authenticates. Entries are Modules or names, as for model_concerns.
    #
    # Not the endpoints other applications post to: Api::TracesController
    # and Api::EvaluationReportsController authenticate with a bearer token
    # and inherit ActionController::API.
    #
    #   ActionAgent.configure do |config|
    #     config.controller_concerns = ["MyApp::RequestTagging"]
    #   end
    # @return [Array<Module, String>]
    attr_accessor :controller_concerns

    # @deprecated Never consumed — dashboard controllers inherit
    #   ActionController::Base, and controller_concerns is how a host puts
    #   its own behaviour on them. Assigning it warns and stores a value
    #   nothing reads; removed in the next major.
    # @return [String]
    attr_reader :base_controller_class

    def base_controller_class=(value)
      deprecator.warn(
        "ActionAgent.base_controller_class has never been consumed and is removed in 2.0. " \
        "Set ActionAgent.controller_concerns to extend the dashboard's controllers."
      )
      @base_controller_class = value
    end

    # Called before each metered action to enforce host-app limits.
    # Receives (owner, kind) and returns nil to allow, or to deny: a message
    # String, or a Hash merged into the response so the app can surface its
    # own usage numbers. The kinds, and how a denial surfaces:
    #
    #   :execution         — an agent run; HTTP 402
    #   :trace_ingest      — a POST to <mount>/api/traces; HTTP 429
    #   :evaluation_report — a report <mount>/api/evaluation_reports would
    #                        store (never an identical retry); HTTP 429
    #   :project           — creating a project; HTTP 402, and usage is
    #                        recorded under the same kind once it exists
    #   :browser_minutes   — starting a sandbox's browser; HTTP 402
    #   :exploration       — starting the explorer on a project; HTTP 402,
    #                        and usage is recorded once for each start
    #
    # The owner of an ingest kind is the tenant the key resolved to, nil on a
    # single-tenant install.
    #
    # Unset means unlimited, which is what a self-hosted install wants.
    # @return [Proc, nil]
    attr_accessor :quota_checker

    # Decides whether the signed-in user may perform a privileged action,
    # called as (user, action, subject):
    #
    #   user    the signed-in user (the dashboard's current_user), or nil
    #   action  one of PERMISSION_ACTIONS
    #   subject the record the action applies to, unsaved when the action
    #           creates it, with its owner columns set
    #
    # A truthy answer allows and false denies. {.permitted?} describes how a
    # nil answer, an exception and a missing user are treated. A denied API
    # request gets HTTP 403, and a denied GitHub connect or callback returns
    # to Settings.
    #
    # For :answer_input_request the subject is the InputRequest, whose
    # `requested_by_id` is the id of the user the paused run acts for.
    #
    #   config.permission_checker = ->(user, action, subject) {
    #     user.present? && (user.admin? ||
    #       action == :answer_input_request && subject.requested_by_id.in?([ nil, user.id ]))
    #   }
    #
    # Unset means everyone who can reach the dashboard may do everything,
    # which is what a single-user install wants. In multi-tenant mode it means
    # every member of a tenant may do everything except answer a request for
    # input another member's run raised (InputRequest#answerable_by?), and the
    # engine logs a warning at boot (see {.warn_about_unchecked_permissions}).
    # @return [Proc, nil]
    attr_accessor :permission_checker

    # Resolves LLM provider credentials for a run. Receives
    # (owner, provider_name) and returns a Hash merged into the agent's
    # generation options (e.g. { access_token: "sk-..." } or
    # { host: "http://localhost:11434" }), or nil to fall back to the
    # dashboard's stored organization key and then the host app's
    # config/active_agent.yml.
    #
    # A resolver that declares an +actor:+ keyword (or accepts any keyword
    # with **) is also told who is acting: the user who started the run, the
    # signed-in user for the dashboard assistant and the model pickers, nil
    # for the evaluation judge and a run nobody started:
    #
    #   config.provider_credentials_resolver = ->(owner, provider, actor: nil) {
    #     owner.provider_key_for(provider)&.generation_options
    #   }
    #
    # A personal key (see provider_key_scope) is tried before the resolver,
    # so a resolver that reads the dashboard's provider_keys table by
    # provider alone has to keep to organization rows
    # (ActionAgent::ProviderKey.for_owner does).
    #
    # Unset means config/active_agent.yml is the only source, which is what
    # a self-hosted install wants. See {.provider_credentials} for how an
    # exception is treated.
    # @return [Proc, nil]
    attr_accessor :provider_credentials_resolver

    # Whether a member's own provider key may stand in for the
    # organization's. One of PROVIDER_KEY_SCOPES:
    #
    #   :organization       (default) runs use the organization's key, the
    #                       host resolver's, or config/active_agent.yml
    #   :personal_override  a member may also save a personal key per
    #                       provider in Settings, and the runs that member
    #                       starts, the dashboard assistant and the model
    #                       pickers use it before the organization's
    #
    # A personal key sends the organization's agent traffic to the member's
    # own provider account, so an install opts in. Without an account_class
    # there are no personal keys and the setting has no effect. The
    # evaluation judge, sandboxes, and Claude Code and Codex connections
    # always use organization keys. A personal Ollama host decides where the
    # server sends requests, so storing one asks permission_checker for
    # :manage_credentials.
    # @return [Symbol]
    attr_reader :provider_key_scope

    def provider_key_scope=(value)
      scope = value.nil? ? :organization : value.to_sym
      unless PROVIDER_KEY_SCOPES.include?(scope)
        raise ArgumentError, "provider_key_scope must be one of #{PROVIDER_KEY_SCOPES.join(', ')}, got #{value.inspect}"
      end

      @provider_key_scope = scope
    end

    # Lists the members of an owner for the Organization view's Team Members
    # table, answering GET <mount>/api/members. Receives (owner) and returns
    # an Array of Hashes with :id, :name, :email and :role; any other key is
    # dropped before it reaches the browser.
    #
    #   config.members_resolver = ->(account) {
    #     account.memberships.includes(:user).map { |m| { id: m.user.id, name: m.user.name, email: m.user.email, role: m.role } }
    #   }
    #
    # Unset, or when it raises (logged), the table lists the signed-in user
    # alone.
    # @return [Proc, nil]
    attr_accessor :members_resolver

    # Where the Organization view's "+ Invite Member" button links: the
    # host app's own invitation page. Unset, the button is not shown; the
    # engine has no invitations of its own.
    # @return [String, nil]
    attr_accessor :member_invite_url

    # Sandbox backends contributed by the host app, as
    # { "cloud_run" => "CloudRunService" }. The engine ships only :mock;
    # every real backend (Docker/Incus, Cloud Run, Kubernetes) lives in the
    # app that operates it, which registers it here and selects it with
    # sandbox_service.
    # @return [Hash{String => String}]
    attr_accessor :sandbox_backends

    # Whether the :local sandbox backend may run. It clones the owner's
    # repository onto the dashboard's own machine and runs its setup and
    # server as child processes — the owner's code, with the dashboard's
    # privileges — so it is for a developer's machine or a single-user
    # install. Unset, it follows the environment: on in development and
    # test, off everywhere else.
    # @return [Boolean, nil]
    attr_writer :local_sandboxes_enabled

    # Where the :local backend keeps each sandbox's checkout, logs and
    # process state (one directory per session). Unset, tmp/action_agent/sandboxes
    # under the host app.
    # @return [String, Pathname, nil]
    attr_writer :local_sandbox_root

    # How long the :local backend waits for a checkout's setup and server to
    # come up before giving up, in seconds.
    # @return [Integer]
    attr_accessor :local_sandbox_boot_timeout

    # A checkout of the browser sidecar (the repository's browser-sidecar/
    # directory) for the :local backend to run instead of the package
    # `bin/rails action_agent:browser:install` installs. For working on the
    # sidecar itself: a checkout's version is not checked against the
    # engine's. Unset, the installed package runs.
    # @return [String, Pathname, nil]
    attr_accessor :browser_sidecar_path

    # The Node.js and npm executables the browser sidecar is installed and
    # run with.
    # @return [String]
    attr_accessor :node_command, :npm_command

    # How long the :local backend waits for a browser to start, in seconds.
    # @return [Integer]
    attr_accessor :browser_start_timeout

    # Origins, besides the one a browser is started from, whose dashboard
    # pages may open its live view, such as "http://127.0.0.1:3000" when the
    # dashboard is also reached that way. A live view's WebSocket refuses
    # every other Origin.
    # @return [Array<String>]
    attr_writer :browser_live_origins

    def browser_live_origins
      Array(@browser_live_origins).map(&:to_s)
    end

    # The Claude Code executable a sandbox backend runs headless sessions
    # with. The :local backend runs it on the dashboard's machine.
    # @return [String]
    attr_accessor :claude_code_command

    # The permission mode Claude Code sessions run in. "acceptEdits" lets a
    # session edit files in the checkout and run filesystem commands; with
    # nobody to answer prompts, anything else that would ask is denied.
    # @return [String]
    attr_accessor :claude_code_permission_mode

    # A cap on agentic turns per Claude Code session (nil for Claude Code's
    # own default).
    # @return [Integer, nil]
    attr_accessor :claude_code_max_turns

    # How long a Claude Code session may run before it is stopped, in
    # seconds.
    # @return [Integer]
    attr_accessor :claude_code_timeout

    # Codex CLI sessions run with workspace-write sandboxing, and share the
    # checkout lifecycle and cancellation with Claude Code.
    attr_accessor :codex_command, :codex_timeout

    # How Codex sessions authenticate.
    #
    # :api_key (the default) runs them on the OpenAI API key the owner
    # connected in Settings -> Integrations, handed to the session as
    # CODEX_API_KEY with a Codex home of the sandbox's own. Usage is billed
    # to that key's project.
    #
    # :local_login runs `codex` on whatever login this machine's user set up
    # with `codex login` (a ChatGPT plan, or a key given to the CLI), which
    # Codex keeps under ~/.codex. The dashboard never reads, copies or
    # stores it; it only asks `codex login status` whether there is one.
    # That login is the dashboard user's own, so this works with the :local
    # sandbox backend only, and other backends refuse Codex sessions.
    # @return [Symbol] :api_key or :local_login
    attr_reader :codex_auth

    def codex_auth=(value)
      mode = value.to_s.to_sym
      unless CODEX_AUTH_MODES.include?(mode)
        raise ArgumentError, "ActionAgent.codex_auth must be :api_key or :local_login, not #{value.inspect}"
      end

      @codex_auth = mode
    end

    # How Claude Code sessions authenticate.
    #
    # :api_key (the default) runs them on the Anthropic API key the owner
    # connected in Settings -> Integrations, handed to the session as
    # ANTHROPIC_API_KEY. It is the only credential the dashboard stores:
    # Anthropic does not let third-party products collect, store or route
    # requests through Claude.ai subscription credentials
    # (https://code.claude.com/docs/en/legal-and-compliance.md).
    #
    # :local_login runs `claude` on whatever login this machine's user set up
    # with `claude /login` (or `claude auth login`), which Claude Code keeps
    # under ~/.claude or in the keychain. The dashboard never reads, copies
    # or stores it; it only asks `claude auth status` whether there is one.
    # That login is the dashboard user's own, so this works with the :local
    # sandbox backend only, and other backends refuse Claude Code sessions.
    # :sandbox_login lets a signed-in user authorize the unmodified CLI in
    # one sandbox. Its credentials remain in that sandbox's private CLI
    # config, outside the checkout, until stop/expiry/disconnect.
    # @return [Symbol] :api_key, :local_login or :sandbox_login
    attr_reader :claude_code_auth

    def claude_code_auth=(value)
      mode = value.to_s.to_sym
      unless CLAUDE_CODE_AUTH_MODES.include?(mode)
        raise ArgumentError, "ActionAgent.claude_code_auth must be :api_key, :local_login or :sandbox_login, not #{value.inspect}"
      end

      @claude_code_auth = mode
    end

    # Hosted adapters must opt in after the operator has reviewed Anthropic's
    # hosting terms. :local supports sandbox-scoped login without this flag.
    attr_accessor :claude_code_hosted_login_enabled
    attr_accessor :claude_code_login_timeout

    # Whether the dashboard may execute agents against real providers.
    # Disable to run the dashboard as a read-only observability surface.
    # @return [Boolean]
    attr_accessor :execution_enabled

    # Whether a run of an agent that mirrors a host class executes that class,
    # instead of the class the engine builds from the record's `tools` and
    # `instructions` columns.
    #
    # Off by default: it changes what a run of a mirrored agent executes, and
    # a host that has tuned its dashboard records around the dynamic runtime
    # should opt in deliberately. Dashboard-authored agents — the ones with no
    # `agent_class_name` — are unaffected either way.
    #
    # On, a mirrored agent runs its real tools, delegations and instructions,
    # so an evaluation scores the agent production runs rather than a
    # flattened copy of it.
    # @return [Boolean]
    attr_accessor :run_host_agent_classes

    # Whether the "Ask ActiveAgents" assistant is available.
    #
    # The assistant is a tool for developing and CI-ing agents: it sends
    # recorded prompts, outputs and evaluation report excerpts to a model
    # provider, which is the right trade in a development or CI workspace
    # and a decision nobody should inherit by default in production. Left
    # unset it is on in development and test only. Set it to true to run it
    # somewhere else deliberately, or false to remove it everywhere.
    # @return [Boolean, nil]
    attr_accessor :assistant_enabled

    # Whether the dashboard records a person's view of the Run Agent
    # workbench, as the browser lane of the conversation's replay. On unless
    # set to false.
    #
    # While the workbench has a conversation open, the page is recorded with
    # rrweb, each visit into a recording of its own (`source: "dashboard"`),
    # and nowhere else in the dashboard. Field values are masked. Elements
    # marked `data-aa-secret` (credential fields and displays), the CSRF
    # token and hidden inputs are recorded as blank boxes. Each batch is
    # scrubbed of the owner's stored credentials before it is kept. What the
    # page shows otherwise, the conversation included, is recorded as shown.
    #
    # Off, the dashboard loads no recorder and refuses the batches a
    # dashboard session posts. Conversations still replay from their
    # messages, model calls and tool calls.
    # @return [Boolean]
    attr_accessor :capture_dashboard_sessions

    # Resolves a host application's runner for one scenario evaluation.
    # Return nil for the engine's normal Agent#test_execute path, or a callable
    # accepting evaluation:, owner:, scenarios:, models:, on_result: and
    # returning an ActiveAgent::Evals::Report. The host runs its own agent and
    # judge and yields every result to on_result for dashboard persistence.
    # @return [Proc, nil]
    attr_accessor :scenario_evaluation_adapter_resolver

    # Whether a scenario evaluation runs as background jobs, one per
    # scenario x model (EvaluationReplayJob) followed by one to score it
    # (EvaluationJudgeJob), instead of as one job that replays the suite in
    # order. The jobs run on the :agents queue, so a run is as parallel as
    # the host's workers for that queue: a single-worker box stays
    # sequential. The last result to be scored completes the run.
    #
    # A run that drives a sandbox's browser, and a run a host adapter
    # (scenario_evaluation_adapter_resolver) replays, stay sequential: the
    # browser is one page, and the adapter owns its own scheduling.
    # Off unless set.
    # @return [Boolean]
    attr_accessor :scenario_evaluation_fan_out

    # How many answerable candidates an exploration's review pre-selects for
    # acceptance: an Integer, or a Proc called with (owner) that returns one.
    # A platform can cap a free plan's suite this way. Unset, or nil from the
    # Proc, pre-selects every answerable candidate. See
    # {.exploration_preselect_limit_for}.
    # @return [Integer, Proc, nil]
    attr_accessor :exploration_preselect_limit

    # Where the dashboard's upgrade CTAs should send people. Unset in a
    # self-hosted install, where there is nothing to upgrade, and the CTAs
    # say so instead of linking nowhere.
    # @return [String, nil]
    attr_accessor :upgrade_url

    # The host app's sign-out endpoint, which the header's "Sign out" item
    # POSTs to (with _method=delete and the CSRF token). The engine has no
    # session of its own; unset, the menu item is not shown.
    # @return [String, nil]
    attr_accessor :sign_out_path

    # Items the host app adds to the header's user menu, above "Sign out":
    # its workspace and member pages, its account settings, and for platform
    # admins its admin pages. A Proc receives the signed-in user and the
    # current owner and returns an Array of { label:, href: } Hashes (an
    # Array is used as is), so the host decides per user what to show. The
    # engine has no pages of its own to link here; unset, or when the Proc
    # raises (logged), the menu holds "Sign out" alone.
    # @return [Proc, Array<Hash>, nil]
    attr_accessor :user_menu_links

    # Where a browser is sent when it asks for a dashboard page without a
    # valid session — the host app's sign-in page. Unset, an unauthenticated
    # page request gets a minimal session-expired page instead of a bare
    # 401; API clients always get the 401.
    # @return [String, nil]
    attr_accessor :sign_in_path

    # Answers GET <mount>/api/usage — the plan meter the Organization view
    # and the Run Agents quota banner read. Receives (owner) and returns a
    # Hash in the platform's shape:
    #
    #   { runs_used: 12, runs_limit: 100, runs_remaining: 88,
    #     can_run: true, plan: "pro" }
    #
    # Unset means unlimited: the engine reports UNLIMITED_USAGE and the
    # views hide the meter.
    # @return [Proc, nil]
    attr_accessor :usage_resolver

    # Tells the dashboard which plan an owner is on, for the Billing tab in
    # Settings and the plan card on the Organization page. Receives (owner)
    # and returns a Hash, or nil for an owner with no subscription:
    #
    #   config.subscription_resolver = ->(account) {
    #     { plan_name: "Enterprise", status: "active", price: "$269/month",
    #       renews_on: account.subscription.current_period_end,
    #       cancel_at_period_end: false,
    #       manage_url: "/billing",
    #       payment_method: { brand: "Visa", last4: "4242", expires: "04/2028" },
    #       invoices: [ { id: "in_1", date: Date.new(2026, 12, 1), amount: "$269.00",
    #                     status: "paid", url: "/billing/invoices/in_1" } ] }
    #   }
    #
    # Only :plan_name is required; every other key is optional and the tab
    # leaves out what it was not given. Amounts are display strings, since
    # the host knows its currency. Dates may be Date, Time or String. Any
    # other key is dropped before it reaches the browser, and a URL that is
    # neither a path on this site nor http(s) is dropped too.
    #
    # Unset, or nil, or when it raises (logged), the dashboard shows no
    # Billing tab: the engine has no billing of its own. See
    # {.subscription_for}.
    # @return [Proc, nil]
    attr_accessor :subscription_resolver

    # What a dashboard with no usage_resolver reports: no limit, nothing
    # counted, always allowed.
    UNLIMITED_USAGE = {
      runs_used: 0, runs_limit: nil, runs_remaining: nil, can_run: true, plan: nil, unlimited: true
    }.freeze

    # Called after the dashboard performs a metered action, as
    # (owner, kind) — the counterpart to quota_checker, for host apps that
    # track usage against a plan. The kinds:
    #
    #   :execution         — each agent run
    #   :evaluation_report — each report the collector stores; an identical
    #                        retry is not counted again
    #   :browser_minutes   — each browser that stopped, with the minutes it
    #                        ran, rounded up, as a third argument
    #
    # A recorder that takes a third argument receives the quantity, and nil
    # for a kind that has none when the argument is required; one that takes
    # two is called as (owner, kind). Unset means nothing is counted.
    # @return [Proc, nil]
    attr_accessor :usage_recorder

    # Maps an ingested trace to the owner that its newly observed agents
    # belong to. Defaults to the trace's account in multi-tenant mode and to
    # nobody in single-tenant mode. A host app whose agents hang off a
    # different record (the platform's hang off the account's owning user)
    # supplies its own mapping.
    #
    # A published evaluation report's agent is placed the same way: the
    # resolver receives an unsaved trace with the publishing tenant as its
    # account, and the report's source and agent name as its service_name and
    # agent_class. In multi-tenant mode it must not return nil there.
    # @return [Proc, nil]
    attr_accessor :trace_owner_resolver

    # How long telemetry traces are kept before TraceRetentionJob prunes
    # them. A Duration applies to every trace; a callable receives each
    # owner and returns that owner's window (nil keeps everything). Unset
    # means nothing is ever deleted.
    # @return [ActiveSupport::Duration, Proc, nil]
    attr_accessor :trace_retention

    # How long a run's request for input waits for an answer. Past it, the
    # request expires and its run fails, once an answer, the request list,
    # the run's page or InputRequestExpiryJob reaches it. One day by default;
    # nil lets a request wait until it is answered or its run is cancelled.
    # @return [ActiveSupport::Duration, nil]
    attr_accessor :input_request_ttl

    # How long a claimed run stays its worker's without news from it. Each
    # claim (the execution job's, the resume job's, a synchronous test run's)
    # takes a lease this long under a token of its own, and each LLM or tool
    # call the run makes renews it. A run whose lease ran out is failed as
    # lost once its page, the run list or AgentRunExpiryJob reaches it, and a
    # worker that finishes after that has its result discarded. Nothing is
    # executed again. 30 minutes by default: one provider call longer than
    # this, with no progress in between, is taken for a lost worker. nil
    # takes no leases, as before migration 036.
    # @return [ActiveSupport::Duration, nil]
    attr_accessor :run_lease_duration

    # Whether API keys and provider credentials are encrypted at rest with
    # Active Record Encryption. On by default, which requires the host app
    # to have run `rails db:encryption:init`. Turning it off stores those
    # secrets in plain text — a deliberate downgrade, never a default.
    # @return [Boolean]
    attr_accessor :encrypt_credentials

    # The GitHub OAuth App the dashboard's "Connect GitHub" flow authorizes
    # against (Settings -> Integrations). Unset, each falls back to
    # GITHUB_CLIENT_ID / GITHUB_CLIENT_SECRET, and the dashboard offers no
    # connection when neither is present. Register the app's callback URL as
    # <mount>/api/github_connection/callback.
    # @return [String, nil]
    attr_writer :github_client_id, :github_client_secret

    # OAuth scopes requested on connect. +repo+ reaches private repositories
    # so a sandbox can clone them; narrow it to "public_repo read:user" for
    # public checkouts only.
    # @return [String]
    attr_accessor :github_oauth_scopes

    # The GitHub App checkout sandboxes get repository access through
    # (Settings -> Integrations -> Install the GitHub App). Each falls back to
    # the matching GITHUB_APP_* variable (GITHUB_APP_ID, GITHUB_APP_PRIVATE_KEY,
    # GITHUB_APP_SLUG, GITHUB_APP_CLIENT_ID, GITHUB_APP_CLIENT_SECRET), and the
    # dashboard offers no installation until all five are present. Register
    # the App with "Request user authorization (OAuth) during installation"
    # and "Redirect on update" turned on and
    # <mount>/api/github_installations/callback as its callback URL, or create
    # it from Settings with the manifest flow.
    #
    # The private key is the PEM GitHub generated for the App. A key whose
    # line breaks were written as "\n" (one line in an env file) is read with
    # real line breaks.
    # @return [String, nil]
    attr_writer :github_app_id, :github_app_private_key, :github_app_slug,
      :github_app_client_id, :github_app_client_secret

    # The secret GitHub signs the App's webhook deliveries with, which
    # POST <mount>/api/github_app/webhooks verifies. Falls back to
    # GITHUB_APP_WEBHOOK_SECRET. Not one of the settings
    # github_app_configured? needs: without it the endpoint answers 404 and
    # the dashboard learns of installation changes only when a token mint is
    # refused. Set the App's Webhook URL to <mount>/api/github_app/webhooks
    # and subscribe it to Installation and Installation repositories.
    # @return [String, nil]
    attr_writer :github_app_webhook_secret

    # MCP servers the host app itself serves or connects, appended to the
    # built-in catalog (MCPCatalog) so the MCP Services view lists them and
    # telemetry traffic attributes to them. Each entry is a hash shaped like
    # a catalog entry: +key+ and +name+ at minimum, plus any of the optional
    # fields (+description+, +transport+, +url+, +categories+, +docs_url+,
    # +first_party+); +tool_hints+ names the bare tool names that belong to
    # the server. A built-in entry keeps its key on collision.
    # @return [Array<Hash>]
    attr_accessor :mcp_catalog

    # Whether a dashboard user's own MCP server (MCPServerConfig, added on the
    # MCP Services page) may point at a loopback, private, link-local or
    # otherwise non-public address. Off by default: those servers are reached
    # from the dashboard's own network, so a URL such as
    # http://169.254.169.254/ or http://10.0.0.5/admin would let any user make
    # the dashboard call an address only it can reach. MCPHostGuard refuses
    # such a URL when it is saved, and refuses a host name that resolves to
    # one when it is called. Turn it on for local development, where the
    # server under test runs on localhost, or for a single-user install whose
    # user already has that network access.
    #
    # Host registrations (+mcp_catalog+) and checkout sandbox runtimes are the
    # host app's own configuration and are not affected.
    # @return [Boolean]
    attr_accessor :allow_private_mcp_hosts

    # Host-declared ActiveAgent::SchemaTools subclasses whose generated tools
    # are offered alongside AgentToolbox's built-ins: each generated tool is
    # individually selectable in the agent editor, dispatched by name at
    # execution, and named in an evaluation's +tools:+ expectation.
    #
    #   ActionAgent.configure do |config|
    #     config.schema_tools = [TicketTools, TaskTools, MilestoneTools]
    #   end
    #
    # Accepts classes or class-name strings; strings are resolved lazily so a
    # host can declare them from an initializer before autoloading has run.
    #
    # Leave it unset and every ActiveAgent::SchemaTools subclass found in
    # {#schema_tools_path} is offered instead — a host adds a tool by adding a
    # file, without naming it twice.
    # @return [Array<Class, String>, nil]
    attr_accessor :schema_tools

    # Whether the MCP facade (POST <mount>/mcp) offers the host's schema tools
    # directly — find_<records>, count_<records>, get_<record> — beside the
    # run_<slug> agent tools. Each call runs as the key's caller, through the
    # host's own scope, exactly as it would inside an agent run. On by
    # default: the host declared the tools; set it to false to keep them
    # reachable only through agents.
    # @return [Boolean]
    attr_accessor :mcp_schema_tools

    # Whether the MCP facade (POST <mount>/mcp) offers the dashboard's own
    # evaluation and telemetry tools — evaluations_list, evaluations_get,
    # evaluations_run, evaluation_runs_get, evaluation_runs_compare,
    # traces_search, traces_get — so a client's coding harness can run an
    # agent's evaluations and read its traces while it edits the agent. Each
    # reads under the key's owner, as the dashboard's JSON API reads under the
    # signed-in owner. On by default; set it to false to leave the facade
    # serving agents and schema tools only.
    # @return [Boolean]
    attr_accessor :mcp_dashboard_tools

    # Directory scanned for SchemaTools subclasses when {#schema_tools} is
    # unset. Relative to the host's root. Set to nil to disable discovery and
    # require an explicit declaration. Classes built at runtime with
    # +ActiveAgent::SchemaTools.define+ are discovered alongside the files
    # whatever this is set to; only an explicit {#schema_tools} list excludes
    # them.
    # @return [String, nil]
    attr_accessor :schema_tools_path

    # Value stored in polymorphic *_type columns for dashboard agents
    # (agent_memories.memorable_type, agent_contexts.contextable_type).
    # Unset means the class name. A host app whose existing rows were
    # written under its own constant sets its name here.
    # @return [String, nil]
    attr_accessor :agent_polymorphic_name

    # Returns whether multi-tenant mode is enabled.
    #
    # @return [Boolean]
    def github_client_id
      @github_client_id.presence || ENV["GITHUB_CLIENT_ID"].presence
    end

    def github_client_secret
      @github_client_secret.presence || ENV["GITHUB_CLIENT_SECRET"].presence
    end

    # Whether the GitHub OAuth flow can run on this install.
    # @return [Boolean]
    def github_oauth_configured?
      github_client_id.present? && github_client_secret.present?
    end

    def github_app_id
      (@github_app_id.presence || ENV["GITHUB_APP_ID"].presence)&.to_s
    end

    def github_app_private_key
      key = @github_app_private_key.presence || ENV["GITHUB_APP_PRIVATE_KEY"].presence
      return nil if key.nil?

      key.include?("\n") ? key : key.gsub("\\n", "\n")
    end

    def github_app_slug
      @github_app_slug.presence || ENV["GITHUB_APP_SLUG"].presence
    end

    def github_app_client_id
      @github_app_client_id.presence || ENV["GITHUB_APP_CLIENT_ID"].presence
    end

    def github_app_client_secret
      @github_app_client_secret.presence || ENV["GITHUB_APP_CLIENT_SECRET"].presence
    end

    def github_app_webhook_secret
      @github_app_webhook_secret.presence || ENV["GITHUB_APP_WEBHOOK_SECRET"].presence
    end

    # Whether the GitHub App installation flow can run on this install: every
    # github_app_* setting is present.
    # @return [Boolean]
    def github_app_configured?
      [ github_app_id, github_app_private_key, github_app_slug, github_app_client_id, github_app_client_secret ].all?(&:present?)
    end

    def multi_tenant?
      @multi_tenant == true
    end

    # Whether the MCP facade serves the host's schema tools directly.
    #
    # @return [Boolean]
    def mcp_schema_tools?
      @mcp_schema_tools != false
    end

    # Whether the MCP facade serves the dashboard's evaluation and telemetry
    # tools.
    #
    # @return [Boolean]
    def mcp_dashboard_tools?
      @mcp_dashboard_tools != false
    end

    # Returns whether agent execution is permitted.
    #
    # @return [Boolean]
    def execution_enabled?
      @execution_enabled != false
    end

    # Returns whether the dashboard records the Run Agent workbench.
    #
    # @return [Boolean]
    def capture_dashboard_sessions?
      @capture_dashboard_sessions != false
    end

    # Returns whether the dashboard assistant is available. Unconfigured, it
    # follows the environment: development and test yes, everywhere else no.
    #
    # @return [Boolean]
    def assistant_enabled?
      return @assistant_enabled == true unless @assistant_enabled.nil?

      Rails.env.local?
    end

    # Whether the :local sandbox backend may run on this install.
    # @return [Boolean]
    def local_sandboxes_enabled?
      return @local_sandboxes_enabled == true unless @local_sandboxes_enabled.nil?

      Rails.env.local?
    end

    # @return [Pathname]
    def local_sandbox_root
      Pathname.new(@local_sandbox_root.presence || Rails.root.join("tmp", "action_agent", "sandboxes"))
    end

    # Tells the host app that +owner+ performed +kind+, +quantity+ times when
    # given (see usage_recorder). Never raises: a bookkeeping failure must not
    # fail the action that was already taken.
    def record_usage(owner, kind, quantity = nil)
      return nil if usage_recorder.nil?

      usage_recorder.call(*usage_arguments(usage_recorder, owner, kind, quantity))
    rescue StandardError => e
      Rails.logger.warn("[ActionAgent] usage recording failed: #{e.message}")
      nil
    end

    # The usage meter for +owner+. Never raises: a bookkeeping failure must
    # not take the views that display it down with it.
    #
    # @return [Hash] the platform's usage shape, UNLIMITED_USAGE by default
    def usage_for(owner)
      return UNLIMITED_USAGE.dup if usage_resolver.nil?

      usage_resolver.call(owner) || UNLIMITED_USAGE.dup
    rescue StandardError => e
      Rails.logger.warn("[ActionAgent] usage lookup failed: #{e.message}")
      UNLIMITED_USAGE.dup
    end

    # The exploration_preselect_limit for +owner+, or nil for no limit. A
    # value that is not a non-negative Integer, and a Proc that raises, mean
    # no limit: the setting only trims a default selection, and the
    # reviewer can still select every candidate.
    #
    # @return [Integer, nil]
    def exploration_preselect_limit_for(owner)
      limit = exploration_preselect_limit
      limit = limit.call(owner) if limit.respond_to?(:call)
      limit.is_a?(Integer) && !limit.negative? ? limit : nil
    rescue StandardError => e
      Rails.logger.warn("[ActionAgent] exploration_preselect_limit failed: #{e.class}: #{e.message}")
      nil
    end

    # Asks the host app whether +owner+ may perform +kind+.
    #
    # @return [String, Hash, nil] denial message or payload, nil when allowed
    def quota_denial(owner, kind)
      return nil if quota_checker.nil?

      quota_checker.call(owner, kind)
    end

    # Whether +user+ may perform +action+ on +subject+, as permission_checker
    # answers. Always true when no checker is configured, in either mode.
    # Otherwise:
    #
    #   - an exception from the checker denies, and is logged
    #   - in multi-tenant mode a nil +user+ denies without asking the checker,
    #     and a nil answer denies
    #   - in single-tenant mode a nil answer allows
    #
    # @raise [ArgumentError] when +action+ is not one of PERMISSION_ACTIONS
    # @return [Boolean]
    def permitted?(user, action, subject = nil)
      unless PERMISSION_ACTIONS.include?(action)
        raise ArgumentError, "Unknown permission action #{action.inspect}; expected one of #{PERMISSION_ACTIONS.join(', ')}"
      end
      return true if permission_checker.nil?
      return false if multi_tenant? && user.nil?

      answer = begin
        permission_checker.call(user, action, subject)
      rescue StandardError => e
        Rails.logger.error("[ActionAgent] permission_checker raised for #{action}, denying: #{e.class}: #{e.message}")
        return false
      end
      return !multi_tenant? if answer.nil?

      answer ? true : false
    end

    # Logs a warning when the install is multi-tenant and has no
    # permission_checker, because every member of a tenant may then perform
    # every privileged action. The engine calls it once the host's
    # initializers have run.
    #
    # @return [Boolean] whether it warned
    def warn_about_unchecked_permissions
      return false unless multi_tenant? && permission_checker.nil?

      Rails.logger&.warn(
        "[ActionAgent] multi_tenant is on and no permission_checker is configured, so every member of a tenant " \
        "may store provider credentials, connect GitHub and create API keys. Set config.permission_checker to " \
        "restrict them."
      )
      true
    end

    # Provider options the host's provider_credentials_resolver returns for
    # +owner+, or {} when it is unset or has none. +actor+ is passed only to
    # a resolver that declares an actor: keyword or accepts **; any other is
    # called with (owner, provider).
    #
    # A resolver that raises is logged and yields {} on a single-tenant
    # install. On a multi-tenant install it raises
    # ActionAgent::ProviderCredentials::Unresolved instead, so the run
    # fails rather than generating on the platform's own credentials.
    #
    # Callers resolving what a generation runs on use
    # ActionAgent::ProviderCredentials.resolve, which also tries the
    # dashboard's stored keys.
    #
    # @return [Hash]
    def provider_credentials(owner, provider, actor: nil)
      return {} if provider_credentials_resolver.nil?

      resolver = provider_credentials_resolver
      result = if resolver_accepts_actor?(resolver)
        resolver.call(owner, provider, actor: actor)
      else
        resolver.call(owner, provider)
      end
      result || {}
    rescue StandardError => e
      if multi_tenant?
        raise ActionAgent::ProviderCredentials::Unresolved,
              "The provider_credentials_resolver failed for #{provider} (#{e.class})"
      end

      Rails.logger.warn("[ActionAgent] provider credential lookup failed: #{e.message}")
      {}
    end

    # The subscription ActionAgent.subscription_resolver reports for +owner+,
    # reduced to the keys the dashboard renders. Nil when no resolver is set,
    # it returned nothing or no plan name, or it raised (logged): the
    # dashboard then shows no billing at all. Never raises, since a billing
    # outage must not take the dashboard down with it.
    #
    # @return [Hash, nil]
    def subscription_for(owner)
      return nil if subscription_resolver.nil?

      raw = subscription_resolver.call(owner)
      return nil unless raw.respond_to?(:to_h)

      given = raw.to_h.symbolize_keys
      plan_name = given[:plan_name].to_s.strip
      return nil if plan_name.empty?

      subscription = given.slice(*SUBSCRIPTION_KEYS).merge(plan_name: plan_name)
      subscription[:renews_on] = subscription_date(subscription[:renews_on]) if subscription.key?(:renews_on)
      subscription[:manage_url] = subscription_url(subscription[:manage_url]) if subscription.key?(:manage_url)
      subscription[:cancel_at_period_end] = subscription[:cancel_at_period_end] ? true : false if subscription.key?(:cancel_at_period_end)

      if given[:payment_method].respond_to?(:to_h)
        payment_method = given[:payment_method].to_h.symbolize_keys.slice(*SUBSCRIPTION_PAYMENT_METHOD_KEYS).compact
        subscription[:payment_method] = payment_method if payment_method.any?
      end

      unless given[:invoices].nil?
        subscription[:invoices] = Array(given[:invoices]).first(SUBSCRIPTION_INVOICE_LIMIT).filter_map do |invoice|
          next unless invoice.respond_to?(:to_h)

          row = invoice.to_h.symbolize_keys.slice(*SUBSCRIPTION_INVOICE_KEYS)
          row[:date] = subscription_date(row[:date]) if row.key?(:date)
          row[:url] = subscription_url(row[:url]) if row.key?(:url)
          row.compact.presence
        end
      end

      subscription.compact
    rescue StandardError => e
      Rails.logger.warn("[ActionAgent] subscription_resolver failed: #{e.class}: #{e.message}")
      nil
    end

    # The members ActionAgent.members_resolver lists for +owner+, each
    # reduced to id, name, email and role. Nil when no resolver is set or it
    # raised (logged), so the caller can list the signed-in user instead.
    #
    # @return [Array<Hash>, nil]
    def members_for(owner)
      return nil if members_resolver.nil?

      Array(members_resolver.call(owner)).map do |member|
        member.to_h.symbolize_keys.slice(:id, :name, :email, :role)
      end
    rescue StandardError => e
      Rails.logger.warn("[ActionAgent] members_resolver failed: #{e.class}: #{e.message}")
      nil
    end

    # Returns the trace model class to use.
    #
    # @return [Class] The trace model class
    def trace_model
      if trace_model_class
        trace_model_class.constantize
      else
        ActionAgent::TelemetryTrace
      end
    end

    # The tenant +owner+ belongs to. Identity unless the host app says
    # otherwise, which is right for every single-tenant install.
    # The host's user menu items for +user+ in +owner+'s dashboard, as
    # [{ label:, href: }] with blank or malformed entries dropped. Empty when
    # user_menu_links is unset or raises, which is logged, not raised: a
    # broken menu seam must not take the dashboard down with it.
    # @return [Array<Hash{Symbol => String}>]
    def user_menu_links_for(user, owner)
      links = user_menu_links
      links = links.call(user, owner) if links.respond_to?(:call)
      Array(links).filter_map do |link|
        label = link[:label] || link["label"]
        href = link[:href] || link["href"]
        next if label.blank? || href.blank?
        next unless href.to_s.match?(%r{\A(/|https?://)})

        { label: label.to_s, href: href.to_s }
      end
    rescue StandardError => error
      Rails.logger.warn("[ActionAgent] user_menu_links failed: #{error.class}: #{error.message}")
      []
    end

    def tenant_for(owner)
      return owner if tenant_resolver.nil?

      tenant_resolver.call(owner)
    end

    # The agents +owner+ can reach.
    #
    # @return [ActiveRecord::Relation]
    def agents_for(owner)
      return agent_model.for_owner(owner) if agent_scope_resolver.nil?

      agent_scope_resolver.call(owner) || agent_model.none
    end

    # Returns the agent model class to use.
    #
    # @return [Class] The agent model class
    def agent_model
      ActionAgent::Agent
    end

    # Returns the configured owner class: the Account in multi-tenant mode,
    # the User otherwise. Nil when the host app configured neither, which
    # is the single-user self-hosted case.
    #
    # @return [Class, nil]
    def owner_class
      name = multi_tenant? ? account_class : user_class
      name&.safe_constantize
    end

    # The modules model_concerns names. ApplicationRecord reads it as it loads.
    # @return [Array<Module>]
    def model_concern_modules
      resolve_concerns(model_concerns)
    end

    # The modules controller_concerns names. ApplicationController reads it
    # as it loads.
    # @return [Array<Module>]
    def controller_concern_modules
      resolve_concerns(controller_concerns)
    end

    # Configures the dashboard.
    #
    # @yield [config] Configuration block
    def configure
      yield self
    end

    # Reset configuration to defaults
    def reset!
      @authentication_method = nil
      @multi_tenant = false
      @account_class = nil
      @user_class = nil
      @current_account_method = nil
      @current_user_method = nil
      @current_user_resolver = nil
      @current_account_resolver = nil
      @agent_scope_resolver = nil
      @tenant_resolver = nil
      @trace_model_class = nil
      @use_inertia = false
      @layout = nil
      @sandbox_service = :mock
      @sandbox_limits = nil
      @recording_limits = nil
      @active_storage = :auto
      @active_storage_service = nil
      @ingest_api_key = nil
      @base_controller_class = "ActionController::Base" # deprecated no-op
      @model_concerns = []
      @controller_concerns = []
      @quota_checker = nil
      @permission_checker = nil
      @provider_credentials_resolver = nil
      @provider_key_scope = :organization
      @members_resolver = nil
      @member_invite_url = nil
      @sandbox_backends = {}
      @local_sandboxes_enabled = nil
      @local_sandbox_root = nil
      @local_sandbox_boot_timeout = 600
      @browser_sidecar_path = nil
      @node_command = "node"
      @npm_command = "npm"
      @browser_start_timeout = 60
      @browser_live_origins = []
      @claude_code_command = "claude"
      @claude_code_permission_mode = "acceptEdits"
      @claude_code_max_turns = nil
      @claude_code_timeout = 1800
      @codex_command = "codex"
      @codex_timeout = 1800
      @codex_auth = :api_key
      @claude_code_auth = :api_key
      @claude_code_hosted_login_enabled = false
      @claude_code_login_timeout = 300
      @execution_enabled = true
      @run_host_agent_classes = false
      @assistant_enabled = nil
      @capture_dashboard_sessions = true

      @scenario_evaluation_adapter_resolver = nil
      @scenario_evaluation_fan_out = false
      @table_name_prefix = "active_agent_"
      @agent_polymorphic_name = nil
      @encrypt_credentials = true
      @input_request_ttl = 1.day
      @run_lease_duration = 30.minutes
      @github_client_id = nil
      @github_client_secret = nil
      @github_oauth_scopes = "repo read:user"
      @github_app_id = nil
      @github_app_private_key = nil
      @github_app_slug = nil
      @github_app_client_id = nil
      @github_app_client_secret = nil
      @github_app_webhook_secret = nil
      @trace_retention = nil
      @trace_owner_resolver = nil
      @usage_recorder = nil
      @usage_resolver = nil
      @subscription_resolver = nil
      @upgrade_url = nil
      @sign_out_path = nil
      @user_menu_links = nil
      @sign_in_path = nil
      @mcp_catalog = []
      @allow_private_mcp_hosts = false
      @agent_actor_resolver = nil
      @schema_tools = nil
      @schema_tools_path = "app/agent_tools"
      @mcp_schema_tools = nil
      @mcp_dashboard_tools = nil
      @exploration_preselect_limit = nil
    end

    # Host-declared schema tool classes, resolved from names and filtered to
    # those that are usable (declared a model and generated a roster).
    #
    # Resolution happens per call rather than at configure time: a host
    # declares these in an initializer, before its own classes are autoloaded.
    # @return [Array<Class>]
    def schema_tool_classes
      declared = @schema_tools.nil? ? discovered_schema_tools : Array(@schema_tools)

      declared.filter_map do |entry|
        klass = entry.is_a?(String) ? entry.safe_constantize : entry
        next unless klass.respond_to?(:tool_definitions) && klass.respond_to?(:model)
        next if klass.model.blank?
        # An anonymous class built at runtime is usable but not discoverable —
        # it would accumulate across reloads with no way to supersede itself.
        next if entry.is_a?(Class) && klass.name.blank? && @schema_tools.nil?

        klass
      end
    end

    # Every tool name generated by the declared schema tool classes.
    # @return [Array<String>]
    def schema_tool_names
      schema_tool_classes.flat_map(&:tool_names).map(&:to_s)
    end

    # SchemaTools classes on offer when {#schema_tools} is unset: the files
    # under {#schema_tools_path}, and every runtime definition in
    # +ActiveAgent::SchemaTools.registry+.
    #
    # The files are loaded before reading +descendants+: in development nothing
    # has referenced those constants yet, so the list would otherwise be empty
    # at boot and fill in only once something happened to touch them.
    # Runtime-built classes are read from the registry, never from
    # +descendants+, where every class ever built stays until collected and a
    # superseded definition would be offered beside its replacement. A runtime
    # definition for a model also supersedes a file for that model: it is the
    # more recent intent.
    # @return [Array<Class>]
    def discovered_schema_tools
      return [] unless defined?(ActiveAgent::SchemaTools)

      from_registry = ActiveAgent::SchemaTools.respond_to?(:registry) ? ActiveAgent::SchemaTools.registry.values : []
      (from_registry + file_defined_schema_tools).uniq { |klass| klass.model.name }
    end

    # The named SchemaTools subclasses under {#schema_tools_path}; none when
    # the path is unset or the directory does not exist.
    # @return [Array<Class>]
    def file_defined_schema_tools
      return [] if @schema_tools_path.blank?
      return [] unless defined?(Rails) && Rails.respond_to?(:root) && Rails.root

      root = Rails.root.join(@schema_tools_path)
      return [] unless Dir.exist?(root)

      Dir[root.join("**/*.rb")].sort.each do |path|
        require_dependency path
      rescue StandardError, ScriptError => e
        warn "[ActionAgent] could not load #{path}: #{e.class} - #{e.message}"
      end

      ActiveAgent::SchemaTools.descendants.select { |klass| klass.name.present? && !runtime_schema_tools?(klass) }
    end

    def runtime_schema_tools?(klass)
      klass.respond_to?(:runtime?) && klass.runtime?
    end

    # The schema tool class that generated +name+, or nil.
    # @return [Class, nil]
    def schema_tool_class_for(name)
      schema_tool_classes.find { |klass| klass.tool?(name) }
    end

    private

    def resolver_accepts_actor?(resolver)
      parameters = resolver.respond_to?(:parameters) ? resolver.parameters : resolver.method(:call).parameters
      parameters.any? { |type, name| type == :keyrest || (%i[key keyreq].include?(type) && name == :actor) }
    end

    def resolve_concerns(entries)
      Array(entries).map { |entry| entry.is_a?(Module) ? entry : entry.to_s.constantize }
    end

    # A subscription date as the browser reads it: ISO 8601 for a Date or a
    # Time, and the host's own wording for anything else.
    def subscription_date(value)
      case value
      when nil then nil
      when ::Time, ::DateTime then value.to_date.iso8601
      when ::Date then value.iso8601
      else value.respond_to?(:to_date) && !value.is_a?(String) ? value.to_date.iso8601 : value.to_s.presence
      end
    end

    # A link the Billing tab may render: a path on this site or an http(s)
    # URL. Anything else (javascript:, data:, a protocol-relative //host) is
    # dropped rather than handed to an href.
    def subscription_url(value)
      url = value.to_s.strip
      return nil if url.empty?
      return url if url.match?(%r{\A/(?!/)}) || url.match?(%r{\Ahttps?://}i)

      nil
    end

    # What +recorder+ is called with: the quantity when there is one and it
    # takes a third argument, nil in its place when it requires one, and
    # nothing more otherwise.
    def usage_arguments(recorder, owner, kind, quantity)
      parameters = (recorder.is_a?(Proc) || recorder.is_a?(Method) ? recorder : recorder.method(:call)).parameters
      third =
        if quantity.nil?
          parameters.count { |type, _| type == :req } >= 3
        else
          parameters.count { |type, _| %i[req opt].include?(type) } >= 3 || parameters.any? { |type, _| type == :rest }
        end
      third ? [ owner, kind, quantity ] : [ owner, kind ]
    end
  end

  # Set defaults
  reset!
end

ActionAgent::Compatibility.install!
