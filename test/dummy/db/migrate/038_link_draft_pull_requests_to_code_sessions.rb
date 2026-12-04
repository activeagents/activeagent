# frozen_string_literal: true

class LinkDraftPullRequestsToCodeSessions < ActiveRecord::Migration[7.2]
  def change
    prefix = ActionAgent.table_name_prefix
    add_reference "#{prefix}draft_pull_requests", :code_session, null: true,
      foreign_key: { to_table: "#{prefix}code_sessions", on_delete: :nullify }

    reversible { |direction| direction.up { link_legacy_fix_drafts } }
  end

  private

  # Earlier versions appended the two run links and a session footer to fix
  # drafts. Ordinary checkout PRs and truncated reports have no reliable ID.
  def link_legacy_fix_drafts
    requests = migration_table("draft_pull_requests")
    sessions = migration_table("code_sessions")
    runs = migration_table("evaluation_runs")
    requests.where(code_session_id: nil).where("body LIKE ?", "%## Evaluation fix\n%").find_each do |request|
      report, heading, summary = request.body.rpartition("\n\n## Session summary\n")
      next if heading.empty?

      id = summary[/\n\nCode session #([1-9]\d{0,18})\. Review the diff and full-suite regressions before merging\.\z/, 1]
      next unless id

      attempt = sessions.find_by(id: id, sandbox_session_id: request.sandbox_session_id)
      next unless attempt&.evaluation_run_id && attempt.verification_run_id

      evaluation_id = runs.where(id: attempt.evaluation_run_id).pick(:evaluation_id)
      next unless evaluation_id && runs.exists?(id: attempt.verification_run_id, evaluation_id: evaluation_id)
      next unless legacy_report?(report, evaluation_id, attempt)

      root = retry_root(sessions, attempt)
      request.update_columns(code_session_id: root.id) if root
    end
  end

  def legacy_report?(report, evaluation_id, attempt)
    _, heading, section = ("\n" + report).rpartition("\n## Evaluation fix\n")
    return false if heading.empty?

    base = section[%r{^\[Original run\]\((https?://[^\s()]+/evaluations/#{evaluation_id}/runs)/#{attempt.evaluation_run_id}\)$}, 1]
    return false unless base

    section.include?("\n\n[Original run](#{base}/#{attempt.evaluation_run_id})\n" \
      "[Verification run](#{base}/#{attempt.verification_run_id})\n\n" \
      "| Scenario / model | Before | After | Score change | Fault |\n| --- | --- | --- | --- | --- |")
  end

  def retry_root(sessions, attempt)
    history = sessions.where(sandbox_session_id: attempt.sandbox_session_id, evaluation_run_id: attempt.evaluation_run_id)
    while (parent_id = attempt.previous_code_session_id)
      # A retry referenced a finished attempt that already existed.
      return unless parent_id < attempt.id
      parent = history.find_by(id: parent_id)
      return unless parent && parent.fix_item == attempt.fix_item
      attempt = parent
    end
    attempt
  end

  def migration_table(name)
    Class.new(ActiveRecord::Base).tap { |model| model.table_name = "#{ActionAgent.table_name_prefix}#{name}" }
  end
end
