# frozen_string_literal: true

require "test_helper"

class ActionAgentLocalEvaluationRunnerTest < ActiveSupport::TestCase
  Runner = ActionAgent::LocalEvaluationRunner

  class HostAgent < ActiveAgent::Base
    generate_with :mock, model: "original"

    def ask
      prompt(message: "Host class prompt", instructions: "Use the actual host action",
        tools: [ { name: "lookup", description: "Look up an entry",
          parameters: { type: "object", properties: {}, required: [] } } ])
    end

    def lookup
      { result: "Actual host result" }
    end
  end

  def evaluation
    agent = ActionAgent::Agent.create!(name: "Dev assistant", provider: "mock", model: "mock", tools: [ "ui" ])
    suite = agent.evaluations.new(name: "Dashboard", judge_kind: "rules",
      criteria: [ { key: "response_present", type: "response_present", config: {} } ])
    suite.scenarios.build(key: "welcome", prompt: "Show a welcome message", expectations: { "tools" => [ "render_ui" ] })
    suite.save!
    suite
  end

  test "repeating a report resolves the same signed-in CLI from its displayed cohort" do
    assert_equal %w[codex/local claude_code/local], Runner.normalize_selection([ "OpenAI via Codex", "Claude Code" ])
    stored = { "provider" => "codex", "model" => "OpenAI via Codex", "label" => "OpenAI via Codex" }
    assert_equal [ stored ], Runner.normalize_selection([ stored ])
    Runner::LABELS.each_key do |runner|
      klass = Class.new(ActiveAgent::Base)
      Runner.configure(klass, runner)
      assert_equal runner, klass.prompt_provider_klass.service_name
    end
  end

  test "a saved local runner selection refuses a non-development run before enqueueing" do
    suite = evaluation
    suite.update!(config: { compare_models: [ "codex/local" ] })
    assert_equal [], Runner.options
    assert_no_difference -> { suite.evaluation_runs.count } do
      assert_raises(Runner::Unavailable) { suite.run_later! }
    end
    assert_raises(Runner::Unavailable) { Runner.validate_selection!(suite, [ "claude_code/anything" ]) }
  end

  test "local login requires the runner's own subscription and a local backend" do
    Runner.stub(:development_install?, true) do
      ActionAgent::CodexAuth.stub(:local_backend?, false) do
        assert Runner.options.none? { |option| option[:available] }
      end
      ActionAgent::CodexAuth.stub(:local_backend?, true) do
        ActionAgent::CodexAuth.stub(:local_login?, true) do
          ActionAgent::LocalSandboxBackend.stub(:codex_login_status, { logged_in: true, auth_method: "API key" }) do
            assert_match(/codex login/, Runner.refusal("codex"))
          end
          ActionAgent::LocalSandboxBackend.stub(:codex_login_status, { logged_in: true, auth_method: "ChatGPT" }) do
            assert_nil Runner.refusal("codex")
          end
        end
      end
    end
  end

  test "both runners dispatch the evaluated agent's tools and preserve unpriced measured usage in the report" do
    suite = evaluation
    tool = { "tool" => "render_ui", "arguments_json" => '{"blocks":[{"type":"card","title":"Welcome"}]}', "answer" => "" }
    done = { "tool" => "", "answer" => "Welcome.", "arguments_json" => "{}" }
    calls = Hash.new(0)
    transport = lambda do |runner, request|
      names = Array(request[:tools]).map { |definition| definition.dig(:function, :name) }
      assert_includes names, "render_ui"
      assert_includes request[:messages].to_json, "Show a welcome message"
      next_turn = calls[runner].zero? ? tool : done
      assert_includes request[:messages].to_json, "rendered" if calls[runner].positive?
      calls[runner] += 1
      Runner.response(next_turn, { prompt_tokens: 30, completion_tokens: 5 }, names)
    end
    Runner.stub(:refusal, nil) do
      Runner.stub(:turn, transport) do
        run = suite.run!(models: %w[codex/local claude_code/local])
        results = run.scenario_results.order(:provider).to_a
        assert_equal %w[claude_code codex], results.map(&:provider)
        results.each do |result|
          assert_equal "passed", result.status, result.error_message
          assert_equal "Welcome.", result.output
          assert_equal [ "render_ui" ], result.tool_calls.pluck("name")
          assert_equal [ 60, 10, false, nil, "unpriced" ], [ result.input_tokens, result.output_tokens,
            result.replay_metadata["estimate_cost"], result.as_json_summary[:cost], result.as_json_summary[:cost_source] ]
          assert_equal Runner::LABELS[result.provider], result.model
          assert_predicate result.agent_run, :present?
        end
        assert_equal({ "codex" => 2, "claude_code" => 2 }, calls)
      end
    end
  end

  test "a signed-in turn uses the host class action and tools without changing its provider" do
    suite = evaluation
    suite.agent.update!(agent_class_name: HostAgent.name)
    original = HostAgent.prompt_provider_klass
    previous = ActionAgent.run_host_agent_classes
    ActionAgent.run_host_agent_classes = true
    turns = 0
    transport = lambda do |_runner, request|
      names = request.fetch(:tools).map { |tool| tool.dig(:function, :name) }
      assert_equal [ "lookup" ], names
      prompt = request.fetch(:messages).to_json
      assert_includes prompt, "Host class prompt"
      assert_includes prompt, "Use the actual host action"
      if turns.zero?
        body = { "tool" => "lookup", "arguments_json" => "{}", "answer" => "" }
      else
        assert_includes prompt, "Actual host result"
        body = { "tool" => "", "answer" => "Verified.", "arguments_json" => "{}" }
      end
      turns += 1
      Runner.response(body, { prompt_tokens: 10, completion_tokens: 2 }, names)
    end
    Runner.stub(:refusal, nil) do
      Runner.stub(:turn, transport) do
        run = suite.agent.test_execute("Invoke the host", provider_override: "codex", model_override: "OpenAI via Codex")
        assert_predicate run, :complete?, run.error_message
        assert_equal "Verified.", run.output
      end
    end
    assert_equal 2, turns
    assert_same original, HostAgent.prompt_provider_klass
  ensure
    ActionAgent.run_host_agent_classes = previous
  end

  test "signed-in local turns have no CLI shell or host integrations and account for cached Claude tokens" do
    args = Runner.claude_command({})
    assert_equal "", args.fetch(args.index("--tools") + 1)
    assert_includes args, "--safe-mode"
    assert_includes args, "--strict-mcp-config"
    message = { "tool" => "", "answer" => "Done", "arguments_json" => "{}" }
    body, usage, model = Runner.claude_result({
      structured_output: message, usage: { input_tokens: 12, cache_read_input_tokens: 3,
        cache_creation_input_tokens: 2, output_tokens: 6 }, modelUsage: { "reported-model" => {} }
    }.to_json)
    assert_equal [ message, { prompt_tokens: 17, completion_tokens: 6 }, "reported-model" ], [ body, usage, model ]
    Dir.mktmpdir do |dir|
      ActionAgent.stub(:codex_command, RbConfig.ruby) do
        command = Runner.codex_command({}, dir)
        %w[shell_tool unified_exec browser_use computer_use plugins hooks].each do |feature|
          assert_includes command.each_cons(2).to_a, [ "--disable", feature ]
        end
        assert_includes command, "permissions.replay.network.enabled=false"
        assert_includes command, "--ignore-user-config"
      end
    end
  end

  test "rejects unknown CLI tool names and malformed arguments before dispatch" do
    assert_raises(Runner::Unavailable) { Runner.response({ "tool" => "unexpected", "arguments_json" => "{}" }, {}, [ "render_ui" ]) }
    assert_raises(Runner::Unavailable) { Runner.response({ "tool" => "render_ui", "arguments_json" => "[]" }, {}, [ "render_ui" ]) }
  end
end
