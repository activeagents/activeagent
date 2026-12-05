# frozen_string_literal: true

require "tmpdir"

module ActionAgent
  # Signed-in CLI sessions for scenario replays on a developer's own machine.
  # The CLI supplies a model turn. Rails owns the actual tools and dispatches
  # them with the same actor, approvals, transcript and sandbox as any replay.
  module LocalEvaluationRunner
    class Unavailable < StandardError; end

    LABELS = { "codex" => "OpenAI via Codex", "claude_code" => "Claude Code" }.freeze
    module_function

    def development_install?
      Rails.env.development? && !ActionAgent.multi_tenant? && ActionAgent.user_class.blank?
    end

    def options
      return [] unless development_install?

      LABELS.keys.map do |runner|
        reason = refusal(runner)
        { id: runner, available: reason.nil?, reason: reason }
      end
    end

    def refusal(runner)
      return "Local CLI runners require a single-user development dashboard" unless development_install?
      return "Set ActionAgent.sandbox_service to :local on this machine" unless CodexAuth.local_backend?

      codex = runner == "codex"
      auth = codex ? CodexAuth : ClaudeCodeAuth
      return "Set ActionAgent.#{codex ? 'codex' : 'claude_code'}_auth to :local_login" unless auth.local_login?
      # Both runners use the framework's chat message and tool-call types.
      return "Add the openai Ruby gem to the app bundle for chat message support" unless Gem.loaded_specs.key?("openai")

      login = codex ? LocalSandboxBackend.codex_login_status : LocalSandboxBackend.claude_login_status
      expected = codex ? "ChatGPT" : "claude.ai"
      return if login[:logged_in] && login[:auth_method].to_s.casecmp?(expected)

      codex ? "Sign in with ChatGPT using codex login on this machine" : "Sign in to your Claude account using claude auth login on this machine"
    end

    def ensure_available!(runner)
      raise Unavailable, "Unknown local CLI runner" unless LABELS.key?(runner)
      reason = refusal(runner)
      raise Unavailable, reason if reason
    end

    def judge_supported?(evaluation)
      development_install? && !(evaluation.scenario_suite? && ActionAgent.scenario_evaluation_adapter_resolver&.call(evaluation))
    end

    def validate_judge!(evaluation, pin = evaluation.judge_model)
      runner, model = pin.to_s.strip.split("/", 2)
      return unless model && LABELS.key?(runner)

      raise Unavailable, "Select #{runner}/local to use the signed-in judge" unless model == "local"
      ensure_available!(runner)
      unless judge_supported?(evaluation)
        raise Unavailable, "This evaluation's host adapter supplies its own judge"
      end
      if evaluation.scenario_suite? && !ActiveAgent::Evals::Judge.instance_method(:initialize).parameters.include?([ :key, :strict ])
        raise Unavailable, "Update the activeagent gem alongside actionagent to run a signed-in scenario judge"
      end
      runner
    end

    # A repeat or fix-verification request can carry the saved model spec or
    # its visible label. All forms must use the same local login.
    def normalize_selection(names)
      Array(names).map do |name|
        label = name.is_a?(Hash) ? name.with_indifferent_access[:label] : name
        runner = LABELS.key(label)
        runner && (!name.is_a?(Hash) || name.with_indifferent_access[:provider].blank?) ? "#{runner}/local" : name
      end
    end

    def validate_selection!(evaluation, names)
      normalize_selection(names).each do |name|
        provider, model = if name.is_a?(Hash)
          name.stringify_keys.values_at("provider", "model")
        else
          name.to_s.split("/", 2)
        end
        next unless LABELS.key?(provider)

        unless [ "local", LABELS[provider] ].include?(model)
          raise Unavailable, "Select #{provider}/local to use the signed-in CLI"
        end
        ensure_available!(provider)
        if ActionAgent.scenario_evaluation_adapter_resolver&.call(evaluation)
          raise Unavailable, "This evaluation runs through a custom host adapter and cannot use the local CLI replay"
        end
      end
    end

    # Scope the override to this one execution's class, including a subclass
    # of a host-defined agent. Never change the class other requests use.
    def configure(klass, runner, **options)
      require "action_agent/local_evaluation_provider"
      inherited = klass.prompt_options.to_h.slice(:messages, :instructions, :tools, :mcps, :delegations, :locals, :requires_approval,
        :max_tool_turns, :tool_choice, :response_format, :tool_observer)
      klass._prompt_provider_klass = LocalEvaluationProvider.for(runner)
      klass.prompt_options = inherited.merge(options).merge(model: LABELS.fetch(runner.to_s))
    end

    # Only the structured answer or an allowed application tool proposal is
    # consumed. CLI editing, browser, network and shell tools aren't needed.
    def turn(runner, request)
      ensure_available!(runner)
      names = Array(request[:tools]).filter_map { |tool| tool.dig(:function, :name) }
      schema = {
        type: "object", additionalProperties: false, required: %w[answer tool arguments_json], properties: {
          answer: { type: "string" }, tool: { type: "string", enum: [ "", *names ] },
          arguments_json: { type: "string" }
        }
      }
      prompt = "Act as the assistant in this application conversation. Follow its developer instructions. " \
               "Return the next assistant turn in the supplied schema. To call one of the offered application tools, " \
               "set tool to its name and arguments_json to the JSON object of arguments. To finish, set tool to an empty string " \
               "and put the user-facing reply in answer. Application tool results appear in the conversation.\n" \
               "#{JSON.generate(request.slice(:messages, :tools, :tool_choice, :response_format))}"

      Dir.mktmpdir("actionagent-eval-") do |workspace|
        argv = runner == "codex" ? codex_command(schema, workspace) : claude_command(schema)
        output = LocalSandboxBackend.new.capture_evaluation_turn(argv, prompt, workspace)
        body, usage, model = runner == "codex" ? codex_result(output, workspace) : claude_result(output)
        response(body, usage, names).merge(model ? { model: model } : {})
      end
    rescue JSON::ParserError, TypeError, KeyError
      raise Unavailable, "#{LABELS.fetch(runner)} returned an invalid structured response"
    end

    def codex_command(schema, workspace)
      schema_path = File.join(workspace, "turn.json")
      File.write(schema_path, JSON.generate(schema))
      binary = ActionAgent.codex_command.to_s
      executable = if binary.include?(File::SEPARATOR)
        File.expand_path(binary)
      else
        LocalSandboxBackend.sanitized_environment.fetch("PATH").split(File::PATH_SEPARATOR)
          .map { |directory| File.join(directory, binary) }.find { |path| File.file?(path) && File.executable?(path) }
      end
      raise Unavailable, "Codex executable is unavailable" unless executable && File.executable?(executable)
      binary = File.realpath(executable)
      # Codex can start its own filesystem helper, but a proposed model tool
      # has no read grant to the host checkout, home directory or login files.
      filesystem = %({":minimal"="read",":workspace_roots"="read",#{binary.to_json}="read"})
      flags = %w[apps plugins hooks shell_tool unified_exec multi_agent code_mode_host browser_use computer_use view_image image_generation]
      [ binary, "-a", "never", "exec", "--ephemeral", "--ignore-user-config", "--ignore-rules",
        "--skip-git-repo-check", "--cd", workspace, "--json", "--output-schema", schema_path,
        "--output-last-message", File.join(workspace, "answer.json"), "-c", 'web_search="disabled"',
        "-c", "project_doc_max_bytes=0", "-c", 'default_permissions="replay"', "-c", "permissions.replay.filesystem=#{filesystem}",
        "-c", "permissions.replay.network.enabled=false", "--enable", "skip_host_skill_discovery",
        *flags.flat_map { |feature| [ "--disable", feature ] }, "-" ]
    end

    def claude_command(schema)
      [ ActionAgent.claude_code_command.to_s, "-p", "--safe-mode", "--tools", "", "--strict-mcp-config",
        "--mcp-config", '{"mcpServers":{}}', "--permission-mode", "dontAsk", "--disable-slash-commands",
        "--no-session-persistence", "--output-format", "json", "--json-schema", schema.to_json ]
    end

    def codex_result(output, workspace)
      events = output.lines.map { |line| JSON.parse(line) }
      usage = events.reverse.find { |event| event["type"] == "turn.completed" }&.fetch("usage", nil)
      path = File.join(workspace, "answer.json")
      raise Unavailable, "Codex did not complete a model turn" unless usage && File.file?(path) && File.size(path) <= 1.megabyte

      [ JSON.parse(File.read(path)), { prompt_tokens: usage["input_tokens"], completion_tokens: usage["output_tokens"] }.compact ]
    end

    def claude_result(output)
      result = JSON.parse(output)
      raise Unavailable, "Claude Code did not complete a model turn" if result["is_error"]

      usage = result.fetch("usage", {})
      input = %w[input_tokens cache_read_input_tokens cache_creation_input_tokens].filter_map { |key| usage[key] }
      body = result["structured_output"] || JSON.parse(result.fetch("result"))
      models = result.fetch("modelUsage", {}).keys
      model = models.first if models.one?
      [ body, { prompt_tokens: (input.sum if input.any?), completion_tokens: usage["output_tokens"] }.compact, model ]
    end

    def response(body, usage, names)
      tool = body.fetch("tool")
      if tool == ""
        message = { role: "assistant", content: body.fetch("answer") }
      else
        args = body.fetch("arguments_json")
        raise Unavailable, "CLI requested an invalid application tool" unless names.include?(tool) && JSON.parse(args).is_a?(Hash)
        call = { id: SecureRandom.uuid, type: "function", function: { name: tool, arguments: args } }
        message = { role: "assistant", tool_calls: [ call ] }
      end
      { choices: [ { index: 0, message: message, finish_reason: tool == "" ? "stop" : "tool_calls" } ], usage: usage }
    end
  end
end
