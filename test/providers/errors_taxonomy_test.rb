# frozen_string_literal: true

require "test_helper"
require_relative "../../lib/active_agent/providers/mock_provider"

class ErrorsTaxonomyTest < ActiveSupport::TestCase
  Errors = ActiveAgent::Providers::Errors

  # Vendor-SDK-shaped exceptions (the official gems expose #status).
  class FakeStatusError < StandardError
    def initialize(message, status)
      super(message)
      @status = status
    end
    attr_reader :status
  end

  class RateLimitError < StandardError; end

  test "classifies by vendor class name" do
    error = Errors::Taxonomy.normalize(RateLimitError.new("slow down"))
    assert_instance_of Errors::RateLimited, error
    assert_equal "slow down", error.message
  end

  test "classifies by HTTP status" do
    assert_instance_of Errors::RateLimited, Errors::Taxonomy.normalize(FakeStatusError.new("429", 429))
    assert_instance_of Errors::AuthenticationFailed, Errors::Taxonomy.normalize(FakeStatusError.new("bad key", 401))
    assert_instance_of Errors::InvalidRequest, Errors::Taxonomy.normalize(FakeStatusError.new("bad params", 400))
    assert_instance_of Errors::ServiceUnavailable, Errors::Taxonomy.normalize(FakeStatusError.new("boom", 503))
    assert_instance_of Errors::ServiceUnavailable, Errors::Taxonomy.normalize(FakeStatusError.new("overloaded", 529))
  end

  test "context overflow and content filter win over the generic 400" do
    context_error = Errors::Taxonomy.normalize(FakeStatusError.new("prompt is too long: 250000 tokens > maximum context", 400))
    assert_instance_of Errors::ContextLengthExceeded, context_error

    filter_error = Errors::Taxonomy.normalize(FakeStatusError.new("Response blocked by content filter", 400))
    assert_instance_of Errors::ContentFiltered, filter_error
  end

  test "captures status and provider tag" do
    error = Errors::Taxonomy.normalize(FakeStatusError.new("429", 429), provider_tag: "Anthropic")
    assert_equal 429, error.status
    assert_equal "Anthropic", error.provider_tag
  end

  class APIStatusError < StandardError
    def initialize(status, body = nil)
      super("stream failed")
      @status = status
      @body = body
    end
    attr_reader :status, :body
  end

  test "classifies a mid-stream error by the body's error type" do
    {
      "overloaded_error" => Errors::ServiceUnavailable,
      "rate_limit_error" => Errors::RateLimited,
      "authentication_error" => Errors::AuthenticationFailed,
      "invalid_request_error" => Errors::InvalidRequest
    }.each do |type, klass|
      assert_instance_of klass, Errors::Taxonomy.normalize(APIStatusError.new(200, { error: { type: type } }))
      assert_instance_of klass, Errors::Taxonomy.normalize(APIStatusError.new(200, { "error" => { "type" => type } }))
    end
  end

  test "an untyped mid-stream error is still a provider error" do
    assert_instance_of Errors::ProviderError, Errors::Taxonomy.normalize(APIStatusError.new(200))

    unclassified = APIStatusError.new(402)
    assert_same unclassified, Errors::Taxonomy.normalize(unclassified)
  end

  Response = Struct.new(:status, :body)

  # Named as RubyLLM names them, because which of these exist depends on the
  # installed version.
  def ruby_llm_error(name, response = nil)
    klass = Class.new(StandardError) do
      attr_reader :response

      def initialize(response)
        super("provider said no")
        @response = response
      end
    end
    klass.define_singleton_method(:name) { "RubyLLM::#{name}" }
    klass.new(response)
  end

  test "classifies RubyLLM's errors by name, also without a response" do
    {
      "UnauthorizedError" => Errors::AuthenticationFailed,
      "ForbiddenError" => Errors::AuthenticationFailed,
      "ContextLengthExceededError" => Errors::ContextLengthExceeded,
      "ServerError" => Errors::ServiceUnavailable,
      "ConnectionError" => Errors::ServiceUnavailable,
      "UnsupportedParameterError" => Errors::InvalidRequest,
      "RateLimitError" => Errors::RateLimited
    }.each do |name, klass|
      error = Errors::Taxonomy.normalize(ruby_llm_error(name))

      assert_instance_of klass, error, name
      assert_nil error.status
    end
  end

  test "reads the status of a RubyLLM error from its response" do
    error = Errors::Taxonomy.normalize(ruby_llm_error("RateLimitError", Response.new(429)))
    assert_equal 429, error.status

    assert_instance_of Errors::ServiceUnavailable, Errors::Taxonomy.normalize(ruby_llm_error("Error", Response.new(500)))

    payment_required = ruby_llm_error("PaymentRequiredError", Response.new(402))
    assert_same payment_required, Errors::Taxonomy.normalize(payment_required)
  end

  # A streamed generation runs its tools inside the provider call, so their
  # errors are classified too.
  class ConnectionError < StandardError
    def response = Response.new(401)
  end

  test "another library's error with a RubyLLM name or a response passes through untouched" do
    original = ConnectionError.new("no route to the cache")

    assert_same original, Errors::Taxonomy.normalize(original)
  end

  test "ordinary Ruby errors pass through untouched" do
    original = NoMethodError.new("undefined method")
    assert_same original, Errors::Taxonomy.normalize(original)

    plain = StandardError.new("something odd")
    assert_same plain, Errors::Taxonomy.normalize(plain)
  end

  test "already-normalized errors pass through" do
    original = Errors::RateLimited.new("again")
    assert_same original, Errors::Taxonomy.normalize(original)
  end

  test "provider raises the typed error with the original as cause" do
    provider = ActiveAgent::Providers::MockProvider.new(service: "Mock")

    raised = assert_raises(Errors::RateLimited) do
      provider.send(:with_exception_handling) { raise FakeStatusError.new("too fast", 429) }
    end

    assert_instance_of FakeStatusError, raised.cause
    assert_equal "Mock", raised.provider_tag
  end

  test "exception_handler receives the typed error" do
    seen = nil
    provider = ActiveAgent::Providers::MockProvider.new(
      service: "Mock",
      exception_handler: ->(exception) { seen = exception }
    )

    provider.send(:with_exception_handling) { raise FakeStatusError.new("too fast", 429) }

    assert_instance_of Errors::RateLimited, seen
  end
end
