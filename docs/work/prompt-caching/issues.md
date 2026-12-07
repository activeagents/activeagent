# Prompt caching — issues

| Issue | What | Status on this branch |
|---|---|---|
| #770 | Tracking: prompt caching for Anthropic models belongs in the gem | Open; two of three items done |
| #771 | RubyLLM provider cannot carry a cache breakpoint on instructions | Done |
| #772 | A prompt caching helper for Anthropic models, direct or through OpenRouter | Done |
| #773 | The evaluation judge does not mark its instructions for the prompt cache | Investigated, not implemented |

## The gap

An Anthropic model caches only up to the breakpoints a request marks. #730 (1.9.10) keeps a
`cache_control` a caller set on an Anthropic block, but nothing in the gem set one, the RubyLLM
provider sent every instruction as a String, and an agent's `prompt` refused an `instructions`
Array holding anything but Strings.

## Decisions

| Question | Decision |
|---|---|
| Name and namespace | `ActiveAgent::PromptCaching`, top level. It serves agents and applications that drive RubyLLM directly, so it belongs to neither a provider nor `Evals`. |
| Which models | The `anthropic` provider, and an `anthropic/...` model on `openrouter`. One rule; `Evals::ModelSpec#anthropic_model?` delegates to it. |
| `RubyLLM::Content::Raw` | Exists in ruby_llm 1.x only. 2.x content is a String and caching is `cache_until_here`. `blocks` is the version-independent core, `instruct(chat, ...)` works on both, `instructions` returns the `Raw` on 1.x and raises `UnsupportedError` on 2.x. |
| More than four parts | Anthropic takes four breakpoints per request. Three parts are marked by default, leaving one for the request-level breakpoint from `params`; `breakpoints:` takes 1 to 4. Every part is sent; the last ones are marked, and the leading ones share the first breakpoint. |
| Request-level `cache_control` | `params(provider:)` returns it for `anthropic` only. An OpenRouter request must not carry it. |
| Block instructions on the RubyLLM provider | 2.x: `cache_until_here` on the system message, with `ttl`. 1.x: raw content for an Anthropic model, the block's text for any other. A non-text block raises `InvalidRequest`. |
| The judge (#773) | Left alone. Its instructions are one or two sentences, far below Anthropic's minimum cacheable length (512 tokens at the lowest), so a breakpoint would never take effect. |
| Loading | `active_agent/prompt_caching` needs ActiveSupport only: no framework, no ruby_llm. |

## Not done

- A live request. That OpenRouter honours the breakpoint is unverified.
- The request-level `cache_control` on the RubyLLM provider (needs a provider option).
- Block instructions on the gem's own OpenRouter and OpenAI providers. The OpenRouter provider
  serializes them wrongly today; an agent there with an `anthropic/...` model used to get an
  `ArgumentError` from `prompt` and now reaches that path.
- Bedrock and Vertex Anthropic models, whose cache marker has another shape.
- Marking messages or tools.
