# frozen_string_literal: true

require "test_helper"

class PromptProviderInheritanceTest < ActiveSupport::TestCase
  class ParentAgent < ActiveAgent::Base
    generate_with :openai, model: "parent-model", temperature: 0.2, instructions: "Parent instructions"
  end

  class ChildAgent < ParentAgent
    generate_with :mock, temperature: 0.7
  end

  test "a child switching to a different provider drops parent options" do
    assert_equal ActiveAgent::Providers::MockProvider, ChildAgent.prompt_provider_klass
    assert_not_equal "parent-model", ChildAgent.prompt_options[:model]
    assert_equal 0.7, ChildAgent.prompt_options[:temperature]
    assert_equal "parent-model", ParentAgent.prompt_options[:model]
    assert_equal 0.2, ParentAgent.prompt_options[:temperature]
  end

  test "an alias for the same provider inherits options with child overrides" do
    config = { "alias_for_openai" => { service: "OpenAI" } }
    child = ActiveAgent.stub(:configuration, config) do
      Class.new(ParentAgent) { generate_with :alias_for_openai, temperature: 0.5 }
    end

    assert_equal "parent-model", child.prompt_options[:model]
    assert_equal 0.5, child.prompt_options[:temperature]
    assert_nil child.prompt_options[:instructions]
    assert_equal 0.2, ParentAgent.prompt_options[:temperature]
  end

  test "providers inferred from their names also drop options on a switch" do
    ActiveAgent.stub(:configuration, {}) do
      parent = Class.new(ActiveAgent::Base) do
        generate_with :openai, model: "gpt-4o", temperature: 0.2, api_key: "sk-parent"
      end
      child = Class.new(parent) { generate_with :mock }

      assert_equal ActiveAgent::Providers::MockProvider, child.prompt_provider_klass
      assert_not child.prompt_options.key?(:model)
      assert_not child.prompt_options.key?(:temperature)
      assert_not child.prompt_options.key?(:api_key)
    end
  end

  test "an inline parent switching to a configured alias of the same provider keeps inherited options" do
    parent = ActiveAgent.stub(:configuration, {}) do
      Class.new(ActiveAgent::Base) do
        generate_with :openai, model: "gpt-4o", temperature: 0.2, instructions: "Parent instructions"
      end
    end

    config = { "alias_for_openai" => { service: "OpenAI" } }
    child = ActiveAgent.stub(:configuration, config) do
      Class.new(parent) { generate_with :alias_for_openai, temperature: 0.8 }
    end

    assert_equal "gpt-4o", child.prompt_options[:model]
    assert_equal 0.8, child.prompt_options[:temperature]
    assert_nil child.prompt_options[:instructions]
  end
  test "a configured alias keeps its own credentials instead of the parent's inline key" do
    parent = ActiveAgent.stub(:configuration, {}) do
      Class.new(ActiveAgent::Base) do
        generate_with :openai, model: "gpt-4o", api_key: "sk-parent", base_url: "https://parent.example.com/v1"
      end
    end

    config = {
      "alias_for_openai" => {
        service: "OpenAI",
        api_key: "sk-alias",
        base_url: "https://alias.example.com/v1"
      }
    }
    child = ActiveAgent.stub(:configuration, config) do
      Class.new(parent) { generate_with :alias_for_openai }
    end

    assert_equal "sk-alias", child.prompt_options[:api_key]
    assert_equal "https://alias.example.com/v1", child.prompt_options[:base_url]
    assert_equal "gpt-4o", child.prompt_options[:model]
    assert_equal "sk-parent", parent.prompt_options[:api_key]
  end

  test "an alias endpoint without its own key does not inherit the parent's key" do
    parent = ActiveAgent.stub(:configuration, {}) do
      Class.new(ActiveAgent::Base) do
        generate_with :openai, model: "gpt-4o", api_key: "sk-parent"
      end
    end

    config = {
      "alias_for_openai" => {
        service: "OpenAI",
        base_url: "https://alias.example.com/v1"
      }
    }
    child = ActiveAgent.stub(:configuration, config) do
      Class.new(parent) { generate_with :alias_for_openai }
    end

    assert_not child.prompt_options.key?(:api_key)
    assert_equal "https://alias.example.com/v1", child.prompt_options[:base_url]
    assert_equal "gpt-4o", child.prompt_options[:model]
  end
end
