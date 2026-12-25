# frozen_string_literal: true

require "test_helper"

class ModelCapabilitiesTest < ActiveSupport::TestCase
  teardown { ActiveAgent::ModelCapabilities.reset! }

  test "thinking-first Claude models reject sampling params" do
    %w[claude-sonnet-5 claude-opus-5 claude-fable-5 claude-mythos-5 claude-opus-4-7 claude-opus-4-8].each do |model|
      assert_not ActiveAgent::ModelCapabilities.sampling_supported?(model), "expected #{model} to reject sampling"
    end
  end

  test "region- and provider-prefixed ids resolve to the bare model" do
    %w[eu.anthropic.claude-sonnet-5-v1:0 us.anthropic.claude-opus-5-v1:0 anthropic.claude-fable-5-v2:0 anthropic/claude-sonnet-5 openai.gpt-5 openai.gpt-6-sol openai/gpt-6-sol].each do |model|
      assert_not ActiveAgent::ModelCapabilities.sampling_supported?(model), "expected #{model} to reject sampling"
    end
    assert ActiveAgent::ModelCapabilities.sampling_supported?("eu.anthropic.claude-haiku-4-5-v1:0")
  end

  test "OpenAI reasoning models reject sampling params" do
    %w[o1 o1-mini o3-mini o4-mini gpt-5.1 gpt-5 gpt-6-astra gpt-6-sol gpt-6-luna gpt-6.1-sol gpt-6.1-terra gpt-6.2-astra gpt-6.2-sol].each do |model|
      assert_not ActiveAgent::ModelCapabilities.sampling_supported?(model), "expected #{model} to reject sampling"
    end
  end

  test "conventional models keep sampling params" do
    %w[claude-haiku-4-5 claude-sonnet-4-5 gpt-4o-mini gpt-4.1 qwen3:8b llama3.1:8b].each do |model|
      assert ActiveAgent::ModelCapabilities.sampling_supported?(model), "expected #{model} to support sampling"
    end
  end

  test "sanitize! strips only the rejected params and reports them" do
    parameters = { model: "claude-sonnet-5", temperature: 0.7, top_p: 0.9, max_tokens: 512 }

    removed = ActiveAgent::ModelCapabilities.sanitize!(parameters)

    assert_equal [ :temperature, :top_p ], removed.sort_by(&:to_s)
    assert_equal({ model: "claude-sonnet-5", max_tokens: 512 }, parameters)
  end

  test "sanitize! strips top_k for thinking-first Claude models" do
    parameters = { model: "claude-opus-4-7", top_k: 40, max_tokens: 512 }

    removed = ActiveAgent::ModelCapabilities.sanitize!(parameters)

    assert_equal [ :top_k ], removed
    assert_equal({ model: "claude-opus-4-7", max_tokens: 512 }, parameters)
  end

  test "sanitize! keeps top_k for conventional Claude models" do
    parameters = { model: "claude-haiku-4-5", top_k: 40 }

    assert_empty ActiveAgent::ModelCapabilities.sanitize!(parameters)
    assert_equal 40, parameters[:top_k]
  end

  test "sanitize! strips sampling params for GPT-6 models" do
    parameters = { model: "gpt-6-sol", temperature: 0.7, top_p: 0.9, max_tokens: 512 }

    removed = ActiveAgent::ModelCapabilities.sanitize!(parameters)

    assert_equal [ :temperature, :top_p ], removed.sort_by(&:to_s)
    assert_equal({ model: "gpt-6-sol", max_tokens: 512 }, parameters)
  end

  test "sanitize! keeps sampling params for GPT-6 models with reasoning effort none" do
    [
      { reasoning: { effort: "none" } },
      { reasoning: { effort: :none } },
      { reasoning_effort: "none" },
      { reasoning_effort: :none }
    ].each do |effort|
      %w[gpt-6-sol openai/gpt-6-luna].each do |model|
        parameters = { model: model, temperature: 0.7, top_p: 0.9, **effort }

        assert_empty ActiveAgent::ModelCapabilities.sanitize!(parameters), "expected #{effort} to keep sampling"
        assert_equal({ model: model, temperature: 0.7, top_p: 0.9, **effort }, parameters)
      end
    end
  end

  test "sanitize! strips sampling params for GPT-6 models with any other reasoning effort" do
    [
      { reasoning: { effort: "low" } },
      { reasoning: { summary: "auto" } },
      { reasoning: nil },
      { reasoning_effort: "high" },
      { reasoning_effort: nil }
    ].each do |effort|
      parameters = { model: "gpt-6-sol", temperature: 0.7, top_p: 0.9, **effort }

      assert_equal [ :temperature, :top_p ], ActiveAgent::ModelCapabilities.sanitize!(parameters), "expected #{effort} to strip sampling"
      assert_equal({ model: "gpt-6-sol", **effort }, parameters)
    end
  end

  test "reasoning effort none does not exempt models that always reject sampling" do
    parameters = { model: "o3-mini", temperature: 0.7, reasoning_effort: "none" }

    assert_equal [ :temperature ], ActiveAgent::ModelCapabilities.sanitize!(parameters)
  end

  test "sanitize! leaves conventional models untouched" do
    parameters = { model: "gpt-4o-mini", temperature: 0.7 }

    assert_empty ActiveAgent::ModelCapabilities.sanitize!(parameters)
    assert_equal 0.7, parameters[:temperature]
  end

  test "custom rules are consulted ahead of the built-ins" do
    ActiveAgent::ModelCapabilities.register(/\Ahouse-model/, unsupported: [ :temperature ])

    assert_equal [ :temperature ], ActiveAgent::ModelCapabilities.unsupported_params("house-model-2")
    parameters = { model: "house-model-2", temperature: 1.0, top_p: 0.5 }
    ActiveAgent::ModelCapabilities.sanitize!(parameters)
    assert_nil parameters[:temperature]
    assert_equal 0.5, parameters[:top_p]
  end

  test "disabling the switch passes parameters through" do
    ActiveAgent::ModelCapabilities.enabled = false
    parameters = { model: "claude-sonnet-5", temperature: 0.7 }

    assert_empty ActiveAgent::ModelCapabilities.sanitize!(parameters)
    assert_equal 0.7, parameters[:temperature]
  end

  test "prepared prompt parameters are sanitized for the configured model" do
    agent_class = Class.new(ApplicationAgent) do
      def self.name = "SanitizeProbeAgent"
      generate_with :mock, model: "claude-sonnet-5", temperature: 0.7, top_p: 0.9, max_tokens: 256

      def ping
        prompt(message: "hello")
      end
    end

    agent = agent_class.new
    agent.params = {}
    agent.process(:ping)
    parameters = agent.send(:prepare_prompt_parameters)

    assert_nil parameters[:temperature]
    assert_nil parameters[:top_p]
    assert_equal 256, parameters[:max_tokens]
    assert_equal "claude-sonnet-5", parameters[:model]
  end

  test "prepared prompt parameters keep sampling for GPT-6 with reasoning effort none" do
    agent_class = Class.new(ApplicationAgent) do
      def self.name = "SanitizeEffortNoneProbeAgent"
      generate_with :mock, model: "gpt-6-luna", temperature: 0.7, reasoning: { effort: "none" }

      def ping
        prompt(message: "hello")
      end
    end

    agent = agent_class.new
    agent.params = {}
    agent.process(:ping)
    parameters = agent.send(:prepare_prompt_parameters)

    assert_equal 0.7, parameters[:temperature]
    assert_equal({ effort: "none" }, parameters[:reasoning])
  end

  test "generation still succeeds end-to-end with stripped params" do
    agent_class = Class.new(ApplicationAgent) do
      def self.name = "SanitizeRunProbeAgent"
      generate_with :mock, model: "claude-fable-5", temperature: 0.2

      def ping
        prompt(message: "hello")
      end
    end

    response = agent_class.with({}).ping.generate_now
    assert response.message.content.present?
  end
end
