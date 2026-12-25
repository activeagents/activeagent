# frozen_string_literal: true

require "test_helper"
require "active_agent/providers/common/messages/assistant"

module ActiveAgent
  module Providers
    module Common
      module Messages
        class AssistantTest < ActiveSupport::TestCase
          test "parsed_json parses valid JSON with default options" do
            json_content = '{"firstName": "John", "lastName": "Doe"}'
            assistant_message =  ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json

            assert_not_nil result
            # Default: symbolize_names: true, normalize_names: :underscore
            assert result.key?(:first_name)
            assert result.key?(:last_name)
            assert_equal "John", result[:first_name]
            assert_equal "Doe", result[:last_name]
          end

          test "parsed_json with symbolize_names: false returns string keys" do
            json_content = '{"firstName": "John", "lastName": "Doe"}'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json(symbolize_names: false)

            assert_not_nil result
            assert result.key?("first_name")
            assert result.key?("last_name")
            assert_not result.key?(:first_name)
          end

          test "parsed_json with normalize_names: false preserves original keys" do
            json_content = '{"firstName": "John", "lastName": "Doe"}'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json(normalize_names: false)

            assert_not_nil result
            assert result.key?(:firstName)
            assert result.key?(:lastName)
            assert_not result.key?(:first_name)
          end

          test "parsed_json with both options false preserves original format" do
            json_content = '{"firstName": "John", "lastName": "Doe"}'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json(symbolize_names: false, normalize_names: false)

            assert_not_nil result
            assert result.key?("firstName")
            assert result.key?("lastName")
            assert_equal "John", result["firstName"]
          end

          test "parsed_json handles nested JSON with normalization" do
            json_content = '{"assistantProfile": {"firstName": "Jane", "homeAddress": {"streetName": "Main St"}}}'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json

            assert_not_nil result
            assert result.key?(:assistant_profile)
            assert result[:assistant_profile].key?(:first_name)
            assert result[:assistant_profile][:home_address].key?(:street_name)
            assert_equal "Main St", result[:assistant_profile][:home_address][:street_name]
          end

          test "parsed_json returns nil for invalid JSON" do
            invalid_json = "This is not JSON {invalid}"
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: invalid_json)

            result = assistant_message.parsed_json

            assert_nil result
          end

          test "parsed_json returns nil for plain text content" do
            plain_text = "Just a regular message"
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: plain_text)

            result = assistant_message.parsed_json

            assert_nil result
          end

          test "parsed_json handles empty JSON object" do
            json_content = "{}"
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json

            assert_not_nil result
            assert_equal({}, result)
          end

          test "parsed_json handles JSON array" do
            json_content = '[{"firstName": "John"}, {"firstName": "Jane"}]'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json

            assert_not_nil result
            assert_equal 2, result.size
            assert_equal "John", result[0][:first_name]
            assert_equal "Jane", result[1][:first_name]
          end

          test "parsed_json handles text at start of message" do
            json_content = 'Here is the JSON requested:\n{"firstName": "John", "lastName": "Doe"}'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json

            assert_not_nil result
            assert_equal "John", result[:first_name]
            assert_equal "Doe", result[:last_name]
          end

          test "parsed_json handles text at end of message" do
            json_content = '{"firstName": "John", "lastName": "Doe"}\nThank you!'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json

            assert_not_nil result
            assert_equal "John", result[:first_name]
            assert_equal "Doe", result[:last_name]
          end

          test "parsed_json handles text around message" do
            json_content = 'Here is the JSON requested:\n{"firstName": "John", "lastName": "Doe"}\nThank you!'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: json_content)

            result = assistant_message.parsed_json

            assert_not_nil result
            assert_equal "John", result[:first_name]
            assert_equal "Doe", result[:last_name]
          end

          test "parsed_json skips a leading think block that contains braces" do
            content = "<think>\nThe user wants {name}.\n</think>\n\n{\"firstName\": \"John\"}"
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: content)

            assert_equal({ first_name: "John" }, assistant_message.parsed_json)
          end

          test "parsed_json keeps think tags that are part of the JSON" do
            content = '{"note": "<think>a</think>"}'
            assistant_message = ActiveAgent::Providers::Common::Messages::Assistant.new(content: content)

            assert_equal "<think>a</think>", assistant_message.parsed_json[:note]
          end
        end
      end
    end
  end
end
