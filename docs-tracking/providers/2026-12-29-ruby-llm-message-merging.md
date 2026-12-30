# RubyLLM: merging adjacent messages

Branch: `fix/ruby-llm-adjacent-message-merging`

## What changed

`MessagesType#serialize` no longer merges an assistant message that carries
`tool_calls` into the one beside it, and merges `nil`, text and content blocks
of adjacent messages without raising.

## What was tested

`test/providers/ruby_llm/messages_types_test.rb`. The request body was also
checked with a stubbed HTTP call: before, the calls were dropped while their
results were still sent. No live request was made.

## Still open

Nothing known.
