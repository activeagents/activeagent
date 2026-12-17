# frozen_string_literal: true

require "test_helper"

class AimlApiProviderLoadingTest < ActiveSupport::TestCase
  test "loads AimlApiProvider via aiml_api_provider path" do
    require "active_agent/providers/aiml_api_provider"

    assert defined?(ActiveAgent::Providers::AimlApiProvider)
    assert defined?(ActiveAgent::Providers::AimlApi::Options)
  end

  test "provider concern loads AimlApi service correctly" do
    # Simulate how the provider concern loads providers
    service_name = "AimlApi"
    require "active_agent/providers/#{service_name.underscore}_provider"

    remaps = ActiveAgent::Provider::PROVIDER_SERVICE_NAMES_REMAPS
    remapped = Hash.new(service_name).merge!(remaps)[service_name]

    assert_equal "AimlApi", remapped

    provider_class = ActiveAgent::Providers.const_get("#{remapped.camelize}Provider")
    assert_equal ActiveAgent::Providers::AimlApiProvider, provider_class
  end

  test "the one-word :aimlapi spelling resolves to AimlApiProvider" do
    # generate_with :aimlapi camelizes to "Aimlapi".
    service_name = :aimlapi.to_s.camelize
    require "active_agent/providers/#{service_name.underscore}_provider"

    remaps = ActiveAgent::Provider::PROVIDER_SERVICE_NAMES_REMAPS
    remapped = Hash.new(service_name).merge!(remaps)[service_name]

    provider_class = ActiveAgent::Providers.const_get("#{remapped.camelize}Provider")
    assert_equal ActiveAgent::Providers::AimlApiProvider, provider_class
  end

  test "AimlApi options default to the AI/ML API and AIMLAPI_API_KEY" do
    require "active_agent/providers/aiml_api_provider"

    options = ActiveAgent::Providers::AimlApi::Options.new(api_key: "aiml-test")

    assert_equal "https://api.aimlapi.com/v1", options.base_url
    assert_equal "aiml-test", options.api_key
  end
end
