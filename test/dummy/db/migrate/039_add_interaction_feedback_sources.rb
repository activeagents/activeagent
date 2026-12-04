# frozen_string_literal: true

class AddInteractionFeedbackSources < ActiveRecord::Migration[7.2]
  def up
    return unless table_exists?(table)

    add_column table, :source, :string, limit: 16, null: false, default: "end_user" unless column_exists?(table, :source)
    add_column table, :signal, :string, limit: 64 unless column_exists?(table, :signal)
    add_column table, :reviewer_id, :bigint unless column_exists?(table, :reviewer_id)
    add_index table, [ :source, :rating ], name: "index_feedback_on_source_and_rating" unless index_exists?(table, [ :source, :rating ], name: "index_feedback_on_source_and_rating")
  end

  def down
    return unless table_exists?(table)

    remove_index table, name: "index_feedback_on_source_and_rating" if index_exists?(table, [ :source, :rating ], name: "index_feedback_on_source_and_rating")
    %i[reviewer_id signal source].each { |column| remove_column table, column if column_exists?(table, column) }
  end

  private

  def table
    "#{ActionAgent.table_name_prefix}interaction_feedbacks"
  end
end
