# frozen_string_literal: true

require "test_helper"

class SandboxRunJobTest < ActiveSupport::TestCase
  Response = Struct.new(:body)

  def with_env(overrides)
    previous = {}
    overrides.each do |key, value|
      previous[key] = ENV.key?(key) ? ENV[key] : :__missing__
      value.nil? ? ENV.delete(key) : ENV[key] = value
    end
    yield
  ensure
    previous.each do |key, value|
      value == :__missing__ ? ENV.delete(key) : ENV[key] = value
    end
  end

  def capture_ollama_request(env:)
    captured = {}
    fake_http = Object.new
    fake_http.define_singleton_method(:use_ssl=) { |val| captured[:use_ssl] = val }
    fake_http.define_singleton_method(:read_timeout=) { |_val| nil }
    fake_http.define_singleton_method(:request) do |req|
      captured[:uri] = req.uri.to_s
      Response.new({ response: "ok", prompt_eval_count: 1, eval_count: 2 }.to_json)
    end

    job = ActionAgent::SandboxRunJob.new
    result = nil

    with_env(env) do
      Net::HTTP.stub(:new, ->(host, port) { captured[:host] = host; captured[:port] = port; fake_http }) do
        result = job.send(:execute_with_ollama, "hello")
      end
    end

    [ captured, result ]
  end

  test "execute_with_ollama reads OLLAMA_HOST and normalizes scheme-less host" do
    captured, result = capture_ollama_request(env: { "OLLAMA_URL" => nil, "OLLAMA_HOST" => "ollama.internal:11434" })

    assert_equal "http://ollama.internal:11434/api/generate", captured[:uri]
    assert_equal "ollama.internal", captured[:host]
    assert_equal 11434, captured[:port]
    assert_equal false, captured[:use_ssl]
    assert_equal "ok", result[:content]
  end

  test "execute_with_ollama adds default port for scheme-less OLLAMA_HOST without port" do
    captured, result = capture_ollama_request(env: { "OLLAMA_URL" => nil, "OLLAMA_HOST" => "ollama.internal" })

    assert_equal "http://ollama.internal:11434/api/generate", captured[:uri]
    assert_equal "ollama.internal", captured[:host]
    assert_equal 11434, captured[:port]
    assert_equal "ok", result[:content]
  end

  test "execute_with_ollama strips trailing slash and /v1 suffix from OLLAMA_URL" do
    captured, result = capture_ollama_request(env: { "OLLAMA_URL" => "http://localhost:11434/v1/", "OLLAMA_HOST" => nil })

    assert_equal "http://localhost:11434/api/generate", captured[:uri]
    assert_equal "localhost", captured[:host]
    assert_equal 11434, captured[:port]
    assert_equal "ok", result[:content]
  end

  test "execute_with_ollama strips trailing slash from base URL" do
    captured, result = capture_ollama_request(env: { "OLLAMA_URL" => "http://localhost:11434/", "OLLAMA_HOST" => nil })

    assert_equal "http://localhost:11434/api/generate", captured[:uri]
    assert_equal "ok", result[:content]
  end

  test "execute_with_ollama prefers OLLAMA_URL over OLLAMA_HOST" do
    captured, _result = capture_ollama_request(
      env: { "OLLAMA_URL" => "http://custom:11434", "OLLAMA_HOST" => "ignored:11434" }
    )

    assert_equal "http://custom:11434/api/generate", captured[:uri]
  end

  test "execute_with_ollama defaults to http://localhost:11434 when unset" do
    captured, result = capture_ollama_request(env: { "OLLAMA_URL" => nil, "OLLAMA_HOST" => nil })

    assert_equal "http://localhost:11434/api/generate", captured[:uri]
    assert_equal "ok", result[:content]
  end
end
