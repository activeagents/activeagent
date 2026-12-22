# frozen_string_literal: true

require "active_support"
require "active_support/core_ext/object/blank"
require "active_support/core_ext/enumerable"
require "active_support/core_ext/hash/keys"

module ActiveAgent
  # Marks a prompt for Anthropic's prompt cache, so the part of a request
  # that repeats (the tool definitions and the system instructions) is billed
  # at the cached rate from the second request on.
  #
  # An Anthropic model caches only up to the breakpoints a request marks: a
  # `cache_control` on a content block. That holds for the `anthropic`
  # provider and for an `anthropic/...` model reached through OpenRouter.
  # Other models (OpenAI, Gemini and the rest) cache a repeated start on
  # their own and take their instructions as plain text. This module holds
  # that decision and the block shape, so a caller states its instructions
  # once and gets the right form for the model it runs.
  #
  # The instructions are given as `parts`: an ordered list, split where what
  # follows changes more often than what precedes. Each part ends in a
  # breakpoint of its own, so an edit to a late part still reads the earlier
  # ones from the cache. Where to split is the caller's decision.
  #
  # == In an agent
  #
  # {.blocks} returns what `instructions:` takes, on the RubyLLM and
  # Anthropic providers:
  #
  #   class SupportAgent < ApplicationAgent
  #     generate_with :ruby_llm, model: "claude-sonnet-5"
  #
  #     def answer
  #       prompt(
  #         message: params[:question],
  #         instructions: ActiveAgent::PromptCaching.blocks([ POLICY, account_notes ],
  #                                                         provider: :anthropic, model: "claude-sonnet-5")
  #       )
  #     end
  #   end
  #
  # == On a RubyLLM chat
  #
  # {.instruct} sets the instructions on a chat in the way the loaded
  # ruby_llm takes them (raw content blocks on 1.x, one cache boundary per
  # part on 2.x):
  #
  #   chat = RubyLLM.chat(model: "claude-sonnet-5", provider: :anthropic)
  #   ActiveAgent::PromptCaching.instruct(chat, [ POLICY, account_notes ],
  #                                       provider: :anthropic, model: "claude-sonnet-5")
  #
  # On ruby_llm 1.x, {.instructions} returns the value `with_instructions`
  # takes and {.params} the request parameter that also caches the
  # conversation:
  #
  #   chat.with_instructions(ActiveAgent::PromptCaching.instructions(parts, provider: provider, model: model))
  #       .with_params(**ActiveAgent::PromptCaching.params(provider: provider))
  #
  # == Limits
  #
  # Anthropic takes four breakpoints per request and ignores a breakpoint on
  # a prompt shorter than the model's minimum cacheable length (512 to 4,096
  # tokens, by model). See {INSTRUCTION_BREAKPOINTS} for what happens to more
  # parts than breakpoints. Whether a breakpoint took effect shows in the
  # response's usage: cache writes on the first request, cache reads on the
  # second. That OpenRouter honours the breakpoint for an `anthropic/...`
  # model has to be confirmed that way, against a live request.
  #
  # Loading this file does not load ruby_llm.
  #
  # @see https://platform.claude.com/docs/en/build-with-claude/prompt-caching
  module PromptCaching
    # The `cache_control` value that ends a cacheable prefix.
    BREAKPOINT = { type: "ephemeral" }.freeze

    # How many breakpoints Anthropic accepts in one request, counting those on
    # tools, system blocks and messages, and the top-level one {.params} adds.
    MAX_BREAKPOINTS = 4

    # How many breakpoints the instructions get unless the caller says
    # otherwise: one fewer than Anthropic accepts, which leaves room for the
    # request-level breakpoint from {.params}.
    #
    # With more parts than breakpoints, every part is still sent, in order,
    # and the last parts carry the breakpoints. The leading parts, which are
    # the ones that change least, are cached together under the first of
    # them.
    INSTRUCTION_BREAKPOINTS = MAX_BREAKPOINTS - 1

    # Raised when the loaded ruby_llm cannot carry what was asked of it.
    class UnsupportedError < StandardError; end

    class << self
      # Whether `model` under `provider` is an Anthropic model that takes
      # `cache_control` breakpoints: any model of the `anthropic` provider,
      # and an `anthropic/...` model of the `openrouter` provider.
      #
      # @param provider [String, Symbol, nil]
      # @param model [String, nil]
      # @return [Boolean]
      def anthropic_model?(provider:, model:)
        case provider.to_s
        when "anthropic" then true
        when "openrouter" then model.to_s.start_with?("anthropic/")
        else false
        end
      end

      # The instructions for `model` under `provider`, as plain data.
      #
      # For an Anthropic model, returns one text block per part. The parts
      # after the first begin with a blank line, so the blocks read as the
      # same text other models get. For any other model, returns the parts
      # joined by a blank line. Blank parts are dropped.
      #
      # @param parts [Array<String>, String] ordered, most stable first
      # @param provider [String, Symbol]
      # @param model [String]
      # @param breakpoints [Integer] how many parts end in a breakpoint, 1 to
      #   {MAX_BREAKPOINTS}; see {INSTRUCTION_BREAKPOINTS}
      # @return [Array<Hash>, String]
      # @raise [ArgumentError] when `breakpoints` is out of range
      def blocks(parts, provider:, model:, breakpoints: INSTRUCTION_BREAKPOINTS)
        parts = Array(parts).compact_blank.map(&:to_s)
        return parts.join("\n\n") unless anthropic_model?(provider: provider, model: model)

        unmarked = parts.size - checked_breakpoints(breakpoints)
        parts.each_with_index.map do |part, index|
          block = { type: "text", text: index.zero? ? part : "\n\n#{part}" }
          block[:cache_control] = BREAKPOINT if index >= unmarked
          block
        end
      end

      # The instructions for `model` under `provider`, as the value a
      # ruby_llm 1.x chat's `with_instructions` takes.
      #
      # For an Anthropic model, returns the blocks from {.blocks} in a
      # `RubyLLM::Content::Raw`, which ruby_llm sends unchanged; its `to_s`
      # is the instructions' text. For any other model, returns that text.
      #
      # ruby_llm 2.x has no raw content. There, use {.instruct}.
      #
      # @param (see .blocks)
      # @return [RubyLLM::Content::Raw, String]
      # @raise [UnsupportedError] for an Anthropic model when ruby_llm is not
      #   loaded or is 2.x
      # @raise (see .blocks)
      def instructions(parts, provider:, model:, breakpoints: INSTRUCTION_BREAKPOINTS)
        blocks = blocks(parts, provider: provider, model: model, breakpoints: breakpoints)
        return blocks if blocks.is_a?(String)

        unless raw_content?
          raise UnsupportedError,
                "PromptCaching.instructions returns RubyLLM::Content::Raw, which ruby_llm 1.x defines and the " \
                "loaded ruby_llm does not. Use PromptCaching.instruct(chat, parts, provider:, model:) instead."
        end

        raw_instructions.new(blocks)
      end

      # Sets the instructions on a RubyLLM chat, replacing any it has, in the
      # way the loaded ruby_llm takes them.
      #
      # On ruby_llm 1.x this is `chat.with_instructions(instructions(...))`.
      # On 2.x, where content is always a String, each part becomes a system
      # message and those that end in a breakpoint are marked with
      # `cache_until_here`. Either way an Anthropic model receives the blocks
      # {.blocks} describes, and any other model the joined text.
      #
      # @param chat [RubyLLM::Chat] or anything with its `with_instructions`
      # @param (see .blocks)
      # @return [RubyLLM::Chat] `chat`
      # @raise (see .blocks)
      def instruct(chat, parts, provider:, model:, breakpoints: INSTRUCTION_BREAKPOINTS)
        blocks = blocks(parts, provider: provider, model: model, breakpoints: breakpoints)
        return chat.with_instructions(blocks) if blocks.is_a?(String)
        return chat.with_instructions(raw_instructions.new(blocks)) if raw_content?

        chat.with_instructions(nil)
        blocks.each do |block|
          chat.with_instructions(block[:text], append: true, cache_until_here: block.key?(:cache_control))
        end
        chat
      end

      # The request parameters that cache a conversation under `provider`.
      #
      # Anthropic's own API takes one `cache_control` for the whole request
      # and moves that breakpoint to the latest message, so each round of a
      # tool loop reads what the round before it wrote. It is returned for
      # the `anthropic` provider only: an OpenRouter request must not carry
      # it, and other providers have no such parameter.
      #
      # Pass it to a ruby_llm 1.x chat with `with_params`. On ruby_llm 2.x,
      # `chat.with_caching` is the equivalent.
      #
      # @param provider [String, Symbol]
      # @return [Hash] `{ cache_control: BREAKPOINT }` or `{}`
      def params(provider:)
        provider.to_s == "anthropic" ? { cache_control: BREAKPOINT } : {}
      end

      # The text of instructions in any form they are given in: a String, a
      # text block, a list of either, or the value {.instructions} returns.
      # Telemetry and previews record this rather than the blocks.
      #
      # @param instructions [String, Hash, Array, #to_s, nil]
      # @return [String]
      def text(instructions)
        case instructions
        when nil then ""
        when Hash then (instructions[:text] || instructions["text"]).to_s
        when Array then joined_text(instructions)
        else instructions.to_s
        end
      end

      private

      def checked_breakpoints(breakpoints)
        return breakpoints if breakpoints.is_a?(Integer) && breakpoints.between?(1, MAX_BREAKPOINTS)

        raise ArgumentError, "breakpoints must be an Integer from 1 to #{MAX_BREAKPOINTS}, got #{breakpoints.inspect}"
      end

      # Blocks carry their own separator; Strings are a blank line apart.
      def joined_text(instructions)
        instructions.compact_blank.each_with_index.sum("") do |(instruction, index)|
          separator = index.zero? || instruction.is_a?(Hash) ? "" : "\n\n"
          "#{separator}#{text(instruction)}"
        end
      end

      def raw_content?
        defined?(::RubyLLM::Content::Raw) ? true : false
      end

      # Defined on first use, so that this file loads without ruby_llm.
      def raw_instructions
        return RawInstructions if const_defined?(:RawInstructions, false)

        const_set(:RawInstructions, Class.new(::RubyLLM::Content::Raw) do
          # Reads as plain text wherever the instructions are logged or traced.
          def to_s
            ActiveAgent::PromptCaching.text(value)
          end
        end)
      end
    end
  end
end
