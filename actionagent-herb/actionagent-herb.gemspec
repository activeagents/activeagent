require_relative "lib/action_agent/herb/version"

Gem::Specification.new do |spec|
  spec.name = "actionagent-herb"
  spec.version = ActionAgent::Herb::VERSION
  spec.summary = "Page feedback for coding agents, from the HTML+ERB that rendered the page"
  spec.description = "A companion to the Active Agent dashboard for apps whose views Herb renders: " \
    "point at an element of the running app, say what is wrong with it, and send the note, with the " \
    "template and line that rendered the element, to a Claude Code or Codex session."
  spec.authors = [ "Justin Bowen" ]
  spec.email = "jusbowen@gmail.com"

  spec.files = Dir.chdir(__dir__) do
    Dir[
      "app/**/*",
      "lib/**/*",
      "README.md",
      "LICENSE"
    ]
  end
  spec.require_paths = "lib"
  spec.homepage = "https://activeagents.ai"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2.0"

  spec.metadata = {
    "bug_tracker_uri" => "https://github.com/activeagents/activeagent/issues",
    "source_code_uri" => "https://github.com/activeagents/activeagent",
    "rubygems_mfa_required" => "true"
  }

  # The notes go to the dashboard's code sessions.
  spec.add_dependency "actionagent", ">= 1.10", "< 2"
  spec.add_dependency "railties", ">= 7.2", "<= 9.0"
  # Herb::Engine::DebugVisitor, which writes where each element came from.
  spec.add_dependency "herb", ">= 0.11", "< 1"

  spec.add_development_dependency "minitest", "~> 5.0"
end
