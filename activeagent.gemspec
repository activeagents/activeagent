require_relative "lib/active_agent/version"

Gem::Specification.new do |spec|
  spec.name = "activeagent"
  spec.version = ActiveAgent::VERSION
  spec.summary = "Rails AI Agents Framework"
  spec.description = "The only agent-oriented AI framework designed for Rails, where Agents are Controllers. Build AI features with less complexity using the MVC conventions you love."
  spec.authors = [ "Justin Bowen" ]
  spec.email = "jusbowen@gmail.com"
  # The dashboard lives in the sibling `actionagent` gem (actionagent/), so
  # nothing under it ships here.
  spec.files = Dir["CHANGELOG.md", "README.md", "LICENSE", "lib/**/*", "exe/*"]
  spec.require_paths = "lib"
  # The `activeagent` command line (lib/active_agent/cli.rb).
  spec.bindir = "exe"
  spec.executables = [ "activeagent" ]
  spec.homepage = "https://activeagents.ai"
  spec.license = "MIT"
  # activeagents-telemetry, a hard dependency, requires Ruby >= 3.2 in every
  # released version; declaring the same floor here fails an install on an
  # older Ruby with a clear message instead of a resolver conflict.
  spec.required_ruby_version = ">= 3.2.0"

  spec.metadata = {
    "bug_tracker_uri" => "https://github.com/activeagents/activeagent/issues",
    "documentation_uri" => "https://docs.activeagents.ai",
    "source_code_uri" => "https://github.com/activeagents/activeagent",
    "rubygems_mfa_required" => "true"
  }
  # Add dependencies
  spec.add_dependency "actionpack", ">= 7.2", "<= 9.0"
  spec.add_dependency "actionview", ">= 7.2", "<= 9.0"
  spec.add_dependency "activesupport", ">= 7.2", "<= 9.0"
  spec.add_dependency "activemodel", ">= 7.2", "<= 9.0"
  spec.add_dependency "activejob", ">= 7.2", "<= 9.0"
  # lib/active_agent/railtie.rb requires "rails"; actionpack does not pull it in.
  spec.add_dependency "railties", ">= 7.2", "<= 9.0"
  # Shared tracing core (Configuration, Span, Trace, Reporter) — the
  # framework's Telemetry module is a thin layer over this gem.
  spec.add_dependency "activeagents-telemetry", "~> 0.4"

  spec.add_development_dependency "jbuilder", "~> 2.14"

  spec.add_development_dependency "anthropic", ">= 1.12", "< 3"
  spec.add_development_dependency "aws-sdk-bedrockruntime"
  # The MCP client used by MCPBridge, only for tests: the bridge is opt-in and
  # loads the gem lazily, so it stays optional for users.
  spec.add_development_dependency "mcp", ">= 1.6"
  spec.add_development_dependency "openai", ">= 0.34", "< 2"
  spec.add_development_dependency "ruby_llm", ">= 1.16", "< 3"

  spec.add_development_dependency "capybara", "~> 3.40"
  spec.add_development_dependency "cuprite", "~> 0.15"
  spec.add_development_dependency "ostruct"
  spec.add_development_dependency "puma"
  spec.add_development_dependency "sqlite3"
  spec.add_development_dependency "minitest", "~> 6.1"
  # Older vcr 6.3.x breaks on Ruby 3.5+/4.0 with a CGI.parse NameError. Keep a
  # floor so no gemfile resolves back to the broken version.
  spec.add_development_dependency "vcr", ">= 6.4"
  spec.add_development_dependency "webmock", ">= 3.26"
  # vcr calls CGI.parse but doesn't declare `cgi` itself. Depend on it directly
  # so it's installed on Ruby 3.5+/4.0 where `cgi` is no longer a default gem.
  spec.add_development_dependency "cgi"

  # dotenv >= 3.2 avoids the activation conflict older 3.1.x hits under Ruby 4.0.
  spec.add_development_dependency "dotenv", ">= 3.2"
  spec.add_development_dependency "pry"
  spec.add_development_dependency "pry-byebug"
  spec.add_development_dependency "pry-doc"
end
