# frozen_string_literal: true

require "test_helper"

# Rails names its MySQL adapters Mysql2 and Trilogy. Both connect to MySQL,
# which has neither strftime nor json_array_length.
class ActionAgentAdapterAwareTest < ActiveSupport::TestCase
  Connection = Struct.new(:adapter_name)

  def model_on(adapter_name)
    connection = Connection.new(adapter_name)
    Class.new do
      include ActionAgent::AdapterAware
      define_singleton_method(:connection) { connection }
    end
  end

  %w[Mysql2 Trilogy].each do |adapter_name|
    test "#{adapter_name} buckets hours with DATE_FORMAT" do
      assert_equal "DATE_FORMAT(timestamp, '%Y-%m-%d %H:00:00')", model_on(adapter_name).hour_bucket_sql
    end

    test "#{adapter_name} finds non-empty JSON arrays with JSON_LENGTH" do
      assert_equal "COALESCE(JSON_LENGTH(tool_calls), 0) > 0",
                   model_on(adapter_name).json_array_not_empty_sql(:tool_calls)
    end
  end

  test "a Trilogy app finds generations with tool calls with JSON_LENGTH" do
    sql = ActionAgent::AgentGeneration.connection.stub(:adapter_name, "Trilogy") do
      ActionAgent::AgentGeneration.with_tool_calls.to_sql
    end

    assert_includes sql, "COALESCE(JSON_LENGTH(tool_calls), 0) > 0"
  end
end
