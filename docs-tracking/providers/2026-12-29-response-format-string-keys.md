# `response_format` with string keys

Branch: `fix/response-format-string-keys`

## What changed

`Base#process_prompt_templates_response_format` symbolizes the format's own
keys before it reads `:type`. Schemas inside already accepted either.

## What was tested

`test/features/response_format_test.rb`: `json_object`, a nested `json_schema`
and a flat one, each read back from JSON. With stubbed HTTP calls, the OpenAI
(Responses and Chat), OpenRouter, Ollama, Anthropic and RubyLLM providers send
the same body for them as for symbol keys. No live request was made.

## Still open

A hash without a `type` still raises `NoMethodError`.
