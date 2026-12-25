# frozen_string_literal: true

module ActiveAgent
  # A serial stream of speech recognition results. The current hypothesis
  # is replaced in place. Final utterances go to the consumer immediately
  # so the session never accumulates a recording or transcript.
  class VoiceSession
    class Event < Data.define(:type, :text, :sequence)
      def final?
        type == "final"
      end
    end

    attr_reader :options, :state, :sequence, :partial

    def initialize(options, &consumer)
      @options = options
      @consumer = consumer
      @state = :open
      @sequence = 0
      @partial = ""
    end

    # Accept symbol keys or a decoded JSON object. A stale or late result
    # returns nil, so a retried final cannot trigger a second interaction.
    # Malformed input never advances the sequence.
    def receive(result)
      return unless state == :open
      raise ArgumentError, "expected a voice result object" unless result.is_a?(Hash)

      number = result.fetch(:sequence) { result["sequence"] }
      raise ArgumentError, "sequence must be a positive integer" unless number.is_a?(Integer) && number.positive?
      return if number <= sequence

      type = result.fetch(:type) { result["type"] }
      text = result.fetch(:text) { result["text"] }
      raise ArgumentError, "expected partial or final" unless %w[partial final].include?(type)
      unless text.is_a?(String) && (text.ascii_only? || (text.encoding == Encoding::UTF_8 && text.valid_encoding?))
        raise ArgumentError, "expected UTF-8 text"
      end

      event = Event.new(type.dup.freeze, text.dup.freeze, number)
      @sequence = number
      @partial = event.final? ? "" : event.text
      @consumer&.call(event)
      event
    end

    def finish
      close(:finished)
    end

    def cancel
      close(:cancelled)
    end

    private

    def close(reason)
      if state == :open
        @state = reason
        @partial = ""
        @consumer = nil
      end
      self
    end
  end
end
