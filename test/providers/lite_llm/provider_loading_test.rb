# frozen_string_literal: true

require "test_helper"

class LiteLLMProviderLoadingTest < ActiveSupport::TestCase
  test "loads LiteLLMProvider via the litellm provider key" do
    service_name = :litellm.to_s.camelize
    require "active_agent/providers/#{service_name.underscore}_provider"

    remaps = ActiveAgent::Provider::PROVIDER_SERVICE_NAMES_REMAPS
    remapped = Hash.new(service_name).merge!(remaps)[service_name]

    assert_equal "LiteLLM", remapped
    assert_equal ActiveAgent::Providers::LiteLLMProvider, ActiveAgent::Providers.const_get("#{remapped.camelize}Provider")
  end

  test "loads LiteLLMProvider via the LiteLLM service name" do
    service_name = "LiteLLM"
    require "active_agent/providers/#{service_name.underscore}_provider"

    assert_equal ActiveAgent::Providers::LiteLLMProvider, ActiveAgent::Providers.const_get("#{service_name}Provider")
    assert defined?(ActiveAgent::Providers::LiteLLM::Options)
    assert defined?(ActiveAgent::Providers::LiteLLM::Catalog)
  end
end
