# OpenAI Chat: tool calls in merged messages

Branch: `fix/c18174-chat-merge-tool-calls`

## What changed

`OpenAI::Chat::Transforms.normalize_messages` no longer merges an assistant
message that carries `tool_calls` into the assistant message beside it. Ollama,
OpenRouter and the other providers built on the OpenAI Chat request go through
the same method.

## What was tested

`test/providers/open_ai/chat/transforms_test.rb`, and the serialized request in
`test/providers/ollama/chat/transforms_test.rb` and
`test/providers/open_router/transforms_test.rb`. No live request was made.

## Still open

Nothing known.
