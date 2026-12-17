# frozen_string_literal: true

require "test_helper"

class FeedbackTestAccount < ActiveRecord::Base
  self.table_name = "feedback_test_accounts"
end
unless FeedbackTestAccount.connection.table_exists?(:feedback_test_accounts)
  FeedbackTestAccount.connection.create_table(:feedback_test_accounts) { |t| t.string :telemetry_api_key }
end
# The standard dummy trace is loaded in single-tenant mode. This subclass
# supplies tenant scoping without mutating the shared trace table in tests.
class FeedbackTenantTrace < ActionAgent::TelemetryTrace
  class_attribute :visible_trace_ids, default: {}
  def self.for_account(account)
    where(id: visible_trace_ids.fetch(account&.id, []))
  end
end

class InteractionFeedbackApiTest < ActionDispatch::IntegrationTest
  def setup
    @trace = ActionAgent::TelemetryTrace.create!(trace_id: "feedback-#{SecureRandom.hex(8)}",
      spans: [ { "span_id" => "response-1", "type" => "llm" } ])
    ActionAgent.ingest_api_key = "feedback-secret"
  end

  def teardown
    ActionAgent.ingest_api_key = nil
    ActionAgent.multi_tenant = false
    ActionAgent.account_class = nil
    ActionAgent.trace_model_class = nil
    ActionAgent.current_account_resolver = nil
    FeedbackTenantTrace.visible_trace_ids = {}
  end

  def submit(overrides = {}, token: "feedback-secret", **fields)
    post "/activeagents/api/feedback", params: { feedback: {
      trace_id: @trace.trace_id, feedback_id: "vote-1", rating: "positive"
    }.merge(overrides).merge(fields) }, headers: { "Authorization" => "Bearer #{token}" }, as: :json
  end

  test "records optional comment and response span and returns them in dashboard" do
    submit(comment: "Useful", span_id: "response-1", user_reference: "user-1")
    assert_response :success
    get "/activeagents/api/feedback"
    assert_response :success
    result = response.parsed_body
    assert_equal 1, result["total"]
    assert_equal 100.0, result["positive_percentage"]
    assert_equal "Useful", result["feedback"].first["comment"]
    assert_equal @trace.trace_id, result["feedback"].first["trace_id"]
  end

  test "retries and changed ratings replace the same vote and clear comments" do
    submit(comment: "Useful")
    submit(rating: "negative", comment: nil)
    assert_response :success
    rows = ActionAgent::InteractionFeedback.where(telemetry_trace_id: @trace.id)
    assert_equal 1, rows.count
    assert_equal "negative", rows.first.rating
    assert_nil rows.first.comment
  end

  test "requires ingest authentication and validates targets and ratings" do
    submit({}, token: "wrong")
    assert_response :unauthorized
    submit(trace_id: "not-yet-ingested")
    assert_response :not_found
    submit(rating: "neutral")
    assert_response :unprocessable_entity
    submit(span_id: "unrelated")
    assert_response :unprocessable_entity
    submit(comment: "x" * 5001)
    assert_response :unprocessable_entity
    submit(feedback_id: "")
    assert_response :unprocessable_entity
    assert_equal 0, ActionAgent::InteractionFeedback.where(telemetry_trace_id: @trace.id).count
  end

  test "filters counts dates and pages without changing the denominator to a page" do
    51.times do |i|
      ActionAgent::InteractionFeedback.create!(telemetry_trace: @trace, feedback_id: "vote-#{i}", rating: i.zero? ? "negative" : "positive")
    end
    get "/activeagents/api/feedback", params: { page: 2 }
    assert_response :success
    assert_equal 51, response.parsed_body["total"]
    assert_equal 1, response.parsed_body["feedback"].size
    get "/activeagents/api/feedback", params: { rating: "negative", from: Date.current.iso8601, to: Date.current.iso8601 }
    assert_equal 1, response.parsed_body["total"]
    assert_equal 0.0, response.parsed_body["positive_percentage"]
    get "/activeagents/api/feedback", params: { from: "bad" }
    assert_response :bad_request
  end

  test "records implicit signals and refuses sources the ingest key may not report" do
    submit(feedback_id: "regen-1", rating: "negative", source: "implicit", signal: "regenerated")
    assert_response :success
    assert_equal "implicit", response.parsed_body.dig("feedback", "source")
    submit(feedback_id: "vote-2", source: "reviewer")
    assert_response :unprocessable_entity
    submit(feedback_id: "vote-3", signal: "regenerated")
    assert_response :unprocessable_entity
    submit(feedback_id: "vote-4", source: "implicit", signal: "Not A Token")
    assert_response :unprocessable_entity
    get "/activeagents/api/feedback", params: { source: "implicit" }
    assert_equal 1, response.parsed_body["total"]
    get "/activeagents/api/feedback", params: { source: "robot" }
    assert_response :bad_request
  end

  test "a dashboard user marks a trace, changes the mark and clears it" do
    put "/activeagents/api/traces/#{@trace.trace_id}/review", params: { rating: "negative", comment: "Wrong tool" }, as: :json
    assert_response :success
    put "/activeagents/api/traces/#{@trace.id}/review", params: { rating: "positive" }, as: :json
    assert_response :success
    reviews = ActionAgent::InteractionFeedback.where(telemetry_trace_id: @trace.id, source: "reviewer")
    assert_equal [ "positive" ], reviews.pluck(:rating)
    assert_nil reviews.first.comment

    get "/activeagents/api/feedback", params: { trace: @trace.trace_id }
    assert_equal true, response.parsed_body["feedback"].first["mine"]
    get "/activeagents/api/traces/#{@trace.trace_id}"
    assert_equal({ "positive" => 1, "negative" => 0 }, response.parsed_body.dig("trace", "feedback"))

    put "/activeagents/api/traces/#{@trace.trace_id}/review", params: { rating: "neutral" }, as: :json
    assert_response :unprocessable_entity
    put "/activeagents/api/traces/missing/review", params: { rating: "positive" }, as: :json
    assert_response :not_found

    delete "/activeagents/api/traces/#{@trace.trace_id}/review"
    assert_response :no_content
    assert_equal 0, reviews.count
  end

  test "the ingest key cannot overwrite a dashboard review" do
    put "/activeagents/api/traces/#{@trace.trace_id}/review", params: { rating: "negative" }, as: :json
    submit(feedback_id: ActionAgent::InteractionFeedback.review_id_for(nil), rating: "positive")
    assert_response :unprocessable_entity
    assert_equal "negative", ActionAgent::InteractionFeedback.find_by!(telemetry_trace_id: @trace.id).rating
  end

  test "before the sources migration runs, votes are still accepted and what needs it says so" do
    ActionAgent::InteractionFeedback.stub(:sources?, false) do
      submit(source: "end_user")
      assert_response :ok
      assert_equal "positive", ActionAgent::InteractionFeedback.find_by!(feedback_id: "vote-1").rating

      submit(feedback_id: "signal-1", rating: "negative", source: "implicit", signal: "regenerated")
      assert_response :unprocessable_entity
      assert_match(/db:migrate/, response.parsed_body["error"].first)

      put "/activeagents/api/traces/#{@trace.trace_id}/review", params: { rating: "negative" }, as: :json
      assert_response :unprocessable_entity
      assert_match(/db:migrate/, response.parsed_body["error"])

      get "/activeagents/api/feedback/attention"
      assert_response :ok
    end

    unmigrated = ActionAgent::InteractionFeedback.new
    unmigrated.stub(:has_attribute?, false) do
      assert_equal "end_user", unmigrated.source
      assert_nil unmigrated.signal
    end
  end

  test "attention ranks flagged traces, groups their users and sessions, and drops dismissed ones" do
    ActionAgent::TelemetryTrace.delete_all
    now = Time.current
    trace = lambda do |name, status: "OK", user: nil, session: nil, at: nil|
      at ||= now - 1.hour
      attributes = { "user.id" => user, "session.id" => session }.compact
      ActionAgent::TelemetryTrace.create!(trace_id: "#{name}-#{SecureRandom.hex(4)}", timestamp: at, status: status,
        spans: [ { "span_id" => "root", "parent_span_id" => nil, "attributes" => attributes } ])
    end
    feedback = lambda do |target, id, **attributes|
      ActionAgent::InteractionFeedback.create!({ telemetry_trace: target, feedback_id: id, rating: "negative" }.merge(attributes))
    end
    worst = trace.call("worst", status: "ERROR", user: "user-9", session: "chat-1")
    feedback.call(worst, "vote", comment: "Not what I asked", user_reference: "user-1")
    feedback.call(worst, "regen", source: "implicit", signal: "regenerated")
    failed = trace.call("failed", status: "ERROR", session: "chat-1")
    dismissed = trace.call("dismissed", user: "user-2")
    feedback.call(dismissed, "vote")
    feedback.call(dismissed, "review:dashboard", source: "reviewer", rating: "positive")
    fine = trace.call("fine")
    feedback.call(fine, "vote", rating: "positive")
    old = trace.call("old", status: "ERROR", at: now - 30.days)

    get "/activeagents/api/feedback/attention"
    assert_response :success
    report = response.parsed_body
    assert_equal [ worst.trace_id, failed.trace_id ], report["traces"].map { |row| row["trace_id"] }
    assert_not_includes report["traces"].map { |row| row["trace_id"] }, old.trace_id
    attention = report["traces"].first["attention"]
    assert_equal 7, attention["score"]
    assert_equal [ "thumbs down", "implicit signal", "failed" ], attention["reasons"]
    assert_equal [ "regenerated" ], attention["signals"]
    assert_equal "Not what I asked", attention["comment"]
    assert_equal "user-1", attention["user_reference"], "feedback names the user ahead of the trace"
    assert_equal [ { "user_reference" => "user-1", "traces" => 1, "score" => 7, "negative" => 2, "last_seen" => worst.timestamp.iso8601 } ],
      report["users"]
    assert_equal 2, report["sessions"].first["traces"]
    assert_equal 9, report["sessions"].first["score"]
    assert_equal false, report["truncated"]

    get "/activeagents/api/feedback/attention", params: { limit: 1 }
    assert_equal 1, response.parsed_body["traces"].size
    assert_equal 2, response.parsed_body["total"]
    assert_equal true, response.parsed_body["truncated"]
    get "/activeagents/api/feedback/attention", params: { agent_id: -1 }
    assert_response :not_found
  end

  test "attention counts and groups qualifying traces beyond the display limit" do
    now = Time.current
    spans = [ { "span_id" => "root", "attributes" => { "user.id" => "u", "session.id" => "s" } } ]
    rows = 201.times.map do |i|
      { trace_id: "failed-#{i}", status: "ERROR", spans: spans, timestamp: now - (i + 1).seconds }
    end
    ActionAgent::TelemetryTrace.insert_all!(rows)

    get "/activeagents/api/feedback/attention", params: { limit: 200 }
    assert_response :success
    report = response.parsed_body
    assert_equal 201, report["total"]
    assert_equal true, report["truncated"]
    assert_equal (0...200).map { |i| "failed-#{i}" }, report["traces"].pluck("trace_id")
    assert_equal 201, report["users"].sole["traces"]
    assert_equal 201, report["sessions"].sole["traces"]
  end

  test "trace listings carry each trace's feedback counts" do
    @trace.update!(timestamp: Time.current)
    submit(rating: "negative")
    get "/activeagents/api/traces"
    assert_response :success
    row = response.parsed_body["traces"].find { |trace| trace["trace_id"] == @trace.trace_id }
    assert_equal({ "positive" => 0, "negative" => 1 }, row["feedback"])
  end

  test "rejects malformed envelopes and returns an empty summary" do
    post "/activeagents/api/feedback", params: { feedback: "bad" },
      headers: { "Authorization" => "Bearer feedback-secret" }, as: :json
    assert_response :bad_request
    get "/activeagents/api/feedback"
    assert_equal 0, response.parsed_body["total"]
    assert_nil response.parsed_body["positive_percentage"]
    get "/activeagents/api/feedback", params: { rating: "neutral" }
    assert_response :bad_request
  end

  test "agent filtering uses the same trace identity as the traces dashboard" do
    agent = ActionAgent::Agent.create!(name: "Feedback probe", provider: "mock", model: "mock")
    @trace.update!(agent_class: agent.reported_agent_class)
    submit
    get "/activeagents/api/feedback", params: { agent_id: agent.id }
    assert_response :success
    assert_equal 1, response.parsed_body["total"]
    get "/activeagents/api/feedback", params: { agent_id: -1 }
    assert_response :not_found
  end

  test "keys and dashboard accounts cannot reach another tenant's feedback" do
    a = FeedbackTestAccount.create!(telemetry_api_key: "tenant-a")
    b = FeedbackTestAccount.create!(telemetry_api_key: "tenant-b")
    ActionAgent.multi_tenant = true
    ActionAgent.account_class = "FeedbackTestAccount"
    ActionAgent.trace_model_class = "FeedbackTenantTrace"
    FeedbackTenantTrace.visible_trace_ids = { a.id => [ @trace.id ], b.id => [] }
    submit({}, token: "tenant-b")
    assert_response :not_found
    submit({}, token: "tenant-a")
    assert_response :success
    ActionAgent.current_account_resolver = ->(_controller) { b }
    get "/activeagents/api/feedback"
    assert_response :success
    assert_equal 0, response.parsed_body["total"]
    ActionAgent.current_account_resolver = ->(_controller) { a }
    get "/activeagents/api/feedback"
    assert_equal 1, response.parsed_body["total"]
  end
end
