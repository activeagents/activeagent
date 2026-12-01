# frozen_string_literal: true

require "test_helper"

class MorseProviderLoadingTest < ActiveSupport::TestCase
  test "loads MorseProvider via morse_provider path" do
    require "active_agent/providers/morse_provider"

    assert defined?(ActiveAgent::Providers::MorseProvider)
    assert defined?(ActiveAgent::Providers::Morse::Options)
  end

  test "provider concern loads Morse service correctly" do
    # Simulate how the provider concern loads providers
    service_name = "Morse"
    require "active_agent/providers/#{service_name.underscore}_provider"

    remaps = ActiveAgent::Provider::PROVIDER_SERVICE_NAMES_REMAPS
    remapped = Hash.new(service_name).merge!(remaps)[service_name]

    assert_equal "Morse", remapped

    provider_class = ActiveAgent::Providers.const_get("#{remapped.camelize}Provider")
    assert_equal ActiveAgent::Providers::MorseProvider, provider_class
  end

  test "Morse options default to the Morse API and MORSE_API_KEY" do
    require "active_agent/providers/morse_provider"

    options = ActiveAgent::Providers::Morse::Options.new(api_key: "mk-test")

    assert_equal "https://inference.trymorse.ai/v1", options.base_url
    assert_equal "mk-test", options.api_key
  end
end
