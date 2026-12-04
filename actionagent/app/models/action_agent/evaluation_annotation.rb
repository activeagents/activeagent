# frozen_string_literal: true

module ActionAgent
  class EvaluationAnnotation < ApplicationRecord
    belongs_to :evaluation_scenario_result
    validates :request_key, presence: true, length: { maximum: 64 }
    validates :purpose, inclusion: { in: %w[training judging] }
    validates :body, presence: true, length: { maximum: 5000 }

    def summary
      as_json(only: %i[id purpose body message_key message_label created_at])
    end
  end
end
