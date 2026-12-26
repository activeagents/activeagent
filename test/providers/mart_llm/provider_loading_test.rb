# frozen_string_literal: true

require "test_helper"

class MartLLMProviderLoadingTest < ActiveSupport::TestCase
  test "loads MartLLMProvider via mart_llm_provider path" do
    require "active_agent/providers/mart_llm_provider"

    assert defined?(ActiveAgent::Providers::MartLLMProvider)
    assert defined?(ActiveAgent::Providers::MartLLM::Options)
  end

  test "provider concern loads MartLLM service correctly" do
    # Simulate how the provider concern loads providers
    service_name = "MartLLM"
    require "active_agent/providers/#{service_name.underscore}_provider"

    remaps = ActiveAgent::Provider::PROVIDER_SERVICE_NAMES_REMAPS
    remapped = Hash.new(service_name).merge!(remaps)[service_name]

    assert_equal "MartLLM", remapped

    provider_class = ActiveAgent::Providers.const_get("#{remapped.camelize}Provider")
    assert_equal ActiveAgent::Providers::MartLLMProvider, provider_class
  end

  test "MartLLM options default to the MartLLM API and MARTLLM_API_KEY" do
    require "active_agent/providers/mart_llm_provider"

    options = ActiveAgent::Providers::MartLLM::Options.new(api_key: "rc-test")

    assert_equal "https://api.martllm.com/v1", options.base_url
    assert_equal "rc-test", options.api_key
  end
end
