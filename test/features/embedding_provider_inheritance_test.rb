# frozen_string_literal: true

require "test_helper"

class EmbeddingProviderInheritanceTest < ActiveSupport::TestCase
  class ParentAgent < ActiveAgent::Base
    embed_with :openai, model: "parent-model", dimensions: 9
  end

  class ChildAgent < ParentAgent
    embed_with :mock, dimensions: 3
  end

  test "a child can embed with a different provider" do
    response = ChildAgent.embed(input: "sample").embed_now

    assert_equal 3, response.data.first.fetch(:embedding).size
    assert_not_equal "parent-model", ChildAgent.embed_options[:model]
    assert_equal "parent-model", ParentAgent.embed_options[:model]
  end

  test "an alias for the same provider inherits options with child overrides" do
    config = { "alias_for_openai" => { service: "OpenAI" } }
    child = ActiveAgent.stub(:configuration, config) do
      Class.new(ParentAgent) { embed_with :alias_for_openai, dimensions: 4 }
    end

    assert_equal "parent-model", child.embed_options[:model]
    assert_equal 4, child.embed_options[:dimensions]
    assert_equal 9, ParentAgent.embed_options[:dimensions]
  end

  test "providers inferred from their names also drop options on a switch" do
    ActiveAgent.stub(:configuration, {}) do
      parent = Class.new(ActiveAgent::Base) { embed_with :openai, dimensions: 8 }
      child = Class.new(parent) { embed_with :mock }

      assert_not child.embed_options.key?(:dimensions)
    end
  end
end
