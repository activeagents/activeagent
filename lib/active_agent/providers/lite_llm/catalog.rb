# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module ActiveAgent
  module Providers
    module LiteLLM
      # The aliases a LiteLLM proxy serves, from its GET /model/info: each
      # alias's mode (chat or embedding), context window and whether it calls
      # tools. The aliases are the proxy's own names, so no registry lists
      # them. A virtual key that may not read /model/info (401/403), or an
      # older proxy (404), gets the names alone from GET /v1/models.
      #
      #   catalog = Catalog.new(base_url: "http://localhost:4000/v1")
      #   catalog.models.select(&:embedding?).map(&:name) # => ["emb-small"]
      #   catalog.model_info("gpt-4.1-mini").max_input_tokens # => 1047576
      class Catalog
        class Error < StandardError; end
        # The proxy does not serve the alias asked about.
        class NotFoundError < Error; end

        Model = Struct.new(:name, :mode, :max_input_tokens, :supports_function_calling, keyword_init: true) do
          # An alias with no reported mode is a chat model, as the proxy treats it.
          def chat?
            mode.nil? || mode == "chat"
          end

          def embedding?
            mode == "embedding"
          end
        end

        # @param base_url [String] the proxy's OpenAI-compatible endpoint
        # @param api_key [String, nil] sent as a Bearer token when present
        def initialize(base_url:, api_key: nil)
          @origin = base_url.to_s.chomp("/").delete_suffix("/v1")
          @api_key = api_key.presence
        end

        # The chat and embedding aliases, by name.
        #
        # @return [Array<Model>]
        # @raise [Error] when the proxy cannot be read
        def models
          response = get("/model/info")
          if response.code.to_i == 200
            return Array(parse(response)["data"]).filter_map { |entry| from_info(entry) }.uniq(&:name).sort_by(&:name)
          end
          raise Error, "#{@origin}/model/info responded #{response.code}" unless %w[401 403 404].include?(response.code)

          response = get("/v1/models")
          raise Error, "#{@origin}/v1/models responded #{response.code}" unless response.code.to_i == 200

          Array(parse(response)["data"]).filter_map { |entry| Model.new(name: entry["id"]) if entry["id"].present? }.uniq(&:name).sort_by(&:name)
        end

        # @param name [String]
        # @return [Model]
        # @raise [NotFoundError] when the proxy does not serve +name+
        def model_info(name)
          models.find { |model| model.name == name.to_s } || raise(NotFoundError, "#{@origin} does not serve #{name}")
        end

        private

        def from_info(entry)
          info = entry["model_info"] || {}
          return unless entry["model_name"].present? && [ nil, "chat", "embedding" ].include?(info["mode"])

          Model.new(
            name: entry["model_name"],
            mode: info["mode"],
            max_input_tokens: info["max_input_tokens"],
            supports_function_calling: info["supports_function_calling"]
          )
        end

        def get(path)
          uri = URI.parse("#{@origin}#{path}")
          headers = { "Accept" => "application/json" }
          headers["Authorization"] = "Bearer #{@api_key}" if @api_key
          Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 10, read_timeout: 10) do |http|
            http.get(uri.request_uri, headers)
          end
        rescue SystemCallError, SocketError, Net::OpenTimeout, Net::ReadTimeout => e
          raise Error, "Could not reach the LiteLLM proxy at #{@origin} (#{e.message})"
        end

        def parse(response)
          data = JSON.parse(response.body.to_s)
          data.is_a?(Hash) ? data : {}
        rescue JSON::ParserError
          raise Error, "#{@origin} did not return JSON"
        end
      end
    end
  end
end
