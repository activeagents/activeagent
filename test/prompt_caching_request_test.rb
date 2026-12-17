# frozen_string_literal: true

require "test_helper"
require "ruby_llm"
require_relative "providers/ruby_llm/ruby_llm_helper"

# The requests a RubyLLM chat sends once ActiveAgent::PromptCaching has set
# its instructions. Everything below the HTTP call is real ruby_llm, so each
# test asserts on the body the provider's API receives, on ruby_llm 1.x and
# 2.x alike.
class PromptCachingRequestTest < ActiveSupport::TestCase
  include WebMock::API
  include RubyLLMHelper

  ANTHROPIC_ENDPOINT = "https://api.anthropic.com/v1/messages"
  OPENROUTER_ENDPOINT = "https://openrouter.ai/api/v1/chat/completions"
  OPENAI_ENDPOINT = "https://api.openai.com/v1/chat/completions"

  BREAKPOINT = { "type" => "ephemeral" }.freeze
  PARTS = [ "Refund policy.", "Open tickets." ].freeze

  setup do
    @original_keys = RubyLLM.config.openai_api_key, RubyLLM.config.anthropic_api_key, RubyLLM.config.openrouter_api_key
    if RubyLLM.config.respond_to?(:openai_protocol)
      @original_openai_protocol = RubyLLM.config.openai_protocol
      RubyLLM.config.openai_protocol = :chat_completions
    end
    RubyLLM.configure do |config|
      config.openai_api_key = "test-openai-key"
      config.anthropic_api_key = "test-anthropic-key"
      config.openrouter_api_key = "test-openrouter-key"
    end
  end

  teardown do
    RubyLLM.config.openai_api_key, RubyLLM.config.anthropic_api_key, RubyLLM.config.openrouter_api_key = @original_keys
    RubyLLM.config.openai_protocol = @original_openai_protocol if RubyLLM.config.respond_to?(:openai_protocol)
  end

  test "Anthropic receives system blocks ending in breakpoints and a breakpoint for the conversation" do
    sent = request_body(ANTHROPIC_ENDPOINT, anthropic_reply, provider: :anthropic, model: "claude-haiku-4-5")

    assert_equal [
      { "type" => "text", "text" => "Refund policy.", "cache_control" => BREAKPOINT },
      { "type" => "text", "text" => "\n\nOpen tickets.", "cache_control" => BREAKPOINT }
    ], sent["system"]
    assert_equal BREAKPOINT, sent["cache_control"]
  end

  test "OpenRouter receives an Anthropic model's instructions as content parts ending in breakpoints, and no breakpoint of its own" do
    sent = request_body(OPENROUTER_ENDPOINT, completion_reply, provider: :openrouter, model: "anthropic/claude-haiku-4.5")

    assert_equal [
      { "type" => "text", "text" => "Refund policy.", "cache_control" => BREAKPOINT },
      { "type" => "text", "text" => "\n\nOpen tickets.", "cache_control" => BREAKPOINT }
    ], instruction_messages(sent).flat_map { |message| message["content"] }
    assert_not sent.key?("cache_control"), "the request carries no breakpoint of its own"
  end

  test "OpenRouter receives another vendor's model's instructions as plain text" do
    sent = request_body(OPENROUTER_ENDPOINT, completion_reply, provider: :openrouter, model: "openai/gpt-4o-mini")

    assert_equal [ "Refund policy.\n\nOpen tickets." ], instruction_messages(sent).map { |message| message["content"] }
    assert_not_includes sent.to_json, "cache_control"
  end

  test "OpenAI receives the instructions as plain text and no breakpoint" do
    sent = request_body(OPENAI_ENDPOINT, completion_reply, provider: :openai, model: "gpt-4o-mini")

    assert_equal [ "Refund policy.\n\nOpen tickets." ], instruction_messages(sent).map { |message| message["content"] }
    assert_not_includes sent.to_json, "cache_control"
  end

  test "OpenAI receives what a chat given the same text directly sends" do
    helped = request_body(OPENAI_ENDPOINT, completion_reply, provider: :openai, model: "gpt-4o-mini")
    direct = request_body(OPENAI_ENDPOINT, completion_reply, provider: :openai, model: "gpt-4o-mini") do |chat|
      chat.with_instructions(PARTS.join("\n\n"))
    end

    assert_equal direct, helped
  end

  private

  # Asks a chat on `model` one question and returns the body it sent. The
  # chat is set up by the block, or by PromptCaching when none is given.
  def request_body(endpoint, reply, provider:, model:)
    bodies = []
    stub_request(:post, endpoint).to_return do |request|
      bodies << JSON.parse(request.body)
      { status: 200, headers: { "Content-Type" => "application/json" }, body: reply.to_json }
    end

    chat = RubyLLM.chat(model: model, provider: provider, assume_model_exists: true)
    if block_given?
      yield chat
    else
      ActiveAgent::PromptCaching.instruct(chat, PARTS, provider: provider, model: model)
      cache_conversation(chat, ActiveAgent::PromptCaching.params(provider: provider))
    end
    chat.ask("Hello")

    bodies.sole
  end

  # ruby_llm 1.x merges request parameters into the body; 2.x has its own
  # switch for the same top-level cache_control.
  def cache_conversation(chat, params)
    return if params.empty?

    ruby_llm_2? ? chat.with_caching : chat.with_params(**params)
  end

  # ruby_llm sends OpenAI-compatible APIs instructions under the developer
  # role unless configured for system.
  def instruction_messages(body)
    body["messages"].select { |message| %w[system developer].include?(message["role"]) }
  end

  def anthropic_reply
    {
      id: "msg_prompt_caching",
      type: "message",
      role: "assistant",
      model: "claude-haiku-4-5",
      content: [ { type: "text", text: "Hello." } ],
      stop_reason: "end_turn",
      usage: { input_tokens: 12, output_tokens: 4 }
    }
  end

  def completion_reply
    {
      id: "chatcmpl-prompt-caching",
      object: "chat.completion",
      model: "gpt-4o-mini",
      choices: [ { index: 0, message: { role: "assistant", content: "Hello." }, finish_reason: "stop" } ],
      usage: { prompt_tokens: 12, completion_tokens: 4, total_tokens: 16 }
    }
  end
end
