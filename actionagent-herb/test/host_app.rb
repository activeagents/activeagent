# frozen_string_literal: true

require "bundler/setup"
require "rails"
require "action_controller/railtie"
require "action_view/railtie"
require "active_record/railtie"
require "reactionview" unless Rails.gem_version >= Gem::Version.new("8.2.a")
require "actionagent-herb"

# A host app with views of its own, the dashboard mounted, and the gem on.
class HerbTestApp < Rails::Application
  config.root = File.expand_path("app", __dir__)
  config.eager_load = false
  config.secret_key_base = "test"
  config.hosts.clear
  config.logger = Logger.new(nil)
  config.action_dispatch.show_exceptions = :none
  config.consider_all_requests_local = true
  config.active_record.maintain_test_schema = false
end

ActionAgent::Herb.enabled = true

class PostsController < ActionController::Base
  layout "application"

  def index
    @posts = [ "First", "Second" ]
  end

  def broken
  end

  def text
    render plain: "plain"
  end
end

HerbTestApp.initialize!
HerbTestApp.routes.draw do
  mount ActionAgent::Engine => "/activeagents"
  get "posts", to: "posts#index"
  get "broken", to: "posts#broken"
  get "text", to: "posts#text"
end
