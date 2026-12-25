# frozen_string_literal: true

require_relative "../open_ai/chat/_types"
require_relative "../open_ai/embedding/_types"
require_relative "options"
require_relative "catalog"

module ActiveAgent
  module Providers
    module LiteLLM
      # A LiteLLM proxy speaks the OpenAI Chat API, so requests use the same
      # shape. This delegates entirely to OpenAI::Chat::RequestType.
      RequestType = ActiveAgent::Providers::OpenAI::Chat::RequestType
    end
  end
end
