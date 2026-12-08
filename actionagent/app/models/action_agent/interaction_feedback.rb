# frozen_string_literal: true

module ActionAgent
  # A good/bad signal about one recorded interaction, from one of SOURCES:
  #
  #   end_user  a vote the reporting application's user cast
  #   implicit  something the application observed its user do, named by
  #             `signal` (a regenerated answer, an abandoned reply)
  #   reviewer  a dashboard user's own judgement of the trace
  #
  # Feedback is attached to a trace primary key, so tenant ownership follows
  # the trace even when two tenants report the same external trace_id.
  class InteractionFeedback < ApplicationRecord
    RATINGS = %w[positive negative].freeze
    SOURCES = %w[end_user implicit reviewer].freeze
    # The sources the reporting application may submit with its ingest key.
    REPORTED_SOURCES = %w[end_user implicit].freeze
    SIGNAL_FORMAT = /\A[a-z0-9][a-z0-9_.-]*\z/

    belongs_to :telemetry_trace, class_name: "ActionAgent::TelemetryTrace"
    validates :feedback_id, presence: true, length: { maximum: 128 }, uniqueness: { scope: :telemetry_trace_id }
    validates :rating, inclusion: { in: RATINGS }
    validates :source, inclusion: { in: SOURCES }
    validates :signal, length: { maximum: 64 }, format: { with: SIGNAL_FORMAT }, allow_blank: true
    validates :signal, absence: { message: "is only recorded for implicit feedback" }, unless: -> { source == "implicit" }
    validates :comment, length: { maximum: 5000 }
    validates :span_id, length: { maximum: 128 }
    validates :user_reference, length: { maximum: 255 }
    validate :span_belongs_to_trace

    scope :negative, -> { where(rating: "negative") }
    scope :from_source, ->(source) { where(source: source) }

    PENDING_MIGRATION = "Run `bin/rails generate action_agent:install --skip` and `bin/rails db:migrate` to add feedback sources"

    # False on an install upgraded from before feedback had sources that has
    # not run the migration adding them. Every row is then an end user's
    # vote: ingest keeps accepting votes, and only implicit signals and
    # dashboard reviews wait for the migration.
    def self.sources?
      column_names.include?("source")
    end

    def source
      has_attribute?(:source) ? super : "end_user"
    end

    def signal
      super if has_attribute?(:signal)
    end

    # The feedback_id of the review +reviewer+ holds on a trace: one per
    # dashboard user, so marking a trace again replaces their earlier mark.
    def self.review_id_for(reviewer)
      "review:#{reviewer&.id || "dashboard"}"
    end

    private

    def span_belongs_to_trace
      return if span_id.blank? || telemetry_trace.nil?
      return if Array(telemetry_trace.spans).any? { |span| span["span_id"] == span_id }

      errors.add(:span_id, "must belong to the trace")
    end
  end
end
