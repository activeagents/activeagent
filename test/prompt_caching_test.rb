# frozen_string_literal: true

require "test_helper"
require "ruby_llm"
require_relative "providers/ruby_llm/ruby_llm_helper"

class PromptCachingTest < ActiveSupport::TestCase
  include RubyLLMHelper

  BREAKPOINT = { type: "ephemeral" }.freeze

  # Stands in for a RubyLLM chat: records how its instructions were set.
  class RecordingChat
    attr_reader :calls

    def initialize
      @calls = []
    end

    def with_instructions(instructions, **options)
      @calls << [ instructions, options ]
      self
    end
  end

  # --- Which models take a breakpoint ---

  test "every model of the anthropic provider is an Anthropic model" do
    assert ActiveAgent::PromptCaching.anthropic_model?(provider: :anthropic, model: "claude-sonnet-5")
    assert ActiveAgent::PromptCaching.anthropic_model?(provider: "anthropic", model: nil)
  end

  test "an anthropic/ model reached through OpenRouter is an Anthropic model" do
    assert ActiveAgent::PromptCaching.anthropic_model?(provider: :openrouter, model: "anthropic/claude-sonnet-5")
    assert_not ActiveAgent::PromptCaching.anthropic_model?(provider: :openrouter, model: "openai/gpt-5.5")
  end

  test "no other provider's model is an Anthropic model" do
    { openai: "gpt-5.5", gemini: "gemini-3-pro", bedrock: "anthropic.claude-sonnet-5-v1:0", nil => "claude-sonnet-5" }.each do |provider, model|
      assert_not ActiveAgent::PromptCaching.anthropic_model?(provider: provider, model: model), "#{provider.inspect} #{model}"
    end
  end

  # --- Blocks ---

  test "returns one text block with a breakpoint for the anthropic provider" do
    blocks = ActiveAgent::PromptCaching.blocks([ "Reply in one sentence." ], provider: :anthropic, model: "claude-sonnet-5")

    assert_equal [ { type: "text", text: "Reply in one sentence.", cache_control: BREAKPOINT } ], blocks
  end

  test "returns the same block for an anthropic/ model on openrouter" do
    blocks = ActiveAgent::PromptCaching.blocks([ "Reply in one sentence." ], provider: "openrouter", model: "anthropic/claude-sonnet-5")

    assert_equal [ { type: "text", text: "Reply in one sentence.", cache_control: BREAKPOINT } ], blocks
  end

  test "gives each part its own block and breakpoint, and later parts a leading blank line" do
    blocks = ActiveAgent::PromptCaching.blocks([ "Refund policy.", "Open tickets." ], provider: :anthropic, model: "claude-sonnet-5")

    assert_equal [
      { type: "text", text: "Refund policy.", cache_control: BREAKPOINT },
      { type: "text", text: "\n\nOpen tickets.", cache_control: BREAKPOINT }
    ], blocks
  end

  test "drops blank parts" do
    blocks = ActiveAgent::PromptCaching.blocks([ "Refund policy.", "", nil, "  " ], provider: :anthropic, model: "claude-sonnet-5")

    assert_equal [ { type: "text", text: "Refund policy.", cache_control: BREAKPOINT } ], blocks
  end

  test "takes a single String as one part" do
    blocks = ActiveAgent::PromptCaching.blocks("Reply in one sentence.", provider: :anthropic, model: "claude-sonnet-5")

    assert_equal [ { type: "text", text: "Reply in one sentence.", cache_control: BREAKPOINT } ], blocks
  end

  test "returns a String, parts separated by a blank line, for models without breakpoints" do
    { openai: "gpt-5.5", openrouter: "openai/gpt-5.5", gemini: "gemini-3-pro" }.each do |provider, model|
      assert_equal "Refund policy.\n\nOpen tickets.",
                   ActiveAgent::PromptCaching.blocks([ "Refund policy.", "", "Open tickets." ], provider: provider, model: model)
    end
  end

  # --- More parts than breakpoints ---

  test "marks three parts by default, leaving a breakpoint for the request's own" do
    blocks = ActiveAgent::PromptCaching.blocks(%w[one two three], provider: :anthropic, model: "claude-sonnet-5")

    assert_equal 3, ActiveAgent::PromptCaching::INSTRUCTION_BREAKPOINTS
    assert_equal 3, blocks.count { |block| block.key?(:cache_control) }
  end

  test "sends every part and marks the last ones when there are more parts than breakpoints" do
    blocks = ActiveAgent::PromptCaching.blocks(%w[one two three four five], provider: :anthropic, model: "claude-sonnet-5")

    assert_equal [ "one", "\n\ntwo", "\n\nthree", "\n\nfour", "\n\nfive" ], blocks.map { |block| block[:text] }
    assert_equal [ false, false, true, true, true ], blocks.map { |block| block.key?(:cache_control) }
  end

  test "marks as many parts as the caller allows, up to Anthropic's four" do
    marked = ->(breakpoints) {
      ActiveAgent::PromptCaching.blocks(%w[one two three four five], provider: :anthropic, model: "claude-sonnet-5", breakpoints: breakpoints)
                                .map { |block| block.key?(:cache_control) }
    }

    assert_equal [ false, false, false, false, true ], marked.call(1)
    assert_equal [ false, true, true, true, true ], marked.call(4)
  end

  test "refuses a number of breakpoints Anthropic would reject" do
    [ 0, 5, nil, "3" ].each do |breakpoints|
      error = assert_raises(ArgumentError) do
        ActiveAgent::PromptCaching.blocks(%w[one], provider: :anthropic, model: "claude-sonnet-5", breakpoints: breakpoints)
      end
      assert_includes error.message, "1 to 4"
    end
  end

  # --- Request parameters ---

  test "params is the request-level cache_control for the anthropic provider" do
    assert_equal({ cache_control: BREAKPOINT }, ActiveAgent::PromptCaching.params(provider: :anthropic))
    assert_equal({ cache_control: BREAKPOINT }, ActiveAgent::PromptCaching.params(provider: "anthropic"))
  end

  test "params is empty for every other provider" do
    %w[openrouter openai gemini].each do |provider|
      assert_equal({}, ActiveAgent::PromptCaching.params(provider: provider))
    end
  end

  # --- Text ---

  test "reads blocks as the text other models are sent" do
    parts = [ "Refund policy.", "Open tickets." ]
    blocks = ActiveAgent::PromptCaching.blocks(parts, provider: :anthropic, model: "claude-sonnet-5")

    assert_equal "Refund policy.\n\nOpen tickets.", ActiveAgent::PromptCaching.text(blocks)
    assert_equal ActiveAgent::PromptCaching.blocks(parts, provider: :openai, model: "gpt-5.5"), ActiveAgent::PromptCaching.text(blocks)
  end

  test "reads a String, a list of Strings, one block and nothing as text" do
    assert_equal "Be brief.", ActiveAgent::PromptCaching.text("Be brief.")
    assert_equal "Be brief.\n\nAnswer in French.", ActiveAgent::PromptCaching.text([ "Be brief.", "Answer in French." ])
    assert_equal "Be brief.", ActiveAgent::PromptCaching.text({ "type" => "text", "text" => "Be brief." })
    assert_equal "", ActiveAgent::PromptCaching.text(nil)
  end

  # --- RubyLLM values ---

  test "returns plain text as a RubyLLM chat's instructions for a model that caches on its own" do
    assert_equal "Refund policy.\n\nOpen tickets.",
                 ActiveAgent::PromptCaching.instructions([ "Refund policy.", "Open tickets." ], provider: :openai, model: "gpt-5.5")
  end

  test "returns raw content that reads as the instructions' text on ruby_llm 1.x" do
    skip "ruby_llm #{::RubyLLM::VERSION} has no RubyLLM::Content::Raw" if ruby_llm_2?

    instructions = ActiveAgent::PromptCaching.instructions([ "Refund policy.", "Open tickets." ], provider: :anthropic, model: "claude-sonnet-5")

    assert_kind_of ::RubyLLM::Content::Raw, instructions
    assert_equal ActiveAgent::PromptCaching.blocks([ "Refund policy.", "Open tickets." ], provider: :anthropic, model: "claude-sonnet-5"),
                 instructions.value
    assert_equal "Refund policy.\n\nOpen tickets.", instructions.to_s
    assert_equal "Refund policy.\n\nOpen tickets.", ActiveAgent::PromptCaching.text(instructions)
  end

  test "says to use instruct where ruby_llm has no raw content" do
    skip_unless_ruby_llm_2!("Refusing raw instructions")

    error = assert_raises(ActiveAgent::PromptCaching::UnsupportedError) do
      ActiveAgent::PromptCaching.instructions([ "Refund policy." ], provider: :anthropic, model: "claude-sonnet-5")
    end
    assert_includes error.message, "PromptCaching.instruct"
  end

  test "sets a chat's instructions as plain text for a model that caches on its own" do
    chat = RecordingChat.new

    assert_same chat, ActiveAgent::PromptCaching.instruct(chat, [ "Refund policy.", "Open tickets." ], provider: :openai, model: "gpt-5.5")
    assert_equal [ [ "Refund policy.\n\nOpen tickets.", {} ] ], chat.calls
  end

  test "sets a chat's instructions as raw content on ruby_llm 1.x" do
    skip "ruby_llm #{::RubyLLM::VERSION} has no RubyLLM::Content::Raw" if ruby_llm_2?
    chat = RecordingChat.new

    ActiveAgent::PromptCaching.instruct(chat, [ "Refund policy." ], provider: :anthropic, model: "claude-sonnet-5")

    assert_equal 1, chat.calls.size
    assert_equal [ { type: "text", text: "Refund policy.", cache_control: BREAKPOINT } ], chat.calls.first.first.value
  end

  test "sets a chat's instructions as one cache boundary per marked part on ruby_llm 2.x" do
    skip_unless_ruby_llm_2!("Marking a cache boundary")
    chat = RecordingChat.new

    ActiveAgent::PromptCaching.instruct(chat, %w[one two], provider: :anthropic, model: "claude-sonnet-5", breakpoints: 1)

    assert_equal [
      [ nil, {} ],
      [ "one", { append: true, cache_until_here: false } ],
      [ "\n\ntwo", { append: true, cache_until_here: true } ]
    ], chat.calls
  end
end
