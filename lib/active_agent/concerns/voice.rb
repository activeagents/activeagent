# frozen_string_literal: true

require "active_agent/voice_session"

module ActiveAgent
  # Speech input has its own lifecycle. A partial recognition result may
  # replace earlier words, while on_stream consumers append output deltas.
  module Voice
    extend ActiveSupport::Concern

    included do
      class_attribute :voice_options, instance_accessor: false
      private_class_method :voice_options=
    end

    class_methods do
      # Public configuration for a speech recognizer, safe to render as
      # data attributes when the app supplies a public model identifier.
      # No prompt provider settings or credentials are copied here.
      def voice_with(provider, model:, sample_rate: 16_000)
        unless (provider.is_a?(String) || provider.is_a?(Symbol)) && provider.to_s.present?
          raise ArgumentError, "provide a voice provider name"
        end
        raise ArgumentError, "provide a public voice model name" unless model.is_a?(String) && model.present?
        raise ArgumentError, "sample_rate must be a positive integer" unless sample_rate.is_a?(Integer) && sample_rate.positive?

        self.voice_options = { provider: provider.to_s.dup.freeze, model: model.dup.freeze, sample_rate: }.freeze
      end

      # Open one session per input stream. The optional block receives
      # accepted recognition events in sequence order.
      def voice_session(&block)
        raise ArgumentError, "configure a recognizer with voice_with first" unless voice_options

        VoiceSession.new(voice_options, &block)
      end

      # Pass audio chunks to a per-session recognizer, flushing it only
      # after a successful read. The factory receives the public options.
      def stream_voice(chunks, recognizer:, &block)
        session = voice_session(&block)
        decoder = recognizer.call(**session.options)
        emit = ->(type, text) { session.receive(type:, text:, sequence: session.sequence + 1) }

        begin
          chunks.each { |chunk| decoder.accept(chunk, &emit) }
          decoder.finish(&emit)
          session.finish
        ensure
          session.cancel if session.state == :open
          decoder.close
        end
      end
    end
  end
end
