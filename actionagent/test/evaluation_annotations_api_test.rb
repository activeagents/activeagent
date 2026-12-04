# frozen_string_literal: true

require "test_helper"

class EvaluationAnnotationsApiTest < ActionDispatch::IntegrationTest
  def setup
    @agent = ActionAgent::Agent.create!(name: "Library guide", provider: "mock", model: "mock")
    @evaluation = @agent.evaluations.new(name: "Book searches", judge_kind: "rules")
    @scenario = @evaluation.scenarios.build(key: "opening", prompt: "When does the library open?")
    @evaluation.save!
    @run = @evaluation.evaluation_runs.create!(status: :complete)
    @result = @run.scenario_results.create!(scenario: @scenario, model: "mock", status: :passed,
      output: "At nine.", tool_calls: [ { name: "read_hours", arguments: { day: "Monday" } } ],
      diagnosis: { _scenario_snapshot: @scenario.as_json_summary })
  end

  test "imported replay evidence and annotations remain attached to the original trial" do
    @scenario.update!(prompt: "What books are new?")
    get "#{result_path}/transcript"
    assert_response :success
    assert_equal "scenario", response.parsed_body["source"]
    assert_equal %w[user tool assistant], response.parsed_body["messages"].pluck("role")
    assert_equal "When does the library open?", response.parsed_body.dig("messages", 0, "content")
    note = { purpose: "judging", body: "Reward the lookup of Monday hours.", message_key: "tool-0", request_key: "fixture-1" }
    assert_difference -> { @result.annotations.count }, 1 do
      2.times do
        post "#{result_path}/annotations", params: { annotation: note }, as: :json
        assert_response :created
      end
    end
    get "#{result_path}/transcript"
    annotation = response.parsed_body["annotations"].sole
    assert_equal "Turn 2 · read_hours", annotation["message_label"]
    assert_equal note[:body], annotation["body"]
    assert_equal "judging", annotation["purpose"]

    sibling = @run.scenario_results.create!(scenario: @scenario, model: "mock", status: :passed, diagnosis: { _trial: 2 })
    get "#{result_path(sibling)}/transcript"
    assert_empty response.parsed_body["annotations"]
    post "#{result_path(sibling)}/annotations", params: { annotation: { purpose: "training", body: "Ask for the weekday.", request_key: "fixture-1" } }, as: :json
    assert_response :created
    assert_nil response.parsed_body.dig("annotation", "message_key")
    assert_equal "training", response.parsed_body.dig("annotation", "purpose")
  end

  test "a persisted conversation ends before the next replay and uses its original instructions" do
    run = @agent.agent_runs.create!(input_prompt: "Opening time?", status: :complete,
      output_metadata: { instructions: "Cite the library schedule." })
    context = ActionAgent::AgentContext.create!(contextable: @agent, agent_name: @agent.telemetry_agent_class, action_name: "ask")
    context.add_user_message("Opening time?", provenance: { trace_id: run.trace_id })
    answer = context.add_assistant_message("Nine on Monday.")
    context.add_user_message("Later conversation", provenance: { trace_id: "unrelated-run" })
    @result.update!(agent_run: run)
    get "#{result_path}/transcript"
    assert_response :success
    assert_equal "conversation", response.parsed_body["source"]
    assert_equal [ "Cite the library schedule.", "Opening time?", "Nine on Monday." ], response.parsed_body["messages"].pluck("content")
    post "#{result_path}/annotations", params: { annotation: { purpose: "training", message_key: answer.id.to_s,
      body: "Include the weekday.", request_key: "native" } }, as: :json
    assert_response :created
    assert_equal "Turn 3 · assistant", response.parsed_body.dig("annotation", "message_label")
  end

  test "captured telemetry supplies a conversation only for the evaluated agent" do
    trace = ActionAgent::TelemetryTrace.create!(trace_id: "fixture-trace", timestamp: Time.current, agent_class: @agent.reported_agent_class,
      agent_id: @agent.id, spans: [ { type: "llm", attributes: { "llm.prompt" => "What time?", "llm.completion" => "Nine." } } ])
    @result.update!(diagnosis: { _replay_metadata: { trace_id: trace.trace_id } })
    get "#{result_path}/transcript"
    assert_response :success
    assert_equal "trace", response.parsed_body["source"]
    assert_equal [ "What time?", "Nine." ], response.parsed_body["messages"].pluck("content")

    other = ActionAgent::Agent.create!(name: "Other guide", provider: "mock", model: "mock")
    trace.update!(agent_id: other.id)
    get "#{result_path}/transcript"
    assert_equal "scenario", response.parsed_body["source"]
  end

  test "a note is exported with its replay, is kept once per request key, and can be deleted" do
    note = { purpose: "training", body: "Name the weekday\nin the answer.", message_key: "answer", request_key: "fixture-2" }
    post "#{result_path}/annotations", params: { annotation: note }, as: :json
    assert_response :created
    id = response.parsed_body.dig("annotation", "id")

    markdown = @run.reload.to_report.to_markdown
    assert_includes markdown, "> **Training note · Turn 3 · assistant** — Name the weekday in the answer."
    assert_includes @run.to_report.to_html, "<strong>Training note · Turn 3 · assistant</strong>"

    # A repeat of the request is answered by the unique index, with the
    # first one's note, whatever else it carries.
    assert_no_difference -> { @result.annotations.count } do
      post "#{result_path}/annotations", params: { annotation: note.merge(body: "A second submit.") }, as: :json
      assert_response :created
      assert_equal [ id, note[:body] ], response.parsed_body.fetch("annotation").values_at("id", "body")
    end

    ActionAgent.stub(:agents_for, ActionAgent::Agent.none) do
      delete "#{result_path}/annotations/#{id}"
      assert_response :not_found
    end
    assert_difference -> { @result.annotations.count }, -1 do
      delete "#{result_path}/annotations/#{id}"
      assert_response :no_content
    end
    refute_includes @run.reload.to_report.to_markdown, "Training note"
  end

  test "a missing turn or invalid use is rejected and inaccessible results stay private" do
    note = { purpose: "training", body: "Cite the schedule.", request_key: "fixture" }
    [ { message_key: "missing" }, { body: " " }, { purpose: "other" } ].each do |change|
      assert_no_difference -> { ActionAgent::EvaluationAnnotation.count } do
        post "#{result_path}/annotations", params: { annotation: note.merge(change) }, as: :json
        assert_response :unprocessable_entity
      end
    end
    other_run = @evaluation.evaluation_runs.create!(status: :complete)
    get "#{result_path(@result, other_run)}/transcript"
    assert_response :not_found
    ActionAgent.stub(:agents_for, ActionAgent::Agent.none) do
      get "#{result_path}/transcript"
      assert_response :not_found
      post "#{result_path}/annotations", params: { annotation: note }, as: :json
      assert_response :not_found
    end
  end

  private

  def result_path(result = @result, run = @run)
    "/activeagents/api/evaluations/#{@evaluation.id}/runs/#{run.id}/results/#{result.id}"
  end
end
