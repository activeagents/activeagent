# frozen_string_literal: true

require "test_helper"
require "ruby_llm"
require "active_agent/providers/ruby_llm_provider"

class RubyLLMMessagesTypesTest < ActiveSupport::TestCase
  def serialize_messages(messages)
    type = ActiveAgent::Providers::RubyLLM::Messages::MessagesType.new
    type.serialize(type.cast(messages))
  end

  test "consecutive assistant text followed by assistant tool_calls with nil content preserves tool_calls" do
    tool_calls = [ { id: "call_1", type: "function", function: { name: "weather", arguments: '{"city":"Paris"}' } } ]
    messages = [
      { role: "user", content: "Weather in Paris?" },
      { role: "assistant", content: "Let me look that up." },
      { role: "assistant", content: nil, tool_calls: tool_calls },
      { role: "tool", tool_call_id: "call_1", content: '{"temp":20}' }
    ]

    result = serialize_messages(messages)

    assert_equal 4, result.size
    assert_equal "Let me look that up.", result[1][:content]
    assert_nil result[1][:tool_calls]
    assert_equal tool_calls, result[2][:tool_calls]
    assert_equal "tool", result[3][:role]
    assert_equal "call_1", result[3][:tool_call_id]
  end

  test "assistant tool_calls with nil content followed by assistant text preserves tool_calls" do
    tool_calls = [ { id: "call_1", type: "function", function: { name: "weather", arguments: "{}" } } ]
    messages = [
      { role: "assistant", content: nil, tool_calls: tool_calls },
      { role: "assistant", content: "Follow up." }
    ]

    result = serialize_messages(messages)

    assert_equal 2, result.size
    assert_equal tool_calls, result[0][:tool_calls]
    assert_equal "Follow up.", result[1][:content]
  end

  test "consecutive assistant text followed by assistant tool_calls with empty content does not drop tool_calls" do
    tool_calls = [ { id: "call_2", type: "function", function: { name: "search", arguments: '{"q":"ruby"}' } } ]
    messages = [
      { role: "assistant", content: "Checking now." },
      { role: "assistant", content: "", tool_calls: tool_calls }
    ]

    result = serialize_messages(messages)

    assert_equal 2, result.size
    assert_equal "Checking now.", result[0][:content]
    assert_equal tool_calls, result[1][:tool_calls]
  end

  test "consecutive user messages mixing String and Array content merge cleanly" do
    messages = [
      { role: "user", content: "First line" },
      { role: "user", content: [ { type: "text", text: "Second line" } ] }
    ]

    result = serialize_messages(messages)

    assert_equal 1, result.size
    assert_equal [
      { type: "text", text: "First line" },
      { type: "text", text: "Second line" }
    ], result[0][:content]
  end

  test "consecutive messages with nil content merge cleanly without crashing" do
    nil_first = serialize_messages([
      { role: "assistant", content: nil },
      { role: "assistant", content: "Later" }
    ])
    nil_second = serialize_messages([
      { role: "assistant", content: "Earlier" },
      { role: "assistant", content: nil }
    ])

    assert_equal 1, nil_first.size
    assert_equal "Later", nil_first[0][:content]
    assert_equal 1, nil_second.size
    assert_equal "Earlier", nil_second[0][:content]
  end

  test "consecutive plain text user messages and consecutive tool messages retain existing behavior" do
    messages = [
      { role: "user", content: "Hello" },
      { role: "user", content: " world" },
      { role: "tool", tool_call_id: "c1", content: "r1" },
      { role: "tool", tool_call_id: "c2", content: "r2" }
    ]

    result = serialize_messages(messages)

    assert_equal 3, result.size
    assert_equal "Hello world", result[0][:content]
    assert_equal "c1", result[1][:tool_call_id]
    assert_equal "c2", result[2][:tool_call_id]
  end
end
