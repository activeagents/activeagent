## Contributing to Active Agent

Thanks for your interest in improving Active Agent! This guide covers the basics for setting up your environment, running tests, linting, and doing a quick local verification that things work.

### Prerequisites
- Ruby with Bundler installed
- Google Chrome/Chromium (recommended for system tests via Cuprite)

### Setup
git clone https://github.com/activeagents/activeagent.git
cd activeagent
bundle install

- Full suite:
  bin/test
  # or
  bundle exec rake test
  - Single file:
 
  ruby -Itest test/generation_test.rb

- Tests use Rails’ plugin test runner and a bundled dummy app under `test/dummy`.
- External API calls are recorded with VCR, so you shouldn’t need API keys to run the suite.

### Linting
- bin/lint          # check
- bin/lint --fix    # safe auto-correct
- bin/lint -A       # auto-correct including unsafe


### What we accept
- Bug fixes and improvements to the framework, the dashboard and the providers that already ship.
- **Not new providers.** We have stopped adding provider classes, since each one has to be tested and documented. The OpenAI-compatible ones that already ship stay, but are not a precedent. If your service speaks the OpenAI API, it already works through the OpenAI provider with a custom host:

      # config/active_agent.yml
      development:
        my_service:
          service: "OpenAI"
          api_key: <%= ENV["MY_SERVICE_API_KEY"] %>
          base_url: "https://api.example.com/v1"
          model: "your-model"

      # in the agent class
      generate_with :my_service, api_version: :chat

  Or use the RubyLLM provider if `ruby_llm` supports the service. That snippet is a good fit for your own docs.
- **Not new vendor MCP catalog entries.** The catalog holds a small set of widely used servers; the ones already there stay. Add your server in your own app or hosted account.
- Keep everything generic: no customer names, private repository URLs, credentials, or screenshots and logs from private projects.

### Making changes
1. Create a feature branch.
2. Add tests for your change; a bug fix needs a test that fails without it.
3. Add an entry under `## [Unreleased]` in `CHANGELOG.md`.
4. Run `bin/test` and `bin/lint` until both pass cleanly.
5. Open a pull request with a clear description of the change and motivation.

### Recording or updating VCR cassettes (optional)
If you need to re-record HTTP interactions for specific tests, set the necessary API keys in your environment and run only those tests. Please avoid committing sensitive data; VCR cassettes should only contain sanitized request/response data.

### Community and support
- Documentation: https://docs.activeagents.ai
- Issues: https://github.com/activeagents/activeagent/issues
- Discord: https://discord.com/invite/JRUxkkHKmh

We appreciate your contributions—thank you!