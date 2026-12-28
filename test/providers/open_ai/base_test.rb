# frozen_string_literal: true

require "test_helper"

begin
  require "openai"
rescue LoadError
  puts "OpenAI gem not available, skipping OpenAI Base provider tests"
  return
end

require_relative "../../../lib/active_agent/providers/open_ai/chat_provider"

module Providers
  module OpenAI
    class BaseTest < ActiveSupport::TestCase
      setup do
        @calls = []
        @provider = ActiveAgent::Providers::OpenAI::ChatProvider.new(
          tools_function: ->(name, **kwargs) {
            @calls << [ name, kwargs ]
            "ok"
          }
        )
      end

      test "process_tool_call_function parses JSON string arguments" do
        result = @provider.send(:process_tool_call_function, { name: "get_weather", arguments: '{"location":"NYC","units":"celsius"}' })

        assert_equal "ok", result
        assert_equal [ [ "get_weather", { location: "NYC", units: "celsius" } ] ], @calls
      end

      test "process_tool_call_function handles empty string arguments" do
        result = @provider.send(:process_tool_call_function, { name: "current_time", arguments: "" })

        assert_equal "ok", result
        assert_equal [ [ "current_time", {} ] ], @calls
      end

      test "process_tool_call_function handles whitespace-only string arguments" do
        result = @provider.send(:process_tool_call_function, { name: "current_time", arguments: "   " })

        assert_equal "ok", result
        assert_equal [ [ "current_time", {} ] ], @calls
      end

      test "process_tool_call_function handles nil arguments" do
        result = @provider.send(:process_tool_call_function, { name: "current_time", arguments: nil })

        assert_equal "ok", result
        assert_equal [ [ "current_time", {} ] ], @calls
      end

      test "process_tool_call_function handles Hash arguments" do
        result = @provider.send(:process_tool_call_function, { name: "get_weather", arguments: { "location" => "NYC", "options" => { "units" => "celsius" } } })

        assert_equal "ok", result
        assert_equal [ [ "get_weather", { location: "NYC", options: { units: "celsius" } } ] ], @calls
      end

      test "process_tool_call_function handles JSON null arguments" do
        result = @provider.send(:process_tool_call_function, { name: "current_time", arguments: "null" })

        assert_equal "ok", result
        assert_equal [ [ "current_time", {} ] ], @calls
      end

      test "process_tool_call_function raises ProviderError on truncated JSON arguments without calling tool" do
        error = assert_raises(ActiveAgent::Providers::Errors::ProviderError) do
          @provider.send(:process_tool_call_function, { name: "get_weather", arguments: '{"location":"NYC' })
        end

        assert_instance_of JSON::ParserError, error.cause
        assert_empty @calls
      end

      test "process_tool_call_function raises ProviderError on non-object JSON arguments without calling tool" do
        assert_raises(ActiveAgent::Providers::Errors::ProviderError) do
          @provider.send(:process_tool_call_function, { name: "get_weather", arguments: "[]" })
        end

        assert_empty @calls
      end
    end
  end
end
