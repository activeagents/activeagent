# frozen_string_literal: true

require "test_helper"

class VoiceTest < ActiveSupport::TestCase
  class CaptionAgent < ActiveAgent::Base
    voice_with :local, model: "/speech.tar.gz"
  end

  class Decoder
    attr_reader :calls

    def initialize
      @calls = []
    end

    def accept(chunk)
      calls << chunk
      yield "partial", "next"
    end

    def finish
      calls << :finish
      yield "final", "next stop"
    end

    def close
      calls << :close
    end
  end

  test "the public recognizer configuration is inherited separately from prompt settings" do
    child = Class.new(CaptionAgent)
    assert_same CaptionAgent.voice_options, child.voice_options
    child.prompt_options = { api_key: "private", model: "test" }
    model = +"/child.tar.gz"
    child.voice_with :another, model:, sample_rate: 48_000
    model.clear

    assert_equal({ provider: "another", model: "/child.tar.gz", sample_rate: 48_000 }, child.voice_options)
    assert_equal "private", child.prompt_options[:api_key]
    assert_equal({ provider: "local", model: "/speech.tar.gz", sample_rate: 16_000 }, CaptionAgent.voice_options)
    assert child.voice_options.frozen?
    assert child.voice_options[:model].frozen?
    assert_empty CaptionAgent.action_methods
  end

  test "configuration validates public inputs and refuses extra credentials" do
    agent = Class.new(ActiveAgent::Base)
    assert_raises(ArgumentError) { agent.voice_session }
    assert_raises(ArgumentError) { agent.voice_with nil, model: "sample" }
    assert_raises(ArgumentError) { agent.voice_with :local, model: " " }
    assert_raises(ArgumentError) { agent.voice_with :local, model: "sample", sample_rate: 0 }
    assert_raises(ArgumentError) { agent.voice_with :local, model: "sample", token: "private" }
  end

  test "partials replace one another, final results reset only their own stream" do
    received = []
    session = CaptionAgent.voice_session { |event| received << event }
    other = CaptionAgent.voice_session
    session.receive(type: "partial", text: "in", sequence: 1)
    input = JSON.parse('{"type":"partial","text":"inn","sequence":2}')
    session.receive(input)
    input["text"].clear
    assert_equal "inn", session.partial
    assert_empty other.partial
    assert_equal 0, other.sequence

    event = session.receive(type: "final", text: "in town", sequence: 3)
    assert_equal({ type: "final", text: "in town", sequence: 3 }, event.to_h)
    assert event.final?
    assert event.text.frozen?
    assert_empty session.partial
    assert_nil session.receive(event.to_h)
    assert_nil session.receive(type: "partial", text: "late", sequence: 1)
    assert_equal [ "in", "inn", "in town" ], received.map(&:text)
    assert session.receive(type: "final", text: "again", sequence: 5).final?
  end

  test "malformed input cannot consume a sequence number" do
    session = CaptionAgent.voice_session
    valid = { type: "partial", text: "first", sequence: 1 }
    [ nil, [], {}, valid.merge(type: "delta"), valid.merge(text: 9),
      valid.merge(text: "\xff".b), valid.merge(sequence: -1), valid.merge(sequence: "1") ].each do |bad|
      assert_raises(ArgumentError) { session.receive(bad) }
    end
    assert_equal 0, session.sequence
    assert_equal "first", session.receive(valid).text
    session.receive(type: "partial", text: "", sequence: 2)
    assert_empty session.partial
  end

  test "finish and cancel discard the hypothesis and refuse late events" do
    { finish: :finished, cancel: :cancelled }.each do |operation, expected|
      session = CaptionAgent.voice_session
      session.receive(type: "partial", text: "unfinished", sequence: 1)
      assert_same session, session.public_send(operation)
      session.finish.cancel
      assert_equal expected, session.state
      assert_empty session.partial
      assert_nil session.receive(type: "final", text: "late", sequence: 2)
    end
  end

  test "a decoder consumes chunks lazily and flushes the last utterance before closing" do
    decoder = Decoder.new
    events = []
    factory = lambda do |**options|
      assert_equal CaptionAgent.voice_options, options
      decoder
    end
    chunks = Enumerator.new do |audio|
      audio << "one"
      assert_equal [ "next" ], events.map(&:text)
      audio << "two"
    end

    session = CaptionAgent.stream_voice(chunks, recognizer: factory) { |event| events << event }
    assert_equal [ "one", "two", :finish, :close ], decoder.calls
    assert_equal [ 1, 2, 3 ], events.map(&:sequence)
    assert_equal [ "next stop" ], events.select(&:final?).map(&:text)
    assert_equal :finished, session.state
  end

  test "consumer errors close the decoder without requesting another chunk or flushing" do
    decoder = Decoder.new
    assert_raises(IOError) do
      CaptionAgent.stream_voice(%w[one two], recognizer: ->(**) { decoder }) { raise IOError }
    end
    assert_equal [ "one", :close ], decoder.calls
  end
end
