# frozen_string_literal: true

# Trace evaluations: grading one saved telemetry trace with an evaluation,
# without running the agent again.
#
#   trace_evaluation_policies           an evaluation's standing order to grade
#                                       its agent's incoming traces: the
#                                       fraction sampled, the caps of one
#                                       period and that period's counters
#   trace_evaluation_results            one grade of one trace by one version
#                                       of an evaluation, asked for by an
#                                       operator or by a policy
#   trace_evaluation_criterion_results  what each criterion of that version
#                                       came to on the trace
#
# Table and index names follow ActionAgent.table_name_prefix; an index name is
# unique in the whole database on SQLite and PostgreSQL, so a fixed one would
# collide between two prefixes. The traces table is referenced by its literal
# name, which the trace model fixes. JSON columns are jsonb on PostgreSQL and
# json elsewhere, and carry no default because MySQL rejects one.
class CreateActiveAgentTraceEvaluations < ActiveRecord::Migration[7.2]
  def change
    prefix = ActionAgent.table_name_prefix

    create_table "#{prefix}trace_evaluation_policies" do |t|
      t.references :evaluation, null: false, index: false,
        foreign_key: { to_table: "#{prefix}evaluations", on_delete: :cascade }
      # Copied from the evaluation so incoming traces are matched in one
      # query: the evaluation's agent, and the class its traces carry (null
      # for an agent observed from telemetry, which is matched by id).
      t.bigint :agent_id, null: false
      t.string :trace_agent_class, limit: 255
      # Null means every action of the agent.
      t.string :agent_action, limit: 255
      # disabled, active or paused; pause_reason says why a grading job
      # paused the policy itself.
      t.string :state, null: false, limit: 16, default: "disabled"
      t.string :pause_reason, limit: 32
      t.decimal :grade_fraction, precision: 6, scale: 5, null: false, default: 0
      # The caps of one period (day or month), and the period's counters.
      t.integer :judge_call_cap, null: false, default: 0
      t.decimal :cost_cap_usd, precision: 12, scale: 4
      t.integer :result_cap, null: false, default: 1000
      t.string :cap_period, null: false, limit: 8, default: "day"
      t.boolean :needs_judge, null: false, default: false
      t.datetime :period_started_at
      t.integer :period_judge_calls, null: false, default: 0
      t.integer :period_unpriced_calls, null: false, default: 0
      t.decimal :period_cost_usd, precision: 14, scale: 6, null: false, default: 0
      t.integer :period_results, null: false, default: 0
      t.datetime :activated_at
      t.datetime :deactivated_at
      # When an operator acknowledged that sampled content is sent to the
      # judge's provider, and that the ingest endpoint is open.
      t.datetime :provider_ack_at
      t.datetime :open_ingest_ack_at
      t.bigint :updated_by_id
      t.timestamps
      t.index [ :evaluation_id ], unique: true, name: "index_#{prefix}trace_eval_policies_on_evaluation"
      t.index [ :state, :trace_agent_class ], name: "index_#{prefix}trace_eval_policies_on_state_class"
      t.index [ :state, :agent_id ], name: "index_#{prefix}trace_eval_policies_on_state_agent"
    end

    create_table "#{prefix}trace_evaluation_results" do |t|
      t.references :telemetry_trace, null: false, index: false,
        foreign_key: { to_table: :active_agent_telemetry_traces, on_delete: :cascade }
      t.references :evaluation, null: false, index: false,
        foreign_key: { to_table: "#{prefix}evaluations", on_delete: :cascade }
      # Null for a grade an operator asked for.
      t.bigint :policy_id
      t.string :source, null: false, limit: 16
      # "auto", or "manual:" and the start of the evaluation's digest: one
      # result per trace, evaluation and identity.
      t.string :identity_key, null: false, limit: 32
      # The version of the evaluation that graded: the SHA-256 of the
      # snapshot beside it.
      t.string :evaluation_digest, null: false, limit: 64
      t.column :evaluation_snapshot, json_type, null: false
      t.column :policy_snapshot, json_type
      # What the trace held when it was graded: states, sizes and counts,
      # never content.
      t.column :inputs, json_type
      t.string :trace_fingerprint, limit: 64
      t.string :status, null: false, limit: 16, default: "pending"
      t.string :outcome, limit: 16
      t.decimal :score, precision: 4, scale: 3
      # The trace's own agent, version, action and arrival time, kept for
      # display and for the report's time axis.
      t.bigint :agent_id
      t.bigint :agent_version_id
      t.string :agent_action, limit: 255
      t.datetime :trace_received_at, null: false
      t.bigint :requested_by_id
      t.string :judge_provider, limit: 64
      t.string :judge_model, limit: 255
      t.integer :judge_calls, null: false, default: 0
      t.integer :judge_unpriced_calls, null: false, default: 0
      t.integer :judge_input_tokens, null: false, default: 0
      t.integer :judge_output_tokens, null: false, default: 0
      t.decimal :judge_cost_usd, precision: 12, scale: 6
      # The grading job that holds the result, and how often it was claimed.
      t.string :lease_token, limit: 36
      t.datetime :lease_expires_at
      t.integer :attempts, null: false, default: 0
      t.datetime :completed_at
      t.timestamps
      t.foreign_key "#{prefix}trace_evaluation_policies", column: :policy_id, on_delete: :nullify
      t.index [ :telemetry_trace_id, :evaluation_id, :identity_key ], unique: true,
        name: "index_#{prefix}trace_eval_results_identity"
      t.index [ :evaluation_id, :source, :trace_received_at ], name: "index_#{prefix}trace_eval_results_report"
      t.index [ :policy_id, :status ], name: "index_#{prefix}trace_eval_results_policy_status"
    end

    create_table "#{prefix}trace_evaluation_criterion_results" do |t|
      t.references :trace_evaluation_result, null: false, index: false,
        foreign_key: { to_table: "#{prefix}trace_evaluation_results", on_delete: :cascade }
      # The criterion's index in the result's snapshot; criterion keys need
      # not be unique.
      t.integer :position, null: false
      t.string :criterion_key, null: false, limit: 128
      t.string :criterion_type, null: false, limit: 32
      # passed, failed, unscorable, judge_error or not_applicable; the last
      # three carry a reason and no score.
      t.string :state, null: false, limit: 16
      t.string :reason, limit: 32
      t.decimal :score, precision: 4, scale: 3
      t.text :detail
      t.column :evidence, json_type
      t.timestamps
      t.index [ :trace_evaluation_result_id, :position ], unique: true, name: "index_#{prefix}trace_eval_criteria_identity"
      t.index [ :criterion_key, :state ], name: "index_#{prefix}trace_eval_criteria_on_key_state"
    end
  end

  private

  def json_type
    @json_type ||= postgres? ? :jsonb : :json
  end

  def postgres?
    connection.adapter_name.to_s.downcase.include?("postgres")
  end
end
