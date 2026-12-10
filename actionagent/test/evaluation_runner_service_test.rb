# frozen_string_literal: true

require "test_helper"

# Generation-sampling evaluations (Evaluation#run! without scenarios) score
# llm_judge criteria through EvaluationRunnerService's own judge, not through
# ActiveAgent::Evals::Judge. Its score parsing has to agree with the gem's.
class ActionAgentEvaluationRunnerServiceTest < ActiveSupport::TestCase
  def parse(content)
    ActionAgent::EvaluationRunnerService.new(nil).send(:parse_judge_score, content)
  end

  # Regression: a digit-only regex read the "9" of 9e-2 and clamped a 0.09
  # score to a perfect 1.0, passing outputs the judge had just failed.
  test "judge scores are JSON numbers, including exponent notation" do
    { '{"score": 9e-2}' => 0.09, '{"score": 5e-1}' => 0.5, '{"score": 0.7}' => 0.7,
      '{"score": -0.2}' => 0.0, '{"score": 2}' => 1.0,
      "```json\n{\"score\": 9e-2}\n```" => 0.09 }.each do |content, expected|
      assert_in_delta expected, parse(content), 0.0001, content
    end
  end

  test "the judge class is built once per service instance" do
    ActionAgent::Agent.delete_all
    agent = ActionAgent::Agent.create!(name: "Judged", provider: "openai", model: "gpt-4o-mini")
    evaluation = agent.evaluations.create!(name: "Quality", judge_kind: "llm", judge_model: "gpt-4o-mini",
                                           criteria: [ { "key" => "quality", "type" => "llm_judge" } ])
    service = ActionAgent::EvaluationRunnerService.new(evaluation)
    resolved = 0

    service.stub(:judge_provider, -> { resolved += 1; :openai }) do
      assert_same service.send(:judge_class), service.send(:judge_class)
    end

    assert_equal 1, resolved
  end

  # Resolves the judge provider with `config` standing in for the host's
  # provider config, so the test environment's own keys play no part.
  def judge_provider_for_owner(config: {})
    ActiveAgent.stub(:configuration, config) { ActionAgent::EvaluationRunnerService.judge_provider_for(nil) }
  end

  test "an owner's judge runs on the first provider with credentials, and on Ollama only after the rest" do
    ActionAgent::ProviderKey.delete_all
    assert_nil judge_provider_for_owner

    ActionAgent::ProviderKey.create!(provider: "ollama", credential: "http://localhost:11434")
    assert_equal :ollama, judge_provider_for_owner

    ActionAgent::ProviderKey.create!(provider: "openrouter", credential: "sk-or-judge")
    assert_equal :openrouter, judge_provider_for_owner

    assert_equal :openai, judge_provider_for_owner(config: { openai: { access_token: "sk-host-config" } })
    # config/active_agent.yml as the install generator writes it names the key api_key.
    assert_equal :openai, judge_provider_for_owner(config: { openai: { api_key: "sk-host-config" } })
  ensure
    ActionAgent::ProviderKey.delete_all
  end

  test "malformed or non-numeric judge scores are unscorable" do
    [ '{"score": "0.9"}', '{"score": true}', '{"score": null}', '{"score": {}}',
      '{"score": 0.9oops}', '{"score": 1e999}', '{"score": NaN}', "{}", "no json here", nil ].each do |content|
      assert_nil parse(content), content.inspect
    end
  end

  # --- cohorts and spend ------------------------------------------------------

  def sampled_agent
    ActionAgent::Agent.delete_all
    ActionAgent::Agent.create!(name: "Sampled", provider: "openai", model: "gpt-4o-mini")
  end

  def record_generation(agent, content: "A sufficiently long answer with plenty of substance in it.", model: "gpt-4o-mini",
                        provider: "openai", input_tokens: 20, output_tokens: 25, duration: 0.5)
    context = ActionAgent::AgentContext.create!(contextable: agent, agent_name: "SampledAgent", action_name: "respond")
    context.generations.create!(
      content: content, model: model, provider: provider, input_tokens: input_tokens, output_tokens: output_tokens,
      duration_seconds: duration, finish_reason: "stop"
    )
  end

  test "an empty answer can be scored with a zero minimum length" do
    agent = sampled_agent
    record_generation(agent, content: "")
    run = agent.evaluations.create!(name: "Length", judge_kind: "rules", criteria: [
      { key: "length", type: "min_length", config: { chars: 0 } }
    ]).run!

    assert_equal 0.0, run.scores.fetch("length").fetch("score")
  end

  test "negative criterion settings still produce bounded sample scores" do
    agent = sampled_agent
    record_generation(agent, content: "short", duration: 0.5, output_tokens: 2)
    run = agent.evaluations.create!(name: "Bounds", judge_kind: "rules", criteria: [
      { key: "length", type: "min_length", config: { chars: -10 } },
      { key: "time", type: "max_latency_ms", config: { ms: -100 } },
      { key: "tokens", type: "token_budget", config: { output_tokens: -1 } }
    ]).run!

    assert_equal 1.0, run.scores.fetch("length").fetch("score")
    assert_equal 0.0, run.scores.fetch("time").fetch("score")
    assert_equal 0.0, run.scores.fetch("tokens").fetch("score")
  end

  test "contains and not_contains recognize literal text as well as patterns" do
    agent = sampled_agent
    record_generation(agent, content: "Version v(2)")
    run = agent.evaluations.create!(name: "Pattern", judge_kind: "rules", criteria: [
      { key: "included", type: "contains", config: { pattern: "V(2)" } },
      { key: "excluded", type: "not_contains", config: { pattern: "V(2)" } }
    ]).run!

    assert_equal 1.0, run.scores.fetch("included").fetch("score")
    assert_equal 0.0, run.scores.fetch("excluded").fetch("score")
  end

  test "each signed-in local judge scores recorded generations without tools or API prices" do
    agent = sampled_agent
    record_generation(agent, content: "Shipping is free for this order.")
    runner = ActionAgent::LocalEvaluationRunner
    %w[codex claude_code].each do |name|
      evaluation = agent.evaluations.create!(name: "Judge with #{name}", judge_kind: "llm", judge_model: "#{name}/local",
        criteria: [ { key: "correct", type: "llm_judge", config: { prompt: "Check the shipping answer." } } ])
      seen = []
      turn = lambda do |provider, request|
        seen << provider
        assert_empty Array(request[:tools])
        assert_includes request[:messages].to_json, "Check the shipping answer."
        assert_includes request[:messages].to_json, "Shipping is free for this order."
        runner.response({ "answer" => '{"score":0.9}', "tool" => "", "arguments_json" => "{}" },
          { prompt_tokens: 23, completion_tokens: 8 }, [])
      end
      run = runner.stub(:development_install?, true) do
        runner.stub(:refusal, nil) { runner.stub(:turn, turn) { evaluation.run! } }
      end
      assert_equal [ name ], seen
      assert_equal [ "complete", 1, 0.9 ], [ run.status, run.samples_passed, run.scores.dig("correct", "score") ]
      assert_equal [ 1, 23, 8, false, nil ], run.judge_usage_meter.values_at("calls", "input_tokens", "output_tokens", "estimate_cost", "cost")
      assert_equal [ false, nil ], run.judge_usage.values_at("estimated", "cost")
      assert_equal [ name, "local_login", nil ], run.scores.fetch("_judge").values_at("provider", "model_source", "model")
      assert_equal runner::LABELS.fetch(name), run.judge_label
    end
  end

  test "a local judge cannot silently use a provider key when unavailable" do
    agent = sampled_agent
    evaluation = agent.evaluations.create!(name: "Unavailable judge", judge_kind: "llm", judge_model: "codex/local",
      criteria: [ { key: "quality", type: "llm_judge", config: { prompt: "Check quality" } } ])
    assert_raises(ActionAgent::LocalEvaluationRunner::Unavailable) { evaluation.run! }
    assert_equal "failed", evaluation.evaluation_runs.sole.status
  end

  test "records a per-model cohort summary of the sampled generations, priced as the agent's cost" do
    agent = sampled_agent
    record_generation(agent)
    record_generation(agent, content: "short", output_tokens: 2000, duration: 20)

    run = agent.evaluations.create!(
      name: "Rules", judge_kind: "rules",
      criteria: [
        { "key" => "response_present", "type" => "response_present", "config" => {} },
        { "key" => "token_budget", "type" => "token_budget", "config" => { "output_tokens" => 1000 } }
      ]
    ).run!

    cohorts = run.scores["_cohorts"]
    assert_equal [ "gpt-4o-mini" ], cohorts.keys
    cohort = cohorts["gpt-4o-mini"]
    assert_equal 2, cohort["samples"]
    # Only the first generation clears both criteria; "short" blows the budget.
    assert_equal 1, cohort["passed"]
    assert_equal "openai", cohort["provider"]
    assert_equal 40, cohort["input_tokens"]
    assert_equal 2025, cohort["output_tokens"]
    # (500ms + 20000ms) / 2
    assert_equal 10_250, cohort["avg_duration_ms"]
    assert_in_delta ActionAgent::ModelPricing.estimate(model: "gpt-4o-mini", input_tokens: 40, output_tokens: 2025), cohort["cost"], 1e-9
    # No judge was asked, so the run records no judge spend at all.
    assert_nil run.scores["_judge_usage"]
    # Metadata never leaks into the criterion average: (1.0 + 0.75) / 2.
    assert_in_delta 0.875, run.average_score, 0.001
  end

  # A generation that recorded no tokens has nothing to price
  # (ModelPricing.estimate returns nil), so its cohort's cost covers only
  # the other one.
  test "a cohort counts the samples it could price, and the run's rate is over those" do
    agent = sampled_agent
    record_generation(agent, input_tokens: 40, output_tokens: 60)
    record_generation(agent, input_tokens: 0, output_tokens: 0)

    run = agent.evaluations.create!(
      name: "Rules", judge_kind: "rules",
      criteria: [ { "key" => "response_present", "type" => "response_present", "config" => {} } ]
    ).run!

    cohort = run.scores.dig("_cohorts", "gpt-4o-mini")
    priced_cost = ActionAgent::ModelPricing.estimate(model: "gpt-4o-mini", input_tokens: 40, output_tokens: 60)
    assert_equal 2, cohort["samples"]
    assert_equal 1, cohort["priced"]
    assert_in_delta priced_cost, cohort["cost"], 1e-9

    usage = run.usage
    assert_equal 1, usage[:priced]
    assert_equal 1, usage[:unpriced]
    assert_in_delta priced_cost, usage[:per_interaction], 1e-6, "the rate is over the 1 priced sample, not both"
  end

  # A stand-in for the judge agent class: answers every prompt with the JSON
  # the call expects and reports the tokens it "spent", so the meter has
  # something to price.
  JudgeReply = Struct.new(:content, :input_tokens, :output_tokens, :model) do
    def message = Struct.new(:content).new(content)
    def usage = Struct.new(:input_tokens, :output_tokens).new(input_tokens, output_tokens)
    def generate_now = self
  end

  def fake_judge(model: "claude-opus-5")
    Class.new do
      define_singleton_method(:prompt) do |message:, instructions:|
        content = if instructions.include?("comparing model cohorts")
          { winner: "gpt-4o-mini", rationale: "Cheaper and no worse." }.to_json
        else
          { score: 0.9 }.to_json
        end
        JudgeReply.new(content, 300, 12, model)
      end
    end
  end

  test "meters the judge's calls apart from the agent's cost, by what each call was for" do
    agent = sampled_agent
    record_generation(agent)
    record_generation(agent, model: "gpt-4o", input_tokens: 50, output_tokens: 30)

    evaluation = agent.evaluations.create!(
      name: "Judged comparison", judge_kind: "llm", judge_model: "claude-opus-5",
      criteria: [ { "key" => "quality", "type" => "llm_judge", "config" => { "prompt" => "Is the answer useful?" } } ],
      config: { "compare_models" => [ "gpt-4o-mini", "gpt-4o" ] }
    )
    service = ActionAgent::EvaluationRunnerService.new(evaluation)
    run = service.stub(:judge_provider, :anthropic) do
      service.stub(:judge_class, fake_judge) { service.call }
    end

    assert run.complete?
    judge = run.scores["_judge_usage"]
    # One score per sampled generation, then the verdict across the cohorts.
    assert_equal({ "score" => 2, "verdict" => 1 }, judge["by_kind"])
    assert_equal 3, judge["calls"]
    assert_equal 900, judge["input_tokens"]
    assert_equal 36, judge["output_tokens"]
    assert_equal "claude-opus-5", judge["model"]
    assert_in_delta ActionAgent::ModelPricing.estimate(model: "claude-opus-5", input_tokens: 900, output_tokens: 36), judge["cost"], 1e-9
    assert_equal "gpt-4o-mini", run.scores.dig("_verdict", "winner")

    # The cohorts carry the agent's side, untouched by what the judge spent.
    assert_equal %w[gpt-4o gpt-4o-mini], run.scores["_cohorts"].keys.sort
    assert_in_delta ActionAgent::ModelPricing.estimate(model: "gpt-4o", input_tokens: 50, output_tokens: 30),
                    run.scores.dig("_cohorts", "gpt-4o", "cost"), 1e-9

    usage = run.usage
    assert_equal 2, usage[:samples]
    # Each cohort's cost is rounded to six places and so is their sum.
    assert_in_delta run.scores.dig("_cohorts", "gpt-4o", "cost") + run.scores.dig("_cohorts", "gpt-4o-mini", "cost"), usage[:cost], 1e-6
    assert_in_delta usage[:cost] / 2, usage[:per_interaction], 1e-6
    assert_equal judge.except("models").merge("source" => "meter", "estimated" => true, "run" => { "calls" => 1, "cost" => nil, "by_kind" => { "verdict" => 1 } }), usage[:judge]
    assert_in_delta usage[:cost] + judge["cost"], usage[:total], 1e-6
  end

  # Anthropic reports the tokens read from and written to the prompt cache
  # apart from input_tokens; the meter counts them, at the input rate.
  CachedJudgeReply = Struct.new(:content, :input_tokens, :cached_tokens, :cache_creation_tokens, :output_tokens, :model) do
    def message = Struct.new(:content).new(content)
    def usage = Struct.new(:input_tokens, :cached_tokens, :cache_creation_tokens, :output_tokens).new(input_tokens, cached_tokens, cache_creation_tokens, output_tokens)
    def generate_now = self
  end

  test "the judge meter counts cached prompt tokens on Anthropic, where input_tokens leaves them out" do
    agent = sampled_agent
    record_generation(agent)
    evaluation = agent.evaluations.create!(
      name: "Cached judge", judge_kind: "llm", judge_model: "claude-opus-5",
      criteria: [ { "key" => "quality", "type" => "llm_judge", "config" => { "prompt" => "Is the answer useful?" } } ]
    )
    judge = Class.new do
      define_singleton_method(:prompt) { |message:, instructions:| CachedJudgeReply.new({ score: 0.9 }.to_json, 100, 1_000, 200, 12, "claude-opus-5") }
    end

    service = ActionAgent::EvaluationRunnerService.new(evaluation)
    run = service.stub(:judge_provider, :anthropic) { service.stub(:judge_class, judge) { service.call } }
    assert_equal 1_300, run.scores.dig("_judge_usage", "input_tokens")

    service = ActionAgent::EvaluationRunnerService.new(evaluation)
    run = service.stub(:judge_provider, :openai) { service.stub(:judge_class, judge) { service.call } }
    assert_equal 100, run.scores.dig("_judge_usage", "input_tokens"), "OpenAI's prompt count already holds its cached tokens"
  end

  # --- telemetry criteria ------------------------------------------------------

  def report_trace(agent_class:, action:, status: "OK", duration_ms: 1_000.0, service_name: "support-desk")
    ActionAgent::TelemetryTrace.create_from_payload({
      "trace_id" => SecureRandom.hex(16), "service_name" => service_name, "environment" => "production",
      "timestamp" => Time.current.iso8601(6),
      "spans" => [ {
        "span_id" => "r1", "parent_span_id" => nil, "name" => "#{agent_class}.#{action}",
        "type" => "root", "duration_ms" => duration_ms, "status" => status,
        "attributes" => { "agent.class" => agent_class, "agent.action" => action }
      } ]
    })
  end

  def telemetry_run(agent)
    agent.evaluations.create!(
      name: "Health", judge_kind: "rules",
      criteria: [
        { "key" => "errors", "type" => "trace_error_rate", "config" => { "max_error_rate" => 10 } },
        { "key" => "latency", "type" => "trace_latency", "config" => { "max_avg_ms" => 1_000 } }
      ]
    ).run!
  end

  def reset_telemetry
    ActionAgent::Agent.delete_all
    ActionAgent::TelemetryTrace.delete_all
  end

  # An application reporting `SupportBot` registers one observed agent per
  # action under that class. `Agent#telemetry_agent_class` would name it
  # `SupportBotAgent`, which no trace carries.
  test "an observed agent's telemetry criteria score its own traces, not another action's" do
    reset_telemetry
    report_trace(agent_class: "SupportBot", action: "respond", duration_ms: 800.0)
    report_trace(agent_class: "SupportBot", action: "respond", status: "ERROR", duration_ms: 1_600.0)
    report_trace(agent_class: "SupportBot", action: "title", duration_ms: 90_000.0)
    report_trace(agent_class: "SupportBot", action: "title", status: "ERROR", duration_ms: 90_000.0)
    report_trace(agent_class: "SupportBot", action: "title", status: "ERROR", duration_ms: 90_000.0)
    respond = ActionAgent::Agent.find_by!(agent_class_name: "SupportBot", action_name: "respond")

    run = telemetry_run(respond)

    assert respond.observed?
    assert run.complete?
    errors = run.scores["errors"]
    assert_equal 2, errors["traces"], "the error rate reads the respond action's traces only"
    assert_in_delta 50.0, errors.dig("observed", "error_rate"), 0.01
    assert_in_delta 0.2, errors["score"], 0.001
    latency = run.scores["latency"]
    assert_equal 2, latency["traces"], "the latency reads the respond action's traces only"
    assert_equal 1_200, latency.dig("observed", "avg_duration_ms")
    assert_in_delta 0.833, latency["score"], 0.001
  end

  test "an observed agent's telemetry criteria read its traces ingested before registration" do
    reset_telemetry
    report_trace(agent_class: "SupportBot", action: "respond", duration_ms: 500.0)
    respond = ActionAgent::Agent.find_by!(agent_class_name: "SupportBot", action_name: "respond")
    earlier = report_trace(agent_class: "SupportBot", action: "respond", status: "ERROR", duration_ms: 1_500.0)
    other_service = report_trace(agent_class: "SupportBot", action: "respond", service_name: "billing", duration_ms: 9_000.0)
    # Unattributed, as a trace ingested before AgentRegistrar ran would be.
    [ earlier, other_service ].each { |trace| trace.update_columns(agent_id: nil) }

    run = telemetry_run(respond)

    assert_equal 2, run.scores.dig("errors", "traces"), "another service's unattributed trace is not this agent's"
    assert_equal 1, run.scores.dig("errors", "observed", "errors")
    assert_equal 1_000, run.scores.dig("latency", "observed", "avg_duration_ms")
  end

  test "an observed agent with no traces in the window is skipped under its own name" do
    reset_telemetry
    report_trace(agent_class: "SupportBot", action: "respond")
    respond = ActionAgent::Agent.find_by!(agent_class_name: "SupportBot", action_name: "respond")
    ActionAgent::TelemetryTrace.update_all(timestamp: 1.year.ago)

    errors = telemetry_run(respond).scores["errors"]

    assert errors["skipped"]
    assert_equal "No telemetry traces for SupportBot.respond in the last 168h", errors["reason"]
  end

  test "an authored agent's telemetry criteria read every trace reported under its class" do
    reset_telemetry
    authored = ActionAgent::Agent.create!(name: "Support Hub", provider: "openai", model: "gpt-4o-mini")
    report_trace(agent_class: "SupportHubAgent", action: "respond", duration_ms: 400.0)
    report_trace(agent_class: "SupportHubAgent", action: "summarize", status: "ERROR", duration_ms: 600.0)
    report_trace(agent_class: "SupportBot", action: "respond", duration_ms: 90_000.0)

    run = telemetry_run(authored)

    assert_equal 2, run.scores.dig("errors", "traces")
    assert_equal 500, run.scores.dig("latency", "observed", "avg_duration_ms")
  end

  def pinned_judge(model, config:, resolver_options: {})
    ActionAgent::ProviderKey.delete_all
    ActionAgent::Agent.delete_all
    agent = ActionAgent::Agent.create!(name: "Judged", provider: "mock", model: "mock-model")
    evaluation = agent.evaluations.create!(name: "Quality", judge_kind: "llm", judge_model: model,
      criteria: [ { "key" => "quality", "type" => "llm_judge" } ])
    service = ActionAgent::EvaluationRunnerService.new(evaluation)
    ActiveAgent.stub(:configuration, config) do
      if resolver_options.any?
        service.stub(:owner_provider_options, resolver_options) { yield service }
      else
        yield service
      end
    end
  end

  test "pinned models resolve their provider and strip only the route qualifier" do
    config = { anthropic: { access_token: "synthetic" }, openai: { access_token: "synthetic" },
               openrouter: { access_token: "synthetic" } }
    {
      "gpt-4o-mini" => [ :openai, "gpt-4o-mini" ],
      "claude-haiku-4-5" => [ :anthropic, "claude-haiku-4-5" ],
      "openai/custom-deployment" => [ :openai, "custom-deployment" ],
      "openrouter/anthropic/claude-haiku-4.5" => [ :openrouter, "anthropic/claude-haiku-4.5" ],
      "meta-llama/llama-3.3-70b-instruct" => [ :openrouter, "meta-llama/llama-3.3-70b-instruct" ],
      "custom-model" => [ :anthropic, "custom-model" ]
    }.each do |model, (provider, sent_model)|
      pinned_judge(model, config: config) do |service|
        assert_equal provider, service.judge_provider, model
        assert_equal sent_model, service.send(:judge_requested_model), model
        assert_equal sent_model, service.send(:judge_class).prompt_options[:model], model
        assert_equal provider.to_s, service.send(:judge_descriptor)["provider"]
      end
    end
  end

  test "a pin beats a credential resolver's default model without changing its endpoint" do
    pinned_judge("openai/custom-deployment", config: {},
      resolver_options: { access_token: "synthetic", model: "resolver-default", base_url: "https://gateway.example/v1" }) do |service|
      options = service.send(:judge_class).prompt_options
      assert_equal "custom-deployment", options[:model]
      assert_equal "https://gateway.example/v1", options[:base_url]
      assert_equal "custom-deployment", service.send(:judge_requested_model)
    end
  end

  test "a missing explicit or native route fails clearly rather than using another provider" do
    config = { openrouter: { access_token: "synthetic" } }
    %w[gpt-4o-mini anthropic/claude-haiku-4-5].each do |model|
      pinned_judge(model, config: config) do |service|
        error = assert_raises(ArgumentError) { service.call }
        assert_match(/No credentials for judge provider/, error.message)
        run = service.instance_variable_get(:@evaluation).evaluation_runs.last
        assert_equal "failed", run.status
        assert_equal error.message, run.error_message
      end
    end
  end

  test "a run that never asks the judge is not held to an unavailable pin" do
    pinned_judge("gpt-4o-mini", config: { anthropic: { access_token: "synthetic" } }) do |service|
      evaluation = service.instance_variable_get(:@evaluation)
      evaluation.update!(criteria: [ { "key" => "response_present", "type" => "response_present", "config" => {} } ])
      record_generation(evaluation.agent)

      run = service.call
      assert_equal "complete", run.status
      assert_nil run.scores["_judge_usage"]
    end
  end

  test "with no credentials a pinned judge still skips scoring instead of inventing a route" do
    pinned_judge("gpt-4o-mini", config: {}) do |service|
      assert_nil service.judge_provider
      assert_not service.send(:judge_available?)
    end
  end

  test "an Ollama pin resolves to the configured local host" do
    pinned_judge("ollama/llama3.2", config: {}, resolver_options: { host: "http://localhost:11434/v1" }) do |service|
      assert_equal :ollama, service.judge_provider
      assert_equal "llama3.2", service.send(:judge_requested_model)
    end
  end

  test "a pinned provider does not resolve another provider's unreadable credentials" do
    config = { openai: { access_token: "synthetic" } }
    pinned_judge("gpt-4o-mini", config: config) do |service|
      resolve = ->(name) { raise "unrelated credentials unavailable" if name == :anthropic; {} }
      service.stub(:owner_provider_options, resolve) { assert_equal :openai, service.judge_provider }
    end
  end
end
