---
title: Sidehop Provider
description: Use open and uncensored models from Sidehop through its OpenAI-compatible Chat Completions API.
---
# {{ $frontmatter.title }}

The Sidehop provider connects Active Agent to [Sidehop](https://sidehop.com/)'s OpenAI-compatible Chat Completions API, which serves open and uncensored models. It supports the standard Active Agent chat features, including streaming, structured output, and tool calling when the selected model supports them.

## Installation

Sidehop uses the `openai` gem:

```bash
bundle add openai
```

## Configuration

Create an API key in the [Sidehop dashboard](https://sidehop.com/dashboard/settings/keys/) and set it in your environment:

```bash
SIDEHOP_API_KEY=your-api-key
```

Configure the provider in `config/active_agent.yml`:

```yaml
development:
  sidehop:
    service: "Sidehop"
    api_key: <%= ENV["SIDEHOP_API_KEY"] %>
    model: "glm-5.3"
```

Then select it from an agent:

<<< @/../test/dummy/app/agents/providers/sidehop_agent.rb#agent{ruby}

The provider defaults to `https://api.sidehop.com/v1`. You can override `base_url` in the provider configuration (for example `base_url: "https://proxy.example.com/v1"`) when routing through a compatible proxy.

## Chat Only

The provider supports chat completions only. Sidehop does not offer embeddings, so `embed` is not available through this provider.

## Model Selection

Sidehop model identifiers are plain names, such as `glm-5.3`, `gpt-oss-20b` or `deepseek-v4.1-flash-1214-uncensored`. See [Sidehop models](https://sidehop.com/models/) for prices and context windows, or query the current catalog:

```bash
curl https://api.sidehop.com/v1/models \
  -H "Authorization: Bearer $SIDEHOP_API_KEY"
```

Use the returned model ID as the `model` value. Model capabilities vary, so check the `capabilities` and `supported_parameters` fields for tool and structured output support.
