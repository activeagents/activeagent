# frozen_string_literal: true

class CreateActiveAgentEvaluationAnnotations < ActiveRecord::Migration[7.2]
  def change
    prefix = ActionAgent.table_name_prefix
    create_table "#{prefix}evaluation_annotations" do |t|
      t.references :evaluation_scenario_result, null: false, index: false,
        foreign_key: { to_table: "#{prefix}evaluation_scenario_results", on_delete: :cascade }
      t.string :request_key, null: false, limit: 64
      t.string :purpose, null: false, limit: 16
      t.string :message_key
      t.string :message_label
      t.string :user_reference
      t.text :body, null: false
      t.timestamps
      t.index [ :evaluation_scenario_result_id, :request_key ], unique: true, name: "index_eval_annotations_on_result_and_key"
    end
  end
end
