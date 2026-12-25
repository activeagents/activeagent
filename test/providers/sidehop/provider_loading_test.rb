# frozen_string_literal: true

require "test_helper"

class SidehopProviderLoadingTest < ActiveSupport::TestCase
  test "loads SidehopProvider via sidehop_provider path" do
    require "active_agent/providers/sidehop_provider"

    assert defined?(ActiveAgent::Providers::SidehopProvider)
    assert defined?(ActiveAgent::Providers::Sidehop::Options)
  end

  test "provider concern loads Sidehop service correctly" do
    provider_class = Class.new(ActiveAgent::Base).provider_load("Sidehop")

    assert_equal ActiveAgent::Providers::SidehopProvider, provider_class
  end

  test "Sidehop options use the provider endpoint and API key" do
    require "active_agent/providers/sidehop_provider"

    options = ActiveAgent::Providers::Sidehop::Options.new(api_key: "sidehop-test")

    assert_equal "https://api.sidehop.com/v1", options.base_url
    assert_equal "sidehop-test", options.api_key
  end

  test "Sidehop options resolve SIDEHOP_API_KEY" do
    require "active_agent/providers/sidehop_provider"

    previous_key = ENV["SIDEHOP_API_KEY"]
    ENV["SIDEHOP_API_KEY"] = "sidehop-env-test"

    options = ActiveAgent::Providers::Sidehop::Options.new

    assert_equal "sidehop-env-test", options.api_key
  ensure
    ENV["SIDEHOP_API_KEY"] = previous_key
  end

  test "Sidehop options allow overriding base_url" do
    require "active_agent/providers/sidehop_provider"

    options = ActiveAgent::Providers::Sidehop::Options.new(api_key: "sidehop-test", base_url: "https://proxy.example.com/v1")

    assert_equal "https://proxy.example.com/v1", options.base_url
  end

  test "Sidehop options fall back to the default endpoint for a blank base_url" do
    require "active_agent/providers/sidehop_provider"

    options = ActiveAgent::Providers::Sidehop::Options.new(api_key: "sidehop-test", base_url: "")

    assert_equal "https://api.sidehop.com/v1", options.base_url
  end
end
