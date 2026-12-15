# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.0].define(version: 40) do
  create_table "active_agent_agent_contexts", force: :cascade do |t|
    t.string "action_name", null: false
    t.string "agent_name", null: false
    t.bigint "contextable_id"
    t.string "contextable_type"
    t.datetime "created_at", null: false
    t.text "instructions"
    t.json "options", default: {}
    t.integer "total_input_tokens", default: 0
    t.integer "total_output_tokens", default: 0
    t.string "trace_id"
    t.datetime "updated_at", null: false
    t.index [ "contextable_type", "contextable_id" ], name: "idx_on_contextable_type_contextable_id_572beb2580"
    t.index [ "trace_id" ], name: "index_active_agent_agent_contexts_on_trace_id"
  end

  create_table "active_agent_agent_generations", force: :cascade do |t|
    t.bigint "agent_context_id", null: false
    t.integer "cached_tokens", default: 0
    t.text "content"
    t.datetime "created_at", null: false
    t.float "duration_seconds"
    t.string "finish_reason"
    t.integer "input_tokens", default: 0
    t.string "model"
    t.integer "output_tokens", default: 0
    t.json "provenance", default: {}
    t.string "provider"
    t.json "raw_response"
    t.integer "reasoning_tokens", default: 0
    t.json "tool_calls", default: []
    t.string "trace_id"
    t.datetime "updated_at", null: false
    t.index [ "agent_context_id" ], name: "index_active_agent_agent_generations_on_agent_context_id"
    t.index [ "trace_id" ], name: "index_active_agent_agent_generations_on_trace_id"
  end

  create_table "active_agent_agent_memories", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "memorable_id"
    t.string "memorable_type"
    t.string "scope", default: "default", null: false
    t.datetime "updated_at", null: false
    t.index [ "memorable_type", "memorable_id", "scope" ], name: "index_active_agent_memories_on_memorable_and_scope", unique: true
  end

  create_table "active_agent_agent_memory_entries", force: :cascade do |t|
    t.bigint "agent_memory_id", null: false
    t.string "category"
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.string "source_agent"
    t.datetime "updated_at", null: false
    t.index [ "agent_memory_id" ], name: "index_active_agent_agent_memory_entries_on_agent_memory_id"
  end

  create_table "active_agent_agent_messages", force: :cascade do |t|
    t.bigint "agent_context_id", null: false
    t.json "attachments", default: []
    t.text "content"
    t.string "content_checksum"
    t.datetime "created_at", null: false
    t.json "metadata", default: {}
    t.json "provenance", default: {}
    t.string "role", null: false
    t.json "tool_arguments", default: {}
    t.string "tool_call_id"
    t.string "tool_name"
    t.json "tool_result"
    t.datetime "updated_at", null: false
    t.index [ "agent_context_id" ], name: "index_active_agent_agent_messages_on_agent_context_id"
  end

  create_table "active_agent_agent_runs", force: :cascade do |t|
    t.bigint "agent_version_id"
    t.index [ "agent_version_id" ], name: "index_active_agent_agent_runs_on_agent_version_id"
    t.string "action_name"
    t.bigint "agent_id", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.integer "duration_ms"
    t.text "error_backtrace"
    t.text "error_message"
    t.datetime "execution_expires_at"
    t.string "execution_token"
    t.json "input_params", default: {}
    t.text "input_prompt"
    t.integer "input_tokens"
    t.json "logs", default: []
    t.text "output"
    t.json "output_metadata", default: {}
    t.integer "output_tokens"
    t.datetime "started_at"
    t.integer "status", default: 0, null: false
    t.integer "total_tokens"
    t.string "trace_id"
    t.datetime "updated_at", null: false
    t.index [ "agent_id" ], name: "index_active_agent_agent_runs_on_agent_id"
    t.index [ "created_at" ], name: "index_active_agent_agent_runs_on_created_at"
    t.index [ "status", "execution_expires_at" ], name: "index_active_agent_agent_runs_on_status_and_lease"
    t.index [ "trace_id" ], name: "index_active_agent_agent_runs_on_trace_id"
  end

  create_table "active_agent_agent_templates", force: :cascade do |t|
    t.json "appearance", default: {}
    t.string "category"
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "featured", default: false
    t.boolean "free_tier", default: false
    t.string "icon"
    t.json "instruction_sets", default: []
    t.text "instructions"
    t.json "mcp_servers", default: {}
    t.string "model", default: "gpt-4o-mini"
    t.json "model_config", default: {}
    t.string "name", null: false
    t.string "preset_type"
    t.string "provider", default: "openai"
    t.boolean "public", default: true
    t.string "slug", null: false
    t.json "tools", default: []
    t.datetime "updated_at", null: false
    t.integer "usage_count", default: 0
    t.index [ "slug" ], name: "index_active_agent_agent_templates_on_slug", unique: true
  end

  create_table "active_agent_agent_versions", force: :cascade do |t|
    t.string "release_digest"
    t.string "revision"
    t.index [ "agent_id", "release_digest" ], name: "index_active_agent_agent_versions_on_agent_id_and_release_digest"
    t.bigint "agent_id", null: false
    t.string "change_summary"
    t.json "configuration_snapshot", default: {}, null: false
    t.datetime "created_at", null: false
    t.string "created_by"
    t.datetime "updated_at", null: false
    t.integer "version_number", default: 1, null: false
    t.index [ "agent_id", "version_number" ], name: "idx_on_agent_id_version_number_3d7d356d2e", unique: true
  end

  create_table "active_agent_agents", force: :cascade do |t|
    t.string "release_digest"
    t.bigint "account_id"
    t.string "action_name"
    t.json "action_prompts", default: [], null: false
    t.string "agent_class_name"
    t.json "appearance", default: {}
    t.json "approval_required_tools"
    t.datetime "created_at", null: false
    t.text "description"
    t.datetime "first_observed_at"
    t.json "instruction_sets", default: []
    t.text "instructions"
    t.datetime "last_observed_at"
    t.json "mcp_servers", default: []
    t.string "model", default: "gpt-4o-mini"
    t.json "model_config", default: {}
    t.string "name", null: false
    t.string "preset_type"
    t.string "provider", default: "openai"
    t.json "response_format", default: {}
    t.string "service_name"
    t.string "slug", null: false
    t.string "source"
    t.integer "status", default: 0, null: false
    t.json "tools", default: []
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "account_id" ], name: "index_active_agent_agents_on_account_id"
    t.index [ "status" ], name: "index_active_agent_agents_on_status"
    t.index [ "user_id", "slug" ], name: "index_active_agent_agents_on_user_id_and_slug", unique: true
    t.index [ "user_id" ], name: "index_active_agent_agents_on_user_id"
  end

  create_table "active_agent_api_keys", force: :cascade do |t|
    t.bigint "account_id"
    t.datetime "created_at", null: false
    t.datetime "last_used_at"
    t.string "name", null: false
    t.string "token", null: false
    t.string "token_prefix", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "token" ], name: "index_active_agent_api_keys_on_token", unique: true
  end

  create_table "active_agent_catalog_scenarios", force: :cascade do |t|
    t.bigint "scenario_set_id", null: false
    t.string "key", null: false
    t.text "prompt", null: false
    t.text "notes"
    t.json "expectations"
    t.json "tags"
    t.json "params"
    t.boolean "production_only", default: false, null: false
    t.boolean "enabled", default: true, null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.json "metadata"
    t.index [ "scenario_set_id", "key" ], name: "idx_on_scenario_set_id_key_a39d203ecf", unique: true
  end

  create_table "active_agent_code_sessions", force: :cascade do |t|
    t.bigint "account_id"
    t.string "claude_session_id"
    t.text "context_note"
    t.bigint "conversation_root_id"
    t.datetime "created_at", null: false
    t.string "credential_mode"
    t.text "diff"
    t.integer "dropped_events_count", default: 0, null: false
    t.integer "duration_ms"
    t.text "error_message"
    t.bigint "evaluation_run_id"
    t.json "events", default: []
    t.datetime "finished_at"
    t.json "fix_item"
    t.integer "input_tokens"
    t.string "runner", default: "claude_code", null: false
    t.string "runner_session_id"
    t.string "model"
    t.integer "num_turns"
    t.string "origin"
    t.integer "output_tokens"
    t.bigint "previous_code_session_id"
    t.text "prompt", null: false
    t.string "resume_session_id"
    t.text "result"
    t.bigint "sandbox_session_id", null: false
    t.datetime "started_at"
    t.integer "status", default: 0, null: false
    t.decimal "total_cost_usd", precision: 12, scale: 6
    t.integer "turn_index", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.text "verification_error"
    t.bigint "verification_run_id"
    t.index [ "account_id" ], name: "index_active_agent_code_sessions_on_account_id"
    t.index [ "conversation_root_id" ], name: "index_active_agent_code_sessions_on_conversation_root_id"
    t.index [ "evaluation_run_id" ], name: "index_active_agent_code_sessions_on_evaluation_run_id"
    t.index [ "sandbox_session_id" ], name: "index_active_agent_code_sessions_on_sandbox_session_id"
    t.index [ "user_id" ], name: "index_active_agent_code_sessions_on_user_id"
    t.index [ "verification_run_id" ], name: "index_active_agent_code_sessions_on_verification_run_id"
  end

  create_table "active_agent_draft_pull_requests", force: :cascade do |t|
    t.bigint "account_id"
    t.string "base_branch"
    t.string "base_commit", null: false
    t.text "body"
    t.string "branch", null: false
    t.bigint "code_session_id"
    t.text "commit_message"
    t.string "compare_url"
    t.datetime "created_at", null: false
    t.string "credential_kind"
    t.boolean "draft"
    t.string "error_code"
    t.text "error_message"
    t.json "files"
    t.string "head_commit"
    t.datetime "last_checked_at"
    t.integer "number"
    t.string "operation", default: "create", null: false
    t.string "repository", null: false
    t.bigint "sandbox_session_id", null: false
    t.string "state"
    t.string "status", default: "queued", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.string "url"
    t.bigint "user_id"
    t.index [ "account_id" ], name: "index_active_agent_draft_pull_requests_on_account"
    t.index [ "code_session_id" ], name: "index_active_agent_draft_pull_requests_on_code_session_id"
    t.index [ "sandbox_session_id" ], name: "index_active_agent_draft_pull_requests_on_sandbox_session"
    t.index [ "user_id" ], name: "index_active_agent_draft_pull_requests_on_user"
  end

  create_table "active_agent_evaluation_annotations", force: :cascade do |t|
    t.integer "evaluation_scenario_result_id", null: false
    t.string "request_key", limit: 64, null: false
    t.string "purpose", limit: 16, null: false
    t.string "message_key"
    t.string "message_label"
    t.string "user_reference"
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "evaluation_scenario_result_id", "request_key" ], name: "index_eval_annotations_on_result_and_key", unique: true
  end

  create_table "active_agent_evaluation_runs", force: :cascade do |t|
    t.bigint "agent_version_id"
    t.index [ "agent_version_id" ], name: "index_active_agent_evaluation_runs_on_agent_version_id"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.text "error_message"
    t.bigint "evaluation_id", null: false
    t.string "external_report_digest"
    t.string "external_run_id"
    t.string "external_tenant"
    t.integer "samples_evaluated", default: 0
    t.integer "samples_passed", default: 0
    t.json "scores", default: {}
    t.json "selection"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index [ "evaluation_id" ], name: "index_active_agent_evaluation_runs_on_evaluation_id"
    t.index [ "external_tenant", "external_run_id" ], name: "index_active_agent_evaluation_runs_on_external_identity", unique: true
  end

  create_table "active_agent_evaluation_scenario_results", force: :cascade do |t|
    t.bigint "agent_run_id"
    t.decimal "cost", precision: 12, scale: 6
    t.datetime "created_at", null: false
    t.json "diagnosis"
    t.integer "duration_ms"
    t.text "error_message"
    t.bigint "evaluation_run_id", null: false
    t.bigint "evaluation_scenario_id", null: false
    t.string "fault"
    t.integer "input_tokens"
    t.string "model", null: false
    t.text "output"
    t.integer "output_tokens"
    t.string "provider"
    t.text "recommendation"
    t.float "score"
    t.json "scores"
    t.string "scoring_token"
    t.datetime "scoring_expires_at"
    t.integer "status", default: 0, null: false
    t.json "tool_calls"
    t.datetime "updated_at", null: false
    t.index [ "evaluation_run_id", "model" ], name: "index_active_agent_evaluation_scenario_results_on_run_and_model"
    t.index [ "evaluation_run_id" ], name: "index_active_agent_evaluation_scenario_results_on_run"
    t.index [ "evaluation_scenario_id" ], name: "index_active_agent_evaluation_scenario_results_on_scenario"
  end

  create_table "active_agent_evaluation_scenarios", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.bigint "evaluation_id", null: false
    t.json "expectations"
    t.string "group"
    t.string "key", null: false
    t.text "notes"
    t.integer "position", default: 0, null: false
    t.text "prompt", null: false
    t.datetime "updated_at", null: false
    t.index [ "evaluation_id", "group" ], name: "index_active_agent_evaluation_scenarios_on_evaluation_and_group"
    t.index [ "evaluation_id", "key" ], name: "index_active_agent_evaluation_scenarios_on_evaluation_and_key", unique: true
  end

  create_table "active_agent_evaluations", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.json "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.json "criteria", default: [], null: false
    t.string "judge_kind", default: "rules", null: false
    t.string "judge_model"
    t.string "name", null: false
    t.integer "sample_size", default: 20, null: false
    t.datetime "updated_at", null: false
    t.index [ "agent_id", "name" ], name: "index_active_agent_evaluations_on_agent_id_and_name", unique: true
  end

  create_table "active_agent_explorations", force: :cascade do |t|
    t.bigint "project_id"
    t.bigint "evaluation_id"
    t.bigint "agent_run_id"
    t.bigint "sandbox_session_id"
    t.bigint "session_recording_id"
    t.string "source", default: "external", null: false
    t.string "status", default: "pending", null: false
    t.string "start_url"
    t.string "stop_reason"
    t.text "error_message"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.json "budget"
    t.json "usage"
    t.json "candidates"
    t.bigint "account_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "account_id" ], name: "index_active_agent_explorations_on_account_id"
    t.index [ "evaluation_id" ], name: "index_active_agent_explorations_on_evaluation_id"
    t.index [ "project_id" ], name: "index_active_agent_explorations_on_project_id"
    t.index [ "user_id" ], name: "index_active_agent_explorations_on_user_id"
  end

  create_table "active_agent_github_connections", force: :cascade do |t|
    t.text "access_token", null: false
    t.bigint "account_id"
    t.string "avatar_url"
    t.datetime "created_at", null: false
    t.bigint "github_user_id", null: false
    t.string "login", null: false
    t.json "repositories", default: []
    t.string "scopes"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "account_id" ], name: "index_active_agent_github_connections_on_account_id"
    t.index [ "user_id" ], name: "index_active_agent_github_connections_on_user_id"
  end

  create_table "active_agent_github_installations", force: :cascade do |t|
    t.bigint "account_id"
    t.datetime "created_at", null: false
    t.bigint "github_account_id", null: false
    t.string "github_account_login", null: false
    t.string "github_account_type", null: false
    t.bigint "installation_id", null: false
    t.json "permissions"
    t.datetime "removed_at"
    t.json "repositories"
    t.string "repository_selection"
    t.datetime "suspended_at"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "account_id" ], name: "index_active_agent_github_installations_on_account"
    t.index [ "installation_id" ], name: "index_active_agent_github_installations_on_installation", unique: true
    t.index [ "user_id" ], name: "index_active_agent_github_installations_on_user"
  end

  create_table "active_agent_github_webhook_deliveries", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "delivery_id", limit: 64, null: false
    t.string "event", limit: 64, null: false
    t.string "event_action", limit: 64
    t.bigint "installation_id"
    t.index [ "created_at" ], name: "index_active_agent_webhook_deliveries_on_created_at"
    t.index [ "delivery_id" ], name: "index_active_agent_webhook_deliveries_on_delivery", unique: true
  end

  create_table "active_agent_input_requests", force: :cascade do |t|
    t.bigint "account_id"
    t.text "answer"
    t.json "answer_schema"
    t.datetime "answered_at"
    t.bigint "answered_by_id"
    t.json "arguments"
    t.text "checkpoint"
    t.datetime "created_at", null: false
    t.datetime "expires_at"
    t.string "kind", null: false
    t.json "options"
    t.string "pause_key", null: false
    t.text "prompt", null: false
    t.bigint "requested_by_id"
    t.integer "status", default: 0, null: false
    t.bigint "subject_id", null: false
    t.string "subject_type", null: false
    t.string "tool_call_id"
    t.string "tool_name"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "account_id" ], name: "index_active_agent_input_requests_on_account_id"
    t.index [ "pause_key" ], name: "index_active_agent_input_requests_on_pause_key"
    t.index [ "status", "expires_at" ], name: "index_active_agent_input_requests_on_status_and_expires_at"
    t.index [ "subject_type", "subject_id" ], name: "idx_on_subject_type_subject_id_d502213c76"
    t.index [ "user_id" ], name: "index_active_agent_input_requests_on_user_id"
  end

  create_table "active_agent_interaction_feedbacks", force: :cascade do |t|
    t.integer "telemetry_trace_id", null: false
    t.string "feedback_id", limit: 128, null: false
    t.string "rating", limit: 16, null: false
    t.string "span_id", limit: 128
    t.string "user_reference", limit: 255
    t.text "comment"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source", limit: 16, default: "end_user", null: false
    t.string "signal", limit: 64
    t.bigint "reviewer_id"
    t.index [ "source", "rating" ], name: "index_feedback_on_source_and_rating"
    t.index [ "telemetry_trace_id", "feedback_id" ], name: "index_feedback_on_trace_and_feedback_id", unique: true
    t.index [ "telemetry_trace_id" ], name: "index_active_agent_interaction_feedbacks_on_telemetry_trace_id"
  end

  create_table "active_agent_mcp_server_configs", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.string "url", limit: 2048, null: false
    t.text "secret_headers"
    t.boolean "enabled", default: true, null: false
    t.datetime "last_tested_at"
    t.string "last_test_status"
    t.text "last_test_error"
    t.json "tool_names"
    t.bigint "account_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "account_id" ], name: "index_active_agent_mcp_server_configs_on_account"
    t.index [ "user_id" ], name: "index_active_agent_mcp_server_configs_on_user"
  end

  create_table "active_agent_project_secrets", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.string "name", null: false
    t.text "value"
    t.string "source", default: "entered", null: false
    t.string "provider"
    t.datetime "consented_at"
    t.bigint "set_by_id"
    t.bigint "account_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", default: "env", null: false
    t.index [ "account_id" ], name: "index_active_agent_project_secrets_on_account_id"
    t.index [ "project_id", "name" ], name: "index_active_agent_project_secrets_on_project_id_and_name", unique: true
    t.index [ "user_id" ], name: "index_active_agent_project_secrets_on_user_id"
  end

  create_table "active_agent_projects", force: :cascade do |t|
    t.string "name", null: false
    t.string "repository", null: false
    t.string "default_ref"
    t.string "start_url", default: "/", null: false
    t.string "status", default: "draft", null: false
    t.string "install_state", default: "detected", null: false
    t.bigint "current_sandbox_session_id"
    t.bigint "target_agent_id"
    t.bigint "evaluation_id"
    t.json "settings"
    t.bigint "account_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "account_id" ], name: "index_active_agent_projects_on_account_id"
    t.index [ "current_sandbox_session_id" ], name: "index_active_agent_projects_on_current_sandbox_session_id"
    t.index [ "target_agent_id" ], name: "index_active_agent_projects_on_target_agent_id"
    t.index [ "user_id" ], name: "index_active_agent_projects_on_user_id"
  end

  create_table "active_agent_provider_keys", force: :cascade do |t|
    t.bigint "account_id"
    t.string "api_key"
    t.datetime "created_at", null: false
    t.string "credential", null: false
    t.string "provider", null: false
    t.string "scope_key", default: "organization", null: false
    t.bigint "set_by_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "account_id", "provider" ], name: "index_active_agent_provider_keys_on_account_id_and_provider"
    t.index [ "account_id", "scope_key", "provider" ], name: "index_active_agent_provider_keys_on_scope", unique: true
    t.index [ "user_id", "provider" ], name: "index_active_agent_provider_keys_on_user_id_and_provider"
  end

  create_table "active_agent_recording_actions", force: :cascade do |t|
    t.string "action_type", null: false
    t.datetime "created_at", null: false
    t.string "dom_snapshot_key"
    t.json "metadata", default: {}
    t.string "screenshot_key"
    t.string "selector"
    t.integer "sequence", null: false
    t.bigint "session_recording_id", null: false
    t.integer "timestamp_ms", null: false
    t.datetime "updated_at", null: false
    t.text "value"
    t.index [ "session_recording_id", "sequence" ], name: "index_active_agent_recording_actions_on_recording_and_sequence", unique: true
  end

  create_table "active_agent_recording_events", force: :cascade do |t|
    t.bigint "account_id"
    t.integer "batch_index", default: 0, null: false
    t.integer "byte_size", default: 0, null: false
    t.bigint "clock_offset_ms", default: 0, null: false
    t.datetime "created_at", null: false
    t.integer "event_count", default: 0, null: false
    t.string "kind", null: false
    t.datetime "occurred_from", null: false
    t.datetime "occurred_to", null: false
    t.binary "payload", limit: 16777216
    t.bigint "session_recording_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "account_id" ], name: "index_active_agent_recording_events_on_account_id"
    t.index [ "session_recording_id", "occurred_from", "batch_index" ], name: "idx_on_session_recording_id_occurred_from_batch_ind_123f75800d"
    t.index [ "user_id" ], name: "index_active_agent_recording_events_on_user_id"
  end

  create_table "active_agent_recording_snapshots", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "file_size_bytes"
    t.integer "height"
    t.bigint "recording_action_id"
    t.bigint "session_recording_id", null: false
    t.string "snapshot_type", null: false
    t.string "storage_key", null: false
    t.datetime "updated_at", null: false
    t.integer "width"
    t.index [ "recording_action_id" ], name: "index_active_agent_recording_snapshots_on_recording_action_id"
    t.index [ "session_recording_id" ], name: "index_active_agent_recording_snapshots_on_session_recording_id"
  end

  create_table "active_agent_sandbox_runs", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.integer "duration_ms"
    t.text "error"
    t.text "result"
    t.bigint "sandbox_session_id"
    t.json "screenshots", default: []
    t.datetime "started_at"
    t.integer "status", default: 0, null: false
    t.text "task", null: false
    t.integer "tokens_used", default: 0
    t.datetime "updated_at", null: false
    t.index [ "sandbox_session_id" ], name: "index_active_agent_sandbox_runs_on_sandbox_session_id"
  end

  create_table "active_agent_sandbox_sessions", force: :cascade do |t|
    t.bigint "account_id"
    t.bigint "agent_template_id"
    t.string "browser_live_url"
    t.string "browser_mcp_url"
    t.string "browser_mode"
    t.datetime "browser_started_at"
    t.string "browser_status"
    t.text "browser_token"
    t.bigint "claude_login_user_id"
    t.string "cloud_run_job_id"
    t.string "cloud_run_url"
    t.datetime "created_at", null: false
    t.text "error_message"
    t.datetime "expires_at"
    t.bigint "github_installation_id"
    t.datetime "last_activity_at"
    t.integer "max_runs", default: 10
    t.json "mcp_servers", default: []
    t.bigint "project_id"
    t.string "repository"
    t.string "repository_ref"
    t.json "runs", default: []
    t.integer "runs_count", default: 0
    t.text "runtime_mcp_token"
    t.string "runtime_mcp_url"
    t.string "sandbox_type", default: "playwright_mcp"
    t.string "session_id", null: false
    t.integer "status", default: 0
    t.integer "timeout_seconds", default: 300
    t.integer "total_duration_ms", default: 0
    t.integer "total_tokens", default: 0
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "github_installation_id" ], name: "index_active_agent_sandbox_sessions_on_github_installation"
    t.index [ "project_id" ], name: "index_active_agent_sandbox_sessions_on_project_id"
    t.index [ "session_id" ], name: "index_active_agent_sandbox_sessions_on_session_id", unique: true
    t.index [ "user_id" ], name: "index_active_agent_sandbox_sessions_on_user_id"
  end

  create_table "active_agent_scenario_catalogs", force: :cascade do |t|
    t.string "key", null: false
    t.string "name", null: false
    t.text "description"
    t.string "source_kind", default: "upload", null: false
    t.string "source_path"
    t.string "digest"
    t.text "document"
    t.datetime "synced_at"
    t.string "synced_digest"
    t.json "metadata"
    t.bigint "account_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "account_id" ], name: "index_active_agent_scenario_catalogs_on_account_id"
    t.index [ "key" ], name: "index_active_agent_scenario_catalogs_on_key"
    t.index [ "user_id" ], name: "index_active_agent_scenario_catalogs_on_user_id"
  end

  create_table "active_agent_scenario_products", force: :cascade do |t|
    t.bigint "scenario_catalog_id", null: false
    t.string "key", null: false
    t.string "name", null: false
    t.text "description"
    t.bigint "agent_id"
    t.bigint "project_id"
    t.string "agent_name"
    t.integer "position"
    t.json "metadata"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.json "criteria"
    t.json "pass"
    t.index [ "agent_id" ], name: "index_active_agent_scenario_products_on_agent_id"
    t.index [ "project_id" ], name: "index_active_agent_scenario_products_on_project_id"
    t.index [ "scenario_catalog_id", "key" ], name: "idx_on_scenario_catalog_id_key_2062a9535b", unique: true
  end

  create_table "active_agent_scenario_sets", force: :cascade do |t|
    t.bigint "scenario_product_id", null: false
    t.string "key", null: false
    t.string "name", null: false
    t.text "description"
    t.json "judge"
    t.json "criteria"
    t.json "metadata"
    t.bigint "evaluation_id"
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.json "pass"
    t.index [ "evaluation_id" ], name: "index_active_agent_scenario_sets_on_evaluation_id"
    t.index [ "scenario_product_id", "key" ], name: "idx_on_scenario_product_id_key_dec134b9c6", unique: true
  end

  create_table "active_agent_session_recordings", force: :cascade do |t|
    t.bigint "account_id"
    t.integer "action_count", default: 0
    t.bigint "agent_context_id"
    t.bigint "agent_run_id"
    t.datetime "created_at", null: false
    t.integer "dropped_event_count", default: 0, null: false
    t.integer "duration_ms"
    t.bigint "event_bytes", default: 0, null: false
    t.integer "event_count", default: 0, null: false
    t.string "ingest_token_digest"
    t.datetime "ingest_token_expires_at"
    t.json "metadata", default: {}
    t.string "name"
    t.bigint "sandbox_session_id"
    t.string "source"
    t.integer "status", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index [ "account_id" ], name: "index_active_agent_session_recordings_on_account_id"
    t.index [ "agent_context_id" ], name: "index_active_agent_session_recordings_on_agent_context_id"
    t.index [ "agent_run_id" ], name: "index_active_agent_session_recordings_on_agent_run_id"
    t.index [ "ingest_token_digest" ], name: "index_active_agent_session_recordings_on_ingest_token_digest", unique: true
    t.index [ "sandbox_session_id" ], name: "index_active_agent_session_recordings_on_sandbox_session_id"
    t.index [ "user_id" ], name: "index_active_agent_session_recordings_on_user_id"
  end

  create_table "active_agent_telemetry_traces", force: :cascade do |t|
    t.bigint "agent_version_id"
    t.index [ "agent_version_id" ], name: "index_active_agent_telemetry_traces_on_agent_version_id"
    t.string "agent_action"
    t.string "agent_class"
    t.bigint "agent_id"
    t.datetime "created_at", null: false
    t.string "environment"
    t.text "error_message"
    t.json "resource_attributes", default: {}
    t.json "sdk_info", default: {}
    t.string "service_name"
    t.json "spans", default: []
    t.string "status"
    t.datetime "timestamp"
    t.decimal "total_duration_ms", precision: 12, scale: 3
    t.integer "total_input_tokens", default: 0
    t.integer "total_output_tokens", default: 0
    t.integer "total_thinking_tokens", default: 0
    t.string "trace_id", null: false
    t.datetime "updated_at", null: false
    t.index [ "agent_class", "agent_action" ], name: "idx_on_agent_class_agent_action_c68bed0fe3"
    t.index [ "agent_class" ], name: "index_active_agent_telemetry_traces_on_agent_class"
    t.index [ "agent_id" ], name: "index_active_agent_telemetry_traces_on_agent_id"
    t.index [ "created_at" ], name: "index_active_agent_telemetry_traces_on_created_at"
    t.index [ "service_name", "environment" ], name: "idx_on_service_name_environment_aa52e7b090"
    t.index [ "status" ], name: "index_active_agent_telemetry_traces_on_status"
    t.index [ "timestamp" ], name: "index_active_agent_telemetry_traces_on_timestamp"
    t.index [ "trace_id" ], name: "index_active_agent_telemetry_traces_on_trace_id", unique: true
  end

  create_table "active_agent_trace_evaluation_criterion_results", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "criterion_key", limit: 128, null: false
    t.string "criterion_type", limit: 32, null: false
    t.text "detail"
    t.json "evidence"
    t.integer "position", null: false
    t.string "reason", limit: 32
    t.decimal "score", precision: 4, scale: 3
    t.string "state", limit: 16, null: false
    t.integer "trace_evaluation_result_id", null: false
    t.datetime "updated_at", null: false
    t.index [ "criterion_key", "state" ], name: "index_active_agent_trace_eval_criteria_on_key_state"
    t.index [ "trace_evaluation_result_id", "position" ], name: "index_active_agent_trace_eval_criteria_identity", unique: true
  end

  create_table "active_agent_trace_evaluation_policies", force: :cascade do |t|
    t.datetime "activated_at"
    t.string "agent_action", limit: 255
    t.bigint "agent_id", null: false
    t.string "cap_period", limit: 8, default: "day", null: false
    t.decimal "cost_cap_usd", precision: 12, scale: 4
    t.datetime "created_at", null: false
    t.datetime "deactivated_at"
    t.integer "evaluation_id", null: false
    t.decimal "grade_fraction", precision: 6, scale: 5, default: "0.0", null: false
    t.integer "judge_call_cap", default: 0, null: false
    t.boolean "needs_judge", default: false, null: false
    t.datetime "open_ingest_ack_at"
    t.string "pause_reason", limit: 32
    t.decimal "period_cost_usd", precision: 14, scale: 6, default: "0.0", null: false
    t.integer "period_judge_calls", default: 0, null: false
    t.integer "period_results", default: 0, null: false
    t.datetime "period_started_at"
    t.integer "period_unpriced_calls", default: 0, null: false
    t.datetime "provider_ack_at"
    t.integer "result_cap", default: 1000, null: false
    t.string "state", limit: 16, default: "disabled", null: false
    t.string "trace_agent_class", limit: 255
    t.datetime "updated_at", null: false
    t.bigint "updated_by_id"
    t.index [ "evaluation_id" ], name: "index_active_agent_trace_eval_policies_on_evaluation", unique: true
    t.index [ "state", "agent_id" ], name: "index_active_agent_trace_eval_policies_on_state_agent"
    t.index [ "state", "trace_agent_class" ], name: "index_active_agent_trace_eval_policies_on_state_class"
  end

  create_table "active_agent_trace_evaluation_results", force: :cascade do |t|
    t.string "agent_action", limit: 255
    t.bigint "agent_id"
    t.bigint "agent_version_id"
    t.integer "attempts", default: 0, null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.string "evaluation_digest", limit: 64, null: false
    t.integer "evaluation_id", null: false
    t.json "evaluation_snapshot", null: false
    t.string "identity_key", limit: 32, null: false
    t.json "inputs"
    t.integer "judge_calls", default: 0, null: false
    t.decimal "judge_cost_usd", precision: 12, scale: 6
    t.integer "judge_input_tokens", default: 0, null: false
    t.string "judge_model", limit: 255
    t.integer "judge_output_tokens", default: 0, null: false
    t.string "judge_provider", limit: 64
    t.integer "judge_unpriced_calls", default: 0, null: false
    t.datetime "lease_expires_at"
    t.string "lease_token", limit: 36
    t.string "outcome", limit: 16
    t.bigint "policy_id"
    t.json "policy_snapshot"
    t.bigint "requested_by_id"
    t.decimal "score", precision: 4, scale: 3
    t.string "source", limit: 16, null: false
    t.string "status", limit: 16, default: "pending", null: false
    t.integer "telemetry_trace_id", null: false
    t.string "trace_fingerprint", limit: 64
    t.datetime "trace_received_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "evaluation_id", "source", "trace_received_at" ], name: "index_active_agent_trace_eval_results_report"
    t.index [ "policy_id", "status" ], name: "index_active_agent_trace_eval_results_policy_status"
    t.index [ "telemetry_trace_id", "evaluation_id", "identity_key" ], name: "index_active_agent_trace_eval_results_identity", unique: true
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index [ "blob_id" ], name: "index_active_storage_attachments_on_blob_id"
    t.index [ "record_type", "record_id", "name", "blob_id" ], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index [ "key" ], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index [ "blob_id", "variation_digest" ], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "agent_contexts", force: :cascade do |t|
    t.string "action_name", null: false
    t.string "agent_name", null: false
    t.integer "contextable_id"
    t.string "contextable_type"
    t.datetime "created_at", null: false
    t.text "instructions"
    t.json "options", default: {}
    t.integer "total_input_tokens", default: 0
    t.integer "total_output_tokens", default: 0
    t.string "trace_id"
    t.datetime "updated_at", null: false
    t.index [ "agent_name", "action_name" ], name: "index_agent_contexts_on_agent_name_and_action_name"
    t.index [ "contextable_type", "contextable_id" ], name: "index_agent_contexts_on_contextable"
    t.index [ "trace_id" ], name: "index_agent_contexts_on_trace_id"
  end

  create_table "agent_generations", force: :cascade do |t|
    t.integer "agent_context_id", null: false
    t.integer "cached_tokens", default: 0
    t.text "content"
    t.datetime "created_at", null: false
    t.float "duration_seconds"
    t.string "finish_reason"
    t.integer "input_tokens", default: 0
    t.string "model"
    t.integer "output_tokens", default: 0
    t.json "provenance", default: {}
    t.string "provider"
    t.json "raw_response"
    t.integer "reasoning_tokens", default: 0
    t.json "tool_calls", default: []
    t.string "trace_id"
    t.datetime "updated_at", null: false
    t.index [ "agent_context_id" ], name: "index_agent_generations_on_agent_context_id"
    t.index [ "trace_id" ], name: "index_agent_generations_on_trace_id"
  end

  create_table "agent_memories", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "memorable_id"
    t.string "memorable_type"
    t.string "scope", default: "default", null: false
    t.datetime "updated_at", null: false
    t.index [ "memorable_type", "memorable_id", "scope" ], name: "index_agent_memories_on_memorable_and_scope", unique: true
    t.index [ "memorable_type", "memorable_id" ], name: "index_agent_memories_on_memorable"
  end

  create_table "agent_memory_entries", force: :cascade do |t|
    t.integer "agent_memory_id", null: false
    t.string "category"
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.string "source_agent"
    t.datetime "updated_at", null: false
    t.index [ "agent_memory_id" ], name: "index_agent_memory_entries_on_agent_memory_id"
    t.index [ "category" ], name: "index_agent_memory_entries_on_category"
  end

  create_table "agent_messages", force: :cascade do |t|
    t.integer "agent_context_id", null: false
    t.json "attachments", default: []
    t.text "content"
    t.string "content_checksum"
    t.datetime "created_at", null: false
    t.json "metadata", default: {}
    t.json "provenance", default: {}
    t.string "role", null: false
    t.json "tool_arguments", default: {}
    t.string "tool_call_id"
    t.string "tool_name"
    t.json "tool_result"
    t.datetime "updated_at", null: false
    t.index [ "agent_context_id" ], name: "index_agent_messages_on_agent_context_id"
    t.index [ "role" ], name: "index_agent_messages_on_role"
    t.index [ "tool_call_id" ], name: "index_agent_messages_on_tool_call_id"
  end

  create_table "agent_runs", force: :cascade do |t|
    t.string "action_name"
    t.string "agent_name"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.integer "duration_ms"
    t.text "error_message"
    t.json "events", default: []
    t.json "input_params", default: {}
    t.text "input_prompt"
    t.integer "input_tokens", default: 0
    t.string "instructions_digest"
    t.text "output"
    t.json "output_metadata", default: {}
    t.integer "output_tokens", default: 0
    t.integer "runnable_id"
    t.string "runnable_type"
    t.datetime "started_at"
    t.string "status", default: "pending", null: false
    t.string "trace_id"
    t.datetime "updated_at", null: false
    t.index [ "instructions_digest" ], name: "index_agent_runs_on_instructions_digest"
    t.index [ "runnable_type", "runnable_id" ], name: "index_agent_runs_on_runnable"
    t.index [ "status" ], name: "index_agent_runs_on_status"
    t.index [ "trace_id" ], name: "index_agent_runs_on_trace_id"
  end

  create_table "posts", force: :cascade do |t|
    t.text "content"
    t.datetime "created_at", null: false
    t.boolean "published", default: false
    t.datetime "published_at"
    t.integer "state", default: 0
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index [ "published" ], name: "index_posts_on_published"
    t.index [ "user_id" ], name: "index_posts_on_user_id"
  end

  create_table "profiles", force: :cascade do |t|
    t.text "bio"
    t.datetime "created_at", null: false
    t.string "location"
    t.json "social_links"
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.string "website"
    t.index [ "user_id" ], name: "index_profiles_on_user_id", unique: true
  end

  create_table "users", force: :cascade do |t|
    t.boolean "active", default: true
    t.integer "age"
    t.datetime "created_at", null: false
    t.string "email", null: false
    t.string "name", null: false
    t.string "role", default: "user"
    t.datetime "updated_at", null: false
    t.index [ "email" ], name: "index_users_on_email", unique: true
  end

  add_foreign_key "active_agent_draft_pull_requests", "active_agent_code_sessions", column: "code_session_id", on_delete: :nullify
  add_foreign_key "active_agent_evaluation_annotations", "active_agent_evaluation_scenario_results", column: "evaluation_scenario_result_id", on_delete: :cascade
  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "agent_generations", "agent_contexts"
  add_foreign_key "agent_memory_entries", "agent_memories"
  add_foreign_key "agent_messages", "agent_contexts"
  add_foreign_key "posts", "users"
  add_foreign_key "profiles", "users"
  add_foreign_key "active_agent_interaction_feedbacks", "active_agent_telemetry_traces", column: "telemetry_trace_id", on_delete: :cascade
  add_foreign_key "active_agent_trace_evaluation_criterion_results", "active_agent_trace_evaluation_results", column: "trace_evaluation_result_id", on_delete: :cascade
  add_foreign_key "active_agent_trace_evaluation_policies", "active_agent_evaluations", column: "evaluation_id", on_delete: :cascade
  add_foreign_key "active_agent_trace_evaluation_results", "active_agent_evaluations", column: "evaluation_id", on_delete: :cascade
  add_foreign_key "active_agent_trace_evaluation_results", "active_agent_telemetry_traces", column: "telemetry_trace_id", on_delete: :cascade
  add_foreign_key "active_agent_trace_evaluation_results", "active_agent_trace_evaluation_policies", column: "policy_id", on_delete: :nullify
end
