# frozen_string_literal: true

# The prompt caching helper loads on its own, without the framework and
# without the ruby_llm gem, and answers everything that needs neither.
require "active_agent/prompt_caching"

raise "the framework should not be loaded" if defined?(ActiveAgent::Base)
raise "active_agent/prompt_caching must not load ruby_llm" if defined?(::RubyLLM)

caching = ActiveAgent::PromptCaching
breakpoint = { type: "ephemeral" }

blocks = caching.blocks([ "Refund policy.", "Open tickets." ], provider: :anthropic, model: "claude-sonnet-5")
expected = [
  { type: "text", text: "Refund policy.", cache_control: breakpoint },
  { type: "text", text: "\n\nOpen tickets.", cache_control: breakpoint }
]
raise "expected blocks ending in breakpoints, got #{blocks.inspect}" unless blocks == expected

text = caching.instructions([ "Refund policy.", "Open tickets." ], provider: :openai, model: "gpt-5.5")
raise "expected plain text, got #{text.inspect}" unless text == "Refund policy.\n\nOpen tickets."
raise "expected the blocks' text, got #{caching.text(blocks).inspect}" unless caching.text(blocks) == text

raise "expected the request parameter" unless caching.params(provider: :anthropic) == { cache_control: breakpoint }

begin
  caching.instructions([ "Refund policy." ], provider: :anthropic, model: "claude-sonnet-5")
  raise "raw instructions should need ruby_llm"
rescue ActiveAgent::PromptCaching::UnsupportedError
  # Without ruby_llm there is no raw content to return.
end

raise "the helper must not have loaded ruby_llm" if defined?(::RubyLLM)

puts "ok"
