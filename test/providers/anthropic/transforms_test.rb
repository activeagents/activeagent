# frozen_string_literal: true

require "test_helper"
require_relative "../../../lib/active_agent/providers/anthropic_provider"
require_relative "../../../lib/active_agent/providers/anthropic/request"

module Providers
  module Anthropic
    class TransformsTest < ActiveSupport::TestCase
      private

      def transforms
        ActiveAgent::Providers::Anthropic::Transforms
      end

      # gem_to_hash tests
      test "gem_to_hash converts object to hash" do
        mock_object = Minitest::Mock.new
        mock_object.expect(:to_json, '{"role":"user","content":"hello"}')

        result = transforms.gem_to_hash(mock_object)

        assert_equal({ role: "user", content: "hello" }, result)
        mock_object.verify
      end

      # normalize_params tests
      test "normalize_params normalizes messages" do
        params = { messages: [ { role: "user", content: "hello" } ] }

        result = transforms.normalize_params(params)

        assert_equal 1, result[:messages].size
        assert_equal :user, result[:messages][0][:role]
        assert_equal [ { type: "text", text: "hello" } ], result[:messages][0][:content]
      end

      test "normalize_params normalizes system" do
        params = { system: "You are helpful" }

        result = transforms.normalize_params(params)

        assert_equal "You are helpful", result[:system]
      end

      test "normalize_params does not modify original" do
        params = { messages: [ { role: "user", content: "hello" } ] }
        original = params.dup

        transforms.normalize_params(params)

        assert_equal original, params
      end

      test "requests normalize the common none tool choice for stable and beta APIs" do
        [ nil, "mcp-client-2025-04-04" ].each do |beta|
          request = ActiveAgent::Providers::Anthropic::Request.new(
            model: "claude-haiku-4-5",
            messages: [ { role: "user", content: "Hello" } ],
            tools: [ { name: "lookup", parameters: { type: "object" } } ],
            tool_choice: "none",
            anthropic_beta: beta
          )

          assert_equal :none, request.tool_choice.type.to_sym
          serialized = request.serialize
          assert_equal({ type: "none" }, serialized[:tool_choice])
          assert_equal "lookup", serialized[:tools].first[:name]
        end
      end

      # normalize_params response_format -> output_config tests
      test "normalize_params derives output_config from a json_schema response_format" do
        params = {
          messages:        [ { role: "user", content: "hello" } ],
          response_format: { type: "json_schema", json_schema: { schema: { type: "object" } } }
        }

        result = transforms.normalize_params(params)

        assert_equal "json_schema", result[:output_config][:format][:type]
        assert_not result.key?(:response_format)
      end

      # `output_config` carries `effort` as well as `format`, so a caller who
      # sets both must keep both.
      test "normalize_params keeps a caller's output_config alongside a json_schema response_format" do
        params = {
          messages:        [ { role: "user", content: "hello" } ],
          response_format: { type: "json_schema", json_schema: { schema: { type: "object" } } },
          output_config:   { effort: "high" }
        }

        result = transforms.normalize_params(params)

        assert_equal "high", result[:output_config][:effort]
        assert_equal "json_schema", result[:output_config][:format][:type]
      end

      test "normalize_params lets the caller's own output_config win" do
        schema = { type: "object", properties: { a: { type: "string" } } }

        params = {
          messages:        [ { role: "user", content: "hello" } ],
          response_format: { type: "json_schema", json_schema: { schema: { type: "object" } } },
          output_config:   { format: { type: "json_schema", schema: schema } }
        }

        result = transforms.normalize_params(params)

        assert_equal schema[:properties], result[:output_config][:format][:schema][:properties]
      end

      test "normalize_params leaves a caller's output_config alone without a response_format" do
        params = { messages: [ { role: "user", content: "hello" } ], output_config: { effort: "low" } }

        result = transforms.normalize_params(params)

        assert_equal({ effort: "low" }, result[:output_config])
      end

      # Anthropic's `format.type` is only ever `json_schema` and `schema` is
      # required, so a schema-less request has no output_config to build —
      # sending one would be rejected.
      test "normalize_params adds no output_config for a format Anthropic cannot express" do
        params = { messages: [ { role: "user", content: "hello" } ], response_format: { type: "json_object" } }

        result = transforms.normalize_params(params)

        assert_not result.key?(:output_config)
      end

      # The prompt layer resolves a named schema to its Hash first, so a bare
      # String here is a caller that skipped that step — it must not raise.
      test "normalize_params adds no output_config when json_schema carries no schema" do
        params = { messages: [ { role: "user", content: "hello" } ], response_format: { type: "json_schema", json_schema: "named_elsewhere" } }

        result = transforms.normalize_params(params)

        assert_not result.key?(:output_config)
      end

      # normalize_messages tests
      test "normalize_messages converts string to user message" do
        result = transforms.normalize_messages([ "hello" ])

        assert_equal 1, result.size
        assert_equal :user, result[0][:role]
        assert_equal [ { type: "text", text: "hello" } ], result[0][:content]
      end

      test "normalize_messages merges consecutive same-role messages" do
        messages = [
          { role: "user", content: "hello" },
          { role: "user", content: "world" }
        ]

        result = transforms.normalize_messages(messages)

        assert_equal 1, result.size
        assert_equal :user, result[0][:role]
        assert_equal 2, result[0][:content].size
        assert_equal "hello", result[0][:content][0][:text]
        assert_equal "world", result[0][:content][1][:text]
      end

      test "normalize_messages keeps different-role messages separate" do
        messages = [
          { role: "user", content: "hello" },
          { role: "assistant", content: "hi there" }
        ]

        result = transforms.normalize_messages(messages)

        assert_equal 2, result.size
        assert_equal :user, result[0][:role]
        assert_equal :assistant, result[1][:role]
      end

      test "normalize_messages defaults to user role" do
        result = transforms.normalize_messages([ { content: "hello" } ])

        assert_equal :user, result[0][:role]
      end

      test "normalize_messages handles text key" do
        result = transforms.normalize_messages([ { role: "assistant", text: "hello" } ])

        assert_equal :assistant, result[0][:role]
        assert_equal [ { type: "text", text: "hello" } ], result[0][:content]
      end

      test "normalize_messages returns nil for nil" do
        assert_nil transforms.normalize_messages(nil)
      end

      # normalize_system tests
      test "normalize_system keeps string unchanged" do
        result = transforms.normalize_system("You are helpful")

        assert_equal "You are helpful", result
      end

      test "normalize_system converts hash to array" do
        result = transforms.normalize_system({ text: "You are helpful" })

        assert_equal 1, result.size
        assert_equal "text", result[0][:type]
        assert_equal "You are helpful", result[0][:text]
      end

      test "normalize_system normalizes array of blocks" do
        result = transforms.normalize_system([ "You are helpful", { text: "Be concise" } ])

        assert_equal 2, result.size
        assert_equal "text", result[0][:type]
        assert_equal "You are helpful", result[0][:text]
        assert_equal "text", result[1][:type]
        assert_equal "Be concise", result[1][:text]
      end

      # normalize_system_block tests
      test "normalize_system_block converts string to text block" do
        result = transforms.normalize_system_block("You are helpful")

        assert_equal({ type: "text", text: "You are helpful" }, result)
      end

      test "normalize_system_block adds type to hash" do
        result = transforms.normalize_system_block({ text: "You are helpful" })

        assert_equal "text", result[:type]
        assert_equal "You are helpful", result[:text]
      end

      test "normalize_system_block keeps complete hash unchanged" do
        block = { type: "text", text: "hello", cache_control: { type: "ephemeral" } }

        assert_equal block, transforms.normalize_system_block(block)
      end

      # normalize_content tests
      test "normalize_content converts string to text block array" do
        content = "hello world"

        result =  transforms.normalize_content(content)

        assert_equal 1, result.size
        assert_equal "text", result[0][:type]
        assert_equal "hello world", result[0][:text]
      end

      test "normalize_content handles array of items" do
        content = [ "hello", { text: "world" } ]

        result =  transforms.normalize_content(content)

        assert_equal 2, result.size
        assert_equal "text", result[0][:type]
        assert_equal "hello", result[0][:text]
        assert_equal "text", result[1][:type]
        assert_equal "world", result[1][:text]
      end

      test "normalize_content expands hash with multiple content keys" do
        content = { text: "hello", image: "http://example.com/image.jpg" }

        result =  transforms.normalize_content(content)

        assert_equal 2, result.size
        assert_equal "text", result[0][:type]
        assert_equal "hello", result[0][:text]
        assert_equal "image", result[1][:type]
      end

      test "normalize_content handles hash with single content key" do
        content = { text: "hello" }

        result =  transforms.normalize_content(content)

        assert_equal 1, result.size
        assert_equal "text", result[0][:type]
        assert_equal "hello", result[0][:text]
      end

      test "normalize_content returns empty array for nil" do
        content = nil

        result =  transforms.normalize_content(content)

        assert_equal [], result
      end

      # normalize_content_item tests
      test "normalize_content_item converts string to text block" do
        item = "hello"

        result =  transforms.normalize_content_item(item)

        assert_equal({ type: "text", text: "hello" }, result)
      end

      test "normalize_content_item adds type to text hash" do
        item = { text: "hello" }

        result =  transforms.normalize_content_item(item)

        assert_equal "text", result[:type]
        assert_equal "hello", result[:text]
      end

      test "normalize_content_item normalizes image hash" do
        item = { image: "http://example.com/image.jpg" }

        result =  transforms.normalize_content_item(item)

        assert_equal "image", result[:type]
        assert_equal "url", result[:source][:type]
        assert_equal "http://example.com/image.jpg", result[:source][:url]
      end

      test "normalize_content_item normalizes document hash" do
        item = { document: "http://example.com/doc.pdf" }

        result =  transforms.normalize_content_item(item)

        assert_equal "document", result[:type]
        assert_equal "url", result[:source][:type]
        assert_equal "http://example.com/doc.pdf", result[:source][:url]
      end

      test "normalize_content_item identifies tool_result" do
        item = { tool_use_id: "123", content: "result" }

        result =  transforms.normalize_content_item(item)

        assert_equal "tool_result", result[:type]
        assert_equal "123", result[:tool_use_id]
      end

      test "normalize_content_item identifies tool_use" do
        item = { id: "123", name: "get_weather", input: { location: "NYC" } }

        result =  transforms.normalize_content_item(item)

        assert_equal "tool_use", result[:type]
        assert_equal "123", result[:id]
        assert_equal "get_weather", result[:name]
      end

      test "normalize_content_item returns hash with type unchanged" do
        item = { type: "text", text: "hello" }

        result =  transforms.normalize_content_item(item)

        assert_equal item, result
      end

      # normalize_source tests
      test "normalize_source wraps URL string in url source type" do
        source = "http://example.com/image.jpg"

        result =  transforms.normalize_source(source)

        assert_equal "url", result[:type]
        assert_equal "http://example.com/image.jpg", result[:url]
      end

      test "normalize_source parses data URI" do
        source = "data:image/png;base64,iVBORw0KGgoAAAANS"

        result =  transforms.normalize_source(source)

        assert_equal "base64", result[:type]
        assert_equal "image/png", result[:media_type]
        assert_equal "iVBORw0KGgoAAAANS", result[:data]
      end

      test "normalize_source handles data URI without base64 marker" do
        source = "data:text/plain,hello%20world"

        result =  transforms.normalize_source(source)

        assert_equal "base64", result[:type]
        assert_equal "text/plain", result[:media_type]
        assert_equal "hello%20world", result[:data]
      end

      test "normalize_source adds type to hash with data and media_type" do
        source = { data: "iVBORw0KGgoAAAANS", media_type: "image/png" }

        result =  transforms.normalize_source(source)

        assert_equal "base64", result[:type]
        assert_equal "iVBORw0KGgoAAAANS", result[:data]
        assert_equal "image/png", result[:media_type]
      end

      test "normalize_source returns hash with type unchanged" do
        source = { type: "url", url: "http://example.com/image.jpg" }

        result =  transforms.normalize_source(source)

        assert_equal source, result
      end

      # parse_data_uri tests
      test "parse_data_uri extracts media type and data from data URI" do
        data_uri = "data:image/png;base64,iVBORw0KGgoAAAANS"

        result =  transforms.parse_data_uri(data_uri)

        assert_equal "base64", result[:type]
        assert_equal "image/png", result[:media_type]
        assert_equal "iVBORw0KGgoAAAANS", result[:data]
      end

      test "parse_data_uri handles data URI without base64 marker" do
        data_uri = "data:text/plain,hello"

        result =  transforms.parse_data_uri(data_uri)

        assert_equal "base64", result[:type]
        assert_equal "text/plain", result[:media_type]
        assert_equal "hello", result[:data]
      end

      test "parse_data_uri returns url fallback for invalid data URI" do
        data_uri = "not-a-data-uri"

        result =  transforms.parse_data_uri(data_uri)

        assert_equal "url", result[:type]
        assert_equal "not-a-data-uri", result[:url]
      end

      # compress_content tests
      test "compress_content compresses message content" do
        hash = {
          messages: [
            { role: "user", content: [ { type: "text", text: "hello" } ] }
          ]
        }

        result =  transforms.compress_content(hash)

        assert_equal "hello", result[:messages][0][:content]
      end

      test "compress_content compresses system content" do
        hash = {
          system: [ { type: "text", text: "You are helpful" } ]
        }

        result =  transforms.compress_content(hash)

        assert_equal "You are helpful", result[:system]
      end

      # A single text block that carries more than its text (cache_control,
      # citations) cannot become a bare string without losing that field.
      test "compress_content keeps a single text block that carries cache_control" do
        block = { type: "text", text: "Long reference document", cache_control: { type: "ephemeral" } }
        hash = {
          system: [ block.dup ],
          messages: [ { role: "user", content: [ block.dup ] } ]
        }

        result = transforms.compress_content(hash)

        assert_equal [ block ], result[:system]
        assert_equal [ block ], result[:messages][0][:content]
      end

      test "compress_content still compresses a single text block whose other fields are nil" do
        hash = { system: [ { type: "text", text: "You are helpful", cache_control: nil } ] }

        result = transforms.compress_content(hash)

        assert_equal "You are helpful", result[:system]
      end

      test "a request keeps cache_control on a single system and message text block" do
        system_block  = { type: "text", text: "You are helpful", cache_control: { type: "ephemeral" } }
        message_block = { type: "text", text: "Long reference document", cache_control: { type: "ephemeral" } }

        serialized = ActiveAgent::Providers::Anthropic::Request.new(
          model: "claude-sonnet-4-5",
          system: [ system_block ],
          messages: [ { role: "user", content: [ message_block ] } ]
        ).serialize

        assert_equal [ system_block ], serialized[:system]
        assert_equal [ message_block ], serialized[:messages][0][:content]
      end

      test "a request sends the instruction blocks PromptCaching builds as its system prompt" do
        one = ActiveAgent::PromptCaching.blocks([ "Refund policy." ], provider: :anthropic, model: "claude-sonnet-4-5")
        two = ActiveAgent::PromptCaching.blocks([ "Refund policy.", "Open tickets." ], provider: :anthropic, model: "claude-sonnet-4-5")

        serialized = [ one, two ].map do |blocks|
          ActiveAgent::Providers::Anthropic::Request.new(
            model: "claude-sonnet-4-5", instructions: blocks, messages: [ { role: "user", content: "Hello" } ]
          ).serialize[:system]
        end

        breakpoint = { type: "ephemeral" }
        assert_equal [ { type: "text", text: "Refund policy.", cache_control: breakpoint } ], serialized.first
        assert_equal [
          { type: "text", text: "Refund policy.", cache_control: breakpoint },
          { type: "text", text: "\n\nOpen tickets.", cache_control: breakpoint }
        ], serialized.last
      end

      test "compress_content leaves multi-block content as array" do
        hash = {
          messages: [
            { role: "user", content: [
              { type: "text", text: "hello" },
              { type: "text", text: "world" }
            ] }
          ]
        }

        result =  transforms.compress_content(hash)

        assert result[:messages][0][:content].is_a?(Array)
        assert_equal 2, result[:messages][0][:content].size
      end

      test "compress_content returns non-hash input unchanged" do
        input = "not a hash"

        result =  transforms.compress_content(input)

        assert_equal "not a hash", result
      end

      # compress_message_content! tests
      test "compress_message_content! converts single text block to string" do
        msg = { content: [ { type: "text", text: "hello" } ] }

         transforms.compress_message_content!(msg)

        assert_equal "hello", msg[:content]
      end

      test "compress_message_content! leaves non-array content unchanged" do
        msg = { content: "hello" }

         transforms.compress_message_content!(msg)

        assert_equal "hello", msg[:content]
      end

      test "compress_message_content! leaves multi-block content unchanged" do
        msg = { content: [
          { type: "text", text: "hello" },
          { type: "text", text: "world" }
        ] }
        original = msg[:content].dup

         transforms.compress_message_content!(msg)

        assert_equal original, msg[:content]
      end

      test "compress_message_content! leaves non-text blocks unchanged" do
        msg = { content: [ { type: "image", source: { type: "url", url: "http://example.com" } } ] }
        original = msg[:content].dup

         transforms.compress_message_content!(msg)

        assert_equal original, msg[:content]
      end

      # cleanup_serialized_request tests
      test "cleanup_serialized_request removes response-only fields from messages" do
        hash = {
          messages: [
            { role: "assistant", content: "hello", id: "msg_123", model: "claude-3", stop_reason: "end_turn", type: "message", usage: { input_tokens: 10 } }
          ]
        }

        result = transforms.cleanup_serialized_request(hash, {})

        # Assert on key absence rather than on nil: a present-but-nil key is
        # exactly what the API rejects with "Extra inputs are not permitted".
        assert_equal %i[content role], result[:messages][0].keys.sort
        assert_equal "hello", result[:messages][0][:content]
      end

      # `diagnostics` joined the response model in anthropic 1.74.0, after
      # `container` had already caused an outage. The allowlist is what keeps
      # whichever field the gem adds next from doing the same.
      test "cleanup_serialized_request strips a response field added after the denylist was written" do
        hash = {
          messages: [
            { role: "assistant", content: "hello", diagnostics: nil, container: nil }
          ]
        }

        result = transforms.cleanup_serialized_request(hash, {})

        assert_equal %i[content role], result[:messages][0].keys.sort
      end

      test "cleanup_serialized_request strips a response field the gem has not shipped yet" do
        hash = {
          messages: [
            { role: "assistant", content: "hello", some_future_response_field: { nested: true } }
          ]
        }

        result = transforms.cleanup_serialized_request(hash, {})

        assert_equal %i[content role], result[:messages][0].keys.sort
      end

      test "cleanup_serialized_request keeps the beta-only request keys" do
        hash = {
          messages: [
            { role: "system", content: "hello", clear_at: "next_user_message", output_config: { effort: "low" } }
          ]
        }

        result = transforms.cleanup_serialized_request(hash, {})

        # Asserting the whole message, not just its keys: the point is that the
        # beta-only fields survive with their values intact.
        assert_equal(
          { role: "system", content: "hello", clear_at: "next_user_message", output_config: { effort: "low" } },
          result[:messages][0]
        )
      end

      # `container` is emitted on every Messages API response (null unless the code
      # execution tool ran) and is replayed by multi-turn requests and the
      # json_object emulation retry, which Anthropic rejects with
      # "messages.N.container: Extra inputs are not permitted".
      test "cleanup_serialized_request strips the response-only container from messages" do
        hash = {
          messages: [
            { role: "assistant", content: "hello", container: nil, id: "msg_123" }
          ]
        }

        result = transforms.cleanup_serialized_request(hash, {})

        # A present-but-nil key is what the API rejects, so assert on key absence
        # rather than on the value being nil.
        assert_not result[:messages][0].key?(:container)
        assert_equal "hello", result[:messages][0][:content]
      end

      test "cleanup_serialized_request strips a populated container from messages" do
        hash = {
          messages: [
            { role: "assistant", content: "hello", container: { id: "cont_123" } }
          ]
        }

        result = transforms.cleanup_serialized_request(hash, {})

        assert_not result[:messages][0].key?(:container)
        assert_equal "hello", result[:messages][0][:content]
      end

      test "cleanup_serialized_request keeps the request-level container parameter" do
        hash = {
          model:     "claude-3",
          messages:  [ { role: "user", content: "hello" } ],
          container: { id: "cont_123" }
        }

        result = transforms.cleanup_serialized_request(hash, {})

        assert_equal({ id: "cont_123" }, result[:container])
      end

      test "cleanup_serialized_request compresses content" do
        hash = {
          messages: [
            { role: "user", content: [ { type: "text", text: "hello" } ] }
          ]
        }

        result =  transforms.cleanup_serialized_request(hash, {})

        assert_equal "hello", result[:messages][0][:content]
      end

      test "cleanup_serialized_request removes empty mcp_servers" do
        hash = { mcp_servers: [], model: "claude-3" }

        result =  transforms.cleanup_serialized_request(hash, {})

        assert_nil result[:mcp_servers]
        assert_equal "claude-3", result[:model]
      end

      test "cleanup_serialized_request keeps non-empty mcp_servers" do
        hash = {
          mcp_servers: [
            { type: "url", name: "stripe", url: "https://mcp.stripe.com" }
          ],
          model: "claude-3"
        }

        result = transforms.cleanup_serialized_request(hash, {})

        assert_not_nil result[:mcp_servers]
        assert_equal 1, result[:mcp_servers].length
        assert_equal "stripe", result[:mcp_servers][0][:name]
      end

      test "cleanup_serialized_request removes empty stop_sequences" do
        hash = { stop_sequences: [], model: "claude-3" }

        result =  transforms.cleanup_serialized_request(hash, {})

        assert_nil result[:stop_sequences]
      end

      test "cleanup_serialized_request removes default values except max_tokens" do
        defaults = { temperature: 1.0, top_p: 1.0, max_tokens: 4096 }
        hash = { temperature: 1.0, top_p: 0.9, max_tokens: 4096, model: "claude-3" }

        result =  transforms.cleanup_serialized_request(hash, defaults)

        assert_nil result[:temperature]
        assert_equal 0.9, result[:top_p]
        assert_equal 4096, result[:max_tokens] # Should not be removed
      end

      # Integration tests
      test "full message normalization with consecutive same-role messages" do
        messages = [
          { role: "user", content: "Hello" },
          { role: "user", content: "How are you?" },
          { role: "assistant", content: "I'm fine" },
          { role: "assistant", content: "Thanks for asking" }
        ]

        result =  transforms.normalize_messages(messages)

        assert_equal 2, result.size
        assert_equal :user, result[0][:role]
        assert_equal 2, result[0][:content].size
        assert_equal :assistant, result[1][:role]
        assert_equal 2, result[1][:content].size
      end

      test "full content normalization with mixed types" do
        content = {
          text: "Check this image",
          image: "http://example.com/image.jpg",
          document: "data:application/pdf;base64,JVBERi0xLjQ"
        }

        result =  transforms.normalize_content(content)

        assert_equal 3, result.size
        assert_equal "text", result[0][:type]
        assert_equal "image", result[1][:type]
        assert_equal "document", result[2][:type]
      end

      test "round-trip normalization and compression" do
        original = {
          messages: [
            { role: "user", content: "hello" }
          ],
          system: "You are helpful"
        }

        normalized =  transforms.normalize_params(original)
        compressed =  transforms.compress_content(normalized)

        assert_equal "hello", compressed[:messages][0][:content]
        assert_equal "You are helpful", compressed[:system]
      end

      # normalize_response_format tests
      test "normalize_response_format turns a nested json_schema into an output_config format" do
        schema = { type: "object", properties: { text: { type: "string" } } }

        result = transforms.normalize_response_format(
          { type: "json_schema", json_schema: { name: "greeting", strict: true, schema: schema } }
        )

        assert_equal(
          { format: { type: "json_schema", schema: schema.merge(additionalProperties: false) } },
          result
        )
      end

      test "normalize_response_format turns a flat json_schema into the same output_config format" do
        schema = { type: "object", properties: { text: { type: "string" } } }

        nested = transforms.normalize_response_format(
          { type: "json_schema", json_schema: { name: "greeting", strict: true, schema: schema } }
        )
        flat = transforms.normalize_response_format(
          { type: "json_schema", name: "greeting", strict: true, schema: schema }
        )

        assert_equal nested, flat
        assert_equal schema.merge(additionalProperties: false), flat.dig(:format, :schema)
      end

      test "normalize_response_format reads a flat json_schema given with string keys" do
        result = transforms.normalize_response_format(
          { "type" => "json_schema", "name" => "greeting", "schema" => { "type" => "object" } }
        )

        assert_equal({ format: { type: "json_schema", schema: { type: "object", additionalProperties: false } } }, result)
      end

      test "normalize_params replaces a flat response_format with output_config" do
        schema = { type: "object", properties: { text: { type: "string" } } }

        result = transforms.normalize_params(
          messages: [ { role: "user", content: "hello" } ],
          response_format: { type: "json_schema", name: "greeting", schema: schema }
        )

        assert_not result.key?(:response_format)
        assert_equal schema.merge(additionalProperties: false), result.dig(:output_config, :format, :schema)
      end

      # normalize_mcp_servers tests
      test "normalize_mcp_servers converts common format to Anthropic format" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            authorization: "sk_test_123"
          }
        ]

        result = transforms.normalize_mcp_servers(mcp_servers)

        assert_equal 1, result.size
        assert_equal "url", result[0][:type]
        assert_equal "stripe", result[0][:name]
        assert_equal "https://mcp.stripe.com", result[0][:url]
        assert_equal "sk_test_123", result[0][:authorization_token]
      end

      test "normalize_mcp_servers handles server without authorization" do
        mcp_servers = [
          {
            name: "public_api",
            url: "https://mcp.public.com"
          }
        ]

        result = transforms.normalize_mcp_servers(mcp_servers)

        assert_equal 1, result.size
        assert_equal "url", result[0][:type]
        assert_equal "public_api", result[0][:name]
        assert_equal "https://mcp.public.com", result[0][:url]
        assert_nil result[0][:authorization_token]
      end

      test "normalize_mcp_servers preserves Anthropic format without auth" do
        mcp_servers = [
          {
            type: "url",
            name: "stripe",
            url: "https://mcp.stripe.com"
          }
        ]

        result = transforms.normalize_mcp_servers(mcp_servers)

        assert_equal 1, result.size
        assert_equal "url", result[0][:type]
        assert_equal "stripe", result[0][:name]
        assert_equal "https://mcp.stripe.com", result[0][:url]
      end

      test "normalize_mcp_servers preserves Anthropic format with authorization_token" do
        mcp_servers = [
          {
            type: "url",
            name: "stripe",
            url: "https://mcp.stripe.com",
            authorization_token: "sk_test_123"
          }
        ]

        result = transforms.normalize_mcp_servers(mcp_servers)

        assert_equal 1, result.size
        assert_equal "url", result[0][:type]
        assert_equal "stripe", result[0][:name]
        assert_equal "https://mcp.stripe.com", result[0][:url]
        assert_equal "sk_test_123", result[0][:authorization_token]
      end

      test "normalize_mcp_servers converts common format with authorization to native" do
        mcp_servers = [
          {
            type: "url",
            name: "test",
            url: "https://test.com",
            authorization: "token123"  # Common format field, should be converted
          }
        ]

        result = transforms.normalize_mcp_servers(mcp_servers)

        assert_equal 1, result.size
        assert_equal "url", result[0][:type]
        assert_equal "test", result[0][:name]
        assert_equal "https://test.com", result[0][:url]
        assert_equal "token123", result[0][:authorization_token]
        assert_nil result[0][:authorization]  # Should not have common format field
      end

      test "normalize_mcp_servers handles multiple servers" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            authorization: "key1"
          },
          {
            name: "sendgrid",
            url: "https://mcp.sendgrid.com",
            authorization: "key2"
          }
        ]

        result = transforms.normalize_mcp_servers(mcp_servers)

        assert_equal 2, result.size
        assert_equal "stripe", result[0][:name]
        assert_equal "sendgrid", result[1][:name]
        assert_equal "key1", result[0][:authorization_token]
        assert_equal "key2", result[1][:authorization_token]
      end

      test "normalize_mcp_servers accepts authorization_token directly" do
        mcp_servers = [
          {
            name: "test",
            url: "https://test.com",
            authorization_token: "token123"
          }
        ]

        result = transforms.normalize_mcp_servers(mcp_servers)

        assert_equal "token123", result[0][:authorization_token]
      end

      test "normalize_mcp_servers returns nil for nil input" do
        result = transforms.normalize_mcp_servers(nil)

        assert_nil result
      end

      test "normalize_mcp_servers returns non-array unchanged" do
        result = transforms.normalize_mcp_servers("not an array")

        assert_equal "not an array", result
      end

      # normalize_mcp_tools tests
      test "normalize_mcp_tools converts allowed_tools to mcp_toolset format" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            allowed_tools: [
              { name: "create_payment" },
              { name: "get_payment" }
            ]
          }
        ]

        result = transforms.normalize_mcp_tools(mcp_servers)

        assert_equal 1, result.size
        assert_equal "mcp_toolset", result[0][:type]
        assert_equal "stripe", result[0][:mcp_server_name]
        assert_equal false, result[0][:default_config][:enabled]
        assert_equal 2, result[0][:configs].size
        assert_equal true, result[0][:configs]["create_payment"][:enabled]
        assert_equal true, result[0][:configs]["get_payment"][:enabled]
      end

      test "normalize_mcp_tools handles multiple servers with allowed_tools" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            allowed_tools: [
              { name: "create_payment" }
            ]
          },
          {
            name: "github",
            url: "https://api.github.com",
            allowed_tools: [
              { name: "search_repos" },
              { name: "create_issue" }
            ]
          }
        ]

        result = transforms.normalize_mcp_tools(mcp_servers)

        assert_equal 2, result.size
        assert_equal "stripe", result[0][:mcp_server_name]
        assert_equal 1, result[0][:configs].size
        assert_equal "github", result[1][:mcp_server_name]
        assert_equal 2, result[1][:configs].size
      end

      test "normalize_mcp_tools skips servers without allowed_tools" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            allowed_tools: [
              { name: "create_payment" }
            ]
          },
          {
            name: "public",
            url: "https://public.api.com"
            # No allowed_tools
          }
        ]

        result = transforms.normalize_mcp_tools(mcp_servers)

        assert_equal 1, result.size
        assert_equal "stripe", result[0][:mcp_server_name]
      end

      test "normalize_mcp_tools handles allowed_tools as array of strings" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            allowed_tools: [ "create_payment", "get_payment" ]
          }
        ]

        result = transforms.normalize_mcp_tools(mcp_servers)

        assert_equal 1, result.size
        assert_equal "mcp_toolset", result[0][:type]
        assert_equal "stripe", result[0][:mcp_server_name]
        assert_equal 2, result[0][:configs].size
        assert_equal true, result[0][:configs]["create_payment"][:enabled]
        assert_equal true, result[0][:configs]["get_payment"][:enabled]
      end

      test "normalize_mcp_tools handles mixed string and hash allowed_tools" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            allowed_tools: [ "create_payment", { name: "get_payment" }, :list_payments, 42 ]
          }
        ]

        result = transforms.normalize_mcp_tools(mcp_servers)

        assert_equal 1, result.size
        assert_equal 3, result[0][:configs].size
        assert_equal true, result[0][:configs]["create_payment"][:enabled]
        assert_equal true, result[0][:configs]["get_payment"][:enabled]
        assert_equal true, result[0][:configs]["list_payments"][:enabled]
      end

      test "normalize_mcp_tools returns nil for empty allowed_tools array" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            allowed_tools: []
          }
        ]

        result = transforms.normalize_mcp_tools(mcp_servers)

        assert_nil result
      end

      test "normalize_mcp_tools returns nil for servers all without allowed_tools" do
        mcp_servers = [
          {
            name: "public",
            url: "https://public.api.com"
          }
        ]

        result = transforms.normalize_mcp_tools(mcp_servers)

        assert_nil result
      end

      test "normalize_mcp_tools returns nil for nil input" do
        result = transforms.normalize_mcp_tools(nil)

        assert_nil result
      end

      test "normalize_mcp_tools returns nil for empty array" do
        result = transforms.normalize_mcp_tools([])

        assert_nil result
      end

      test "normalize_mcp_tools returns nil for non-array input" do
        result = transforms.normalize_mcp_tools("not an array")

        assert_nil result
      end

      test "normalize_mcp_tools handles single tool" do
        mcp_servers = [
          {
            name: "stripe",
            url: "https://mcp.stripe.com",
            allowed_tools: [
              { name: "create_payment" }
            ]
          }
        ]

        result = transforms.normalize_mcp_tools(mcp_servers)

        assert_equal 1, result.size
        assert_equal 1, result[0][:configs].size
        assert_equal true, result[0][:configs]["create_payment"][:enabled]
      end

      # Integration test for normalize_params with allowed_tools
      test "normalize_params extracts mcp_tools from mcps with allowed_tools" do
        params = {
          mcps: [
            {
              name: "stripe",
              url: "https://mcp.stripe.com",
              authorization: "sk_test_123",
              allowed_tools: [
                { name: "create_payment" },
                { name: "get_payment" }
              ]
            }
          ]
        }

        result = transforms.normalize_params(params)

        # Should have mcp_servers
        assert_equal 1, result[:mcp_servers].size
        assert_equal "stripe", result[:mcp_servers][0][:name]

        # Should have extracted tools from allowed_tools
        assert result[:tools].present?
        assert_equal 1, result[:tools].size
        assert_equal "mcp_toolset", result[:tools][0][:type]
        assert_equal "stripe", result[:tools][0][:mcp_server_name]
        assert_equal 2, result[:tools][0][:configs].size
      end

      test "normalize_params does not set tools key when mcps have no allowed_tools" do
        params = {
          mcps: [
            {
              name: "stripe",
              url: "https://mcp.stripe.com"
            }
          ]
        }

        result = transforms.normalize_params(params)

        assert_equal 1, result[:mcp_servers].size
        assert_not result.key?(:tools)
      end

      test "normalize_params does not set tools key for empty mcp_servers default" do
        params = {
          mcp_servers: []
        }

        result = transforms.normalize_params(params)

        assert_not result.key?(:tools)
      end

      test "normalize_params keeps existing tools and adds the mcp toolset beside them" do
        params = {
          tools: [
            { name: "existing_tool", input_schema: { type: "object" } }
          ],
          mcps: [
            {
              name: "stripe",
              url: "https://mcp.stripe.com",
              allowed_tools: [
                { name: "create_payment" }
              ]
            }
          ]
        }

        result = transforms.normalize_params(params)

        # The request's own tools stay, and the server's allowed_tools still
        # restrict what it exposes rather than being dropped.
        assert_equal 2, result[:tools].size
        assert_equal "existing_tool", result[:tools][0][:name]
        assert_equal "mcp_toolset", result[:tools][1][:type]
        assert_equal({ "create_payment" => { enabled: true } }, result[:tools][1][:configs])
      end
    end
  end
end
