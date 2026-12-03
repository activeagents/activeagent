# frozen_string_literal: true

require_relative "../../test_helper"

module Integration
  module OpenRouter
    module CommonFormat
      class ToolsTest < ActiveSupport::TestCase
        include Integration::TestHelper

        class TestAgent < ActiveAgent::Base
          generate_with :openrouter, model: "google/gemini-2.0-flash-001"

          def get_weather(location:)
            { location: location, temperature: "72°F", conditions: "sunny" }
          end

          def calculate(operation:, a:, b:)
            result = case operation
            when "add" then a + b
            when "subtract" then a - b
            when "multiply" then a * b
            when "divide" then a / b
            end
            { operation: operation, a: a, b: b, result: result }
          end

          # Common format with 'parameters' key (recommended)
          COMMON_FORMAT_PARAMETERS = {
            model: "google/gemini-2.0-flash-001",
            messages: [
              {
                role: "user",
                content: "What's the weather in San Francisco?"
              }
            ],
            tools: [
              {
                type: "function",
                function: {
                  name: "get_weather",
                  description: "Get the current weather in a given location",
                  parameters: {
                    type: "object",
                    properties: {
                      location: {
                        type: "string",
                        description: "The city and state, e.g. San Francisco, CA"
                      }
                    },
                    required: [ "location" ]
                  }
                }
              }
            ]
          }
          def common_format_parameters
            prompt(
              message: "What's the weather in San Francisco?",
              tools: [
                {
                  name: "get_weather",
                  description: "Get the current weather in a given location",
                  parameters: {
                    type: "object",
                    properties: {
                      location: {
                        type: "string",
                        description: "The city and state, e.g. San Francisco, CA"
                      }
                    },
                    required: [ "location" ]
                  }
                }
              ]
            )
          end

          # Common format with 'input_schema' key (should normalize to parameters)
          COMMON_FORMAT_INPUT_SCHEMA = {
            model: "google/gemini-2.0-flash-001",
            messages: [
              {
                role: "user",
                content: "What's the weather in Boston?"
              }
            ],
            tools: [
              {
                type: "function",
                function: {
                  name: "get_weather",
                  description: "Get the current weather in a given location",
                  parameters: {
                    type: "object",
                    properties: {
                      location: {
                        type: "string",
                        description: "The city and state, e.g. San Francisco, CA"
                      }
                    },
                    required: [ "location" ]
                  }
                }
              }
            ]
          }
          def common_format_input_schema
            prompt(
              message: "What's the weather in Boston?",
              tools: [
                {
                  name: "get_weather",
                  description: "Get the current weather in a given location",
                  input_schema: {
                    type: "object",
                    properties: {
                      location: {
                        type: "string",
                        description: "The city and state, e.g. San Francisco, CA"
                      }
                    },
                    required: [ "location" ]
                  }
                }
              ]
            )
          end

          # Multiple tools in common format
          COMMON_FORMAT_MULTIPLE_TOOLS = {
            model: "google/gemini-2.0-flash-001",
            messages: [
              {
                role: "user",
                content: "What's the weather in NYC and what's 5 plus 3?"
              }
            ],
            tools: [
              {
                type: "function",
                function: {
                  name: "get_weather",
                  description: "Get the current weather",
                  parameters: {
                    type: "object",
                    properties: {
                      location: { type: "string" }
                    },
                    required: [ "location" ]
                  }
                }
              },
              {
                type: "function",
                function: {
                  name: "calculate",
                  description: "Perform basic arithmetic",
                  parameters: {
                    type: "object",
                    properties: {
                      operation: { type: "string", enum: [ "add", "subtract", "multiply", "divide" ] },
                      a: { type: "number" },
                      b: { type: "number" }
                    },
                    required: [ "operation", "a", "b" ]
                  }
                }
              }
            ]
          }
          def common_format_multiple_tools
            prompt(
              message: "What's the weather in NYC and what's 5 plus 3?",
              tools: [
                {
                  name: "get_weather",
                  description: "Get the current weather",
                  parameters: {
                    type: "object",
                    properties: {
                      location: { type: "string" }
                    },
                    required: [ "location" ]
                  }
                },
                {
                  name: "calculate",
                  description: "Perform basic arithmetic",
                  parameters: {
                    type: "object",
                    properties: {
                      operation: { type: "string", enum: [ "add", "subtract", "multiply", "divide" ] },
                      a: { type: "number" },
                      b: { type: "number" }
                    },
                    required: [ "operation", "a", "b" ]
                  }
                }
              ]
            )
          end

          # Tool choice - string format
          COMMON_FORMAT_TOOL_CHOICE_AUTO = {
            model: "google/gemini-2.0-flash-001",
            messages: [
              {
                role: "user",
                content: "What's the weather?"
              }
            ],
            tools: [
              {
                type: "function",
                function: {
                  name: "get_weather",
                  description: "Get weather",
                  parameters: {
                    type: "object",
                    properties: {
                      location: { type: "string" }
                    },
                    required: [ "location" ]
                  }
                }
              }
            ],
            tool_choice: "auto"
          }
          def common_format_tool_choice_auto
            prompt(
              message: "What's the weather?",
              tools: [
                {
                  name: "get_weather",
                  description: "Get weather",
                  parameters: {
                    type: "object",
                    properties: {
                      location: { type: "string" }
                    },
                    required: [ "location" ]
                  }
                }
              ],
              tool_choice: "auto"
            )
          end

          # Tool choice - force tool use with "required"
          COMMON_FORMAT_TOOL_CHOICE_REQUIRED = {
            model: "google/gemini-2.0-flash-001",
            messages: [
              {
                role: "user",
                content: "What's the weather?"
              }
            ],
            tools: [
              {
                type: "function",
                function: {
                  name: "get_weather",
                  description: "Get weather",
                  parameters: {
                    type: "object",
                    properties: {
                      location: { type: "string" }
                    },
                    required: [ "location" ]
                  }
                }
              }
            ],
            tool_choice: "required"
          }
          def common_format_tool_choice_required
            prompt(
              message: "What's the weather?",
              tools: [
                {
                  name: "get_weather",
                  description: "Get weather",
                  parameters: {
                    type: "object",
                    properties: {
                      location: { type: "string" }
                    },
                    required: [ "location" ]
                  }
                }
              ],
              tool_choice: "required"
            )
          end

          # Tool choice - specific tool
          COMMON_FORMAT_TOOL_CHOICE_SPECIFIC = {
            model: "google/gemini-2.0-flash-001",
            messages: [
              {
                role: "user",
                content: "What's the weather?"
              }
            ],
            tools: [
              {
                type: "function",
                function: {
                  name: "get_weather",
                  description: "Get weather",
                  parameters: {
                    type: "object",
                    properties: {
                      location: { type: "string" }
                    },
                    required: [ "location" ]
                  }
                }
              }
            ],
            tool_choice: {
              type: "function",
              function: {
                name: "get_weather"
              }
            }
          }
          def common_format_tool_choice_specific
            prompt(
              message: "What's the weather?",
              tools: [
                {
                  name: "get_weather",
                  description: "Get weather",
                  parameters: {
                    type: "object",
                    properties: {
                      location: { type: "string" }
                    },
                    required: [ "location" ]
                  }
                }
              ],
              tool_choice: { name: "get_weather" }
            )
          end
        end

        test "required tool choice is cleared after the first tool call" do
          tool_call = {
            id: "call_weather", type: "function",
            function: { name: "get_weather", arguments: { location: "Boston" }.to_json }
          }
          replies = [
            { message: { role: "assistant", tool_calls: [ tool_call ] }, finish_reason: "tool_calls" },
            { message: { role: "assistant", content: "It's sunny in Boston." }, finish_reason: "stop" }
          ]
          responses = replies.map do |reply|
            body = {
              id: "weather-completion", object: "chat.completion", created: 1,
              model: "google/gemini-2.0-flash-001", choices: [ reply.merge(index: 0) ]
            }
            { headers: { "Content-Type" => "application/json" }, body: body.to_json }
          end
          requests = []
          stub_request(:post, "https://openrouter.ai/api/v1/chat/completions").to_return do |request|
            requests << JSON.parse(request.body)
            responses.fetch(requests.size - 1)
          end

          response = TestAgent.common_format_tool_choice_required.generate_now

          assert_equal "It's sunny in Boston.", response.message.content
          assert_equal 2, requests.size
          assert_equal "required", requests.first["tool_choice"]
          assert_equal "call_weather", requests.last["messages"].last["tool_call_id"]
          assert_nil requests.last["tool_choice"]
        end

        ################################################################################
        # This automatically runs all the tests for the test actions
        ################################################################################
        [
          :common_format_parameters,
          :common_format_input_schema,
          :common_format_multiple_tools,
          :common_format_tool_choice_auto,
          :common_format_tool_choice_required,
          :common_format_tool_choice_specific
        ].each do |action_name|
          test_request_builder(TestAgent, action_name, :generate_now, TestAgent.const_get(action_name.to_s.upcase, true))
        end
      end
    end
  end
end
