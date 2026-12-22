# frozen_string_literal: true

require "test_helper"

class JudgeCalibrationTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  Calibration = ActionAgent::JudgeCalibration

  JudgeReply = Struct.new(:content, :model) do
    def message = Struct.new(:content).new(content)
    def usage = Struct.new(:input_tokens, :output_tokens).new(100, 10)
    def generate_now = self
  end

  def setup
    [ ActionAgent::Agent, ActionAgent::TelemetryTrace, ActionAgent::ProviderKey, ActionAgent::ApiKey ].each(&:delete_all)
    ActionAgent::ProviderKey.create!(provider: "openrouter", credential: "sk-or-judge")
    @agent = ActionAgent::Agent.create!(name: "Support", slug: "support", provider: "mock", model: "mock-model", status: :active)
    @evaluation = @agent.evaluations.create!(name: "Quality", judge_kind: "llm", criteria: [
      { "key" => "resolves_request", "type" => "llm_judge", "config" => { "prompt" => "The answer resolves what the user asked." } }
    ])
  end

  # A trace of the agent with its prompt and answer captured, rated by +ratings+
  # (source => rating, or => [rating, comment]).
  def rated_trace(prompt, answer, ratings, captured: true, timestamp: Time.current, history: [])
    attributes = captured ? { "prompt.input.messages" => (history + [ { role: "user", content: prompt } ]).to_json } : {}
    trace = ActionAgent::TelemetryTrace.create_from_payload({
      "trace_id" => SecureRandom.hex(16), "service_name" => "support-app", "timestamp" => timestamp.iso8601(6),
      "spans" => [
        { "span_id" => "root", "parent_span_id" => nil, "name" => "SupportAgent.answer", "type" => "root", "start_time" => timestamp.iso8601(6),
          "attributes" => { "agent.class" => "SupportAgent", "agent.action" => "answer" } },
        { "span_id" => "prompt", "parent_span_id" => "root", "type" => "prompt", "start_time" => timestamp.iso8601(6), "attributes" => attributes },
        { "span_id" => "llm", "parent_span_id" => "root", "type" => "llm", "start_time" => timestamp.iso8601(6),
          "attributes" => captured ? { "llm.output.message" => answer } : {} }
      ]
    })
    ratings.each_with_index do |(source, (rating, comment)), index|
      ActionAgent::InteractionFeedback.create!(telemetry_trace: trace, feedback_id: "#{source}-#{index}", source: source.to_s.sub(/\d+\z/, ""),
        rating: rating, comment: comment)
    end
    trace
  end

  # Scores an answer 0.9 unless it holds "never", and proposes one rewording.
  def judge_class
    Class.new do
      define_singleton_method(:prompt) do |message:, instructions:|
        content = if instructions == ActiveAgent::Evals::Judge::REVISE_INSTRUCTIONS
          { prompt: "The answer attempts the request before declining.", rationale: "It accepted a refusal." }.to_json
        else
          { score: message.include?("never offered") ? 0.1 : 0.9 }.to_json
        end
        JudgeReply.new(content, "judge-model")
      end
    end
  end

  def run_check(evaluation = @evaluation, **options)
    token = Calibration.start!(evaluation, **options)["token"]
    service = Calibration.new(evaluation)
    service.stub(:judge_class, judge_class) { service.call(token) }
    evaluation.reload.config[Calibration::CONFIG_KEY]
  end

  test "judges the rated traces and stores where the judge parts from the people" do
    rated_trace("Where is order ABC-123?", "It shipped on Tuesday.", { end_user: "positive" })
    refused = rated_trace("Cancel order ABC-123", "Sorry, I cannot help with that.", { end_user: "positive", reviewer: [ "negative", "It never tried." ] })
    rated_trace("What is the refund window?", "Refunds are never offered.", { end_user: "negative" })
    rated_trace("Is the store open?", "Yes.", { implicit: "negative" })

    state = run_check

    assert_equal "complete", state["status"]
    assert_equal 3, state["examples"], "an implicit signal was read as a label"
    assert_in_delta 0.667, state["agreement"]
    assert_equal({ "positive" => 1, "negative" => 2 }, state["ratings"])
    assert_equal [ { "id" => refused.id.to_s, "kind" => "lenient", "rating" => "negative", "score" => 0.9,
                     "scores" => { "resolves_request" => 0.9 }, "trace_id" => refused.trace_id } ], state["disagreements"]
    assert_equal "The answer attempts the request before declining.", state["suggestions"].first["prompt"]
    assert_equal({ "score" => 3, "revise" => 1 }, state.dig("judge_usage", "by_kind"))
  end

  test "leaves out traces with a tied label or no captured content, and says how many" do
    rated_trace("Where is order ABC-123?", "It shipped on Tuesday.", { end_user1: "positive", end_user2: "negative" })
    rated_trace("Cancel order ABC-123", "Done.", { reviewer: "positive" }, captured: false)
    rated_trace("Old question", "Old answer.", { reviewer: "positive" }, timestamp: 40.days.ago)

    state = run_check

    assert_equal "complete", state["status"]
    assert_equal 0, state["examples"]
    assert_equal 1, state["labelled"]
    assert_equal 1, state["without_content"]
    assert_nil state["judge_usage"]
  end

  test "only grades and previews the current captured exchange" do
    history = [ { role: "user", content: "First question" }, { role: "assistant", content: "First answer" } ]
    trace = rated_trace("Second question", "Second answer", { reviewer: "negative" }, history: history)
    rated_trace("Missing completion", nil, { reviewer: "negative" }, history: history)

    state = run_check
    assert_equal [ 1, 1 ], state.values_at("examples", "without_content")
    get "/activeagents/api/evaluations/#{@evaluation.id}/calibration"
    row = response.parsed_body.dig("calibration", "disagreements").sole
    assert_equal trace.trace_id, row["trace_id"]
    assert_equal({ "input" => "Second question", "output" => "Second answer" }, row["preview"])
  end

  test "a missing final generation cannot borrow an earlier generation's completion" do
    trace = rated_trace("Final question", nil, { reviewer: "negative" })
    earlier = { "type" => "llm", "start_time" => 1.minute.ago.iso8601(6),
                "attributes" => { "llm.prompt" => "Earlier question", "llm.completion" => "Earlier answer" } }
    trace.update!(spans: trace.spans + [ earlier ])
    assert_nil Calibration.exchange(trace)
  end

  test "refuses a host adapter's suite before enqueue and rechecks the adapter on the worker" do
    @evaluation.scenarios.create!(key: "sample", prompt: "Sample question")
    token = Calibration.start!(@evaluation)["token"]
    resolver = ->(_evaluation) { ->(**) { flunk "Calibration must not replay the suite" } }

    ActionAgent.stub(:scenario_evaluation_adapter_resolver, -> { resolver }) do
      assert_no_enqueued_jobs do
        post "/activeagents/api/evaluations/#{@evaluation.id}/calibration", as: :json
        assert_response :unprocessable_entity
        assert_match(/host adapter/, response.parsed_body.fetch("errors").first)
      end
      assert_raises(Calibration::Refused) { Calibration.call(@evaluation, token) }
      assert_equal "failed", @evaluation.reload.config.dig(Calibration::CONFIG_KEY, "status")
    end
  end

  test "a framework without calibration returns upgrade guidance before enqueueing" do
    stub_const(ActiveAgent, :Evals, Module.new) do
      assert_no_enqueued_jobs do
        assert_match(/Upgrade the activeagent gem/, assert_raises(Calibration::Refused) { Calibration.start!(@evaluation) }.message)
      end
    end
    assert_nil @evaluation.reload.config[Calibration::CONFIG_KEY]
  end

  test "the API exposes an expired check and accepts its replacement" do
    old_token = Calibration.start!(@evaluation)["token"]
    get "/activeagents/api/evaluations/#{@evaluation.id}/calibration"
    assert_equal false, response.parsed_body.dig("calibration", "retryable")

    travel 31.minutes do
      get "/activeagents/api/evaluations/#{@evaluation.id}/calibration"
      assert_equal true, response.parsed_body.dig("calibration", "retryable")
      post "/activeagents/api/evaluations/#{@evaluation.id}/calibration", as: :json
      assert_response :accepted
      assert_equal false, response.parsed_body.dig("calibration", "retryable")
      assert_nil Calibration.call(@evaluation, old_token)
      assert_equal "pending", @evaluation.reload.config.dig(Calibration::CONFIG_KEY, "status")
    end
  end

  test "takes the newest of each rating before filling the limit" do
    3.times { |i| rated_trace("Question #{i}", "Good answer #{i}.", { reviewer: "positive" }, timestamp: i.minutes.ago) }
    rated_trace("Old question", "Refunds are never offered.", { reviewer: "negative" }, timestamp: 2.days.ago)

    state = run_check(limit: 2)

    assert_equal({ "negative" => 1, "positive" => 1 }, state["ratings"])
  end

  test "the API starts a check, refuses a second one, and reads the result with the person's comment" do
    trace = rated_trace("Cancel order ABC-123", "Sorry, I cannot help with that.", { reviewer: [ "negative", "It never tried." ] })

    get "/activeagents/api/evaluations/#{@evaluation.id}/calibration"
    assert_equal "none", response.parsed_body.dig("calibration", "status")

    assert_enqueued_with(job: ActionAgent::JudgeCalibrationJob) do
      post "/activeagents/api/evaluations/#{@evaluation.id}/calibration", params: { limit: 5 }, as: :json
    end
    assert_response :accepted
    assert_equal "pending", response.parsed_body.dig("calibration", "status")
    assert_nil response.parsed_body.dig("calibration", "token")

    post "/activeagents/api/evaluations/#{@evaluation.id}/calibration", as: :json
    assert_response :unprocessable_entity

    token = @evaluation.reload.config.dig(Calibration::CONFIG_KEY, "token")
    service = Calibration.new(@evaluation)
    service.stub(:judge_class, judge_class) { service.call(token) }

    get "/activeagents/api/evaluations/#{@evaluation.id}/calibration"
    row = response.parsed_body.dig("calibration", "disagreements").first
    assert_equal "It never tried.", row["comment"]
    assert_equal "Cancel order ABC-123", row.dig("preview", "input")

    trace.destroy
    get "/activeagents/api/evaluations/#{@evaluation.id}/calibration"
    row = response.parsed_body.dig("calibration", "disagreements").first
    assert_equal true, row["trace_missing"]
    assert_nil row["comment"]

    get "/activeagents/api/evaluations/#{@evaluation.id}"
    assert_nil response.parsed_body.dig("evaluation", "config", Calibration::CONFIG_KEY)
  end

  test "applying a suggestion rewords the criterion and keeps what it replaced" do
    rated_trace("Cancel order ABC-123", "Sorry, I cannot help with that.", { reviewer: "negative" })
    run_check

    post "/activeagents/api/evaluations/#{@evaluation.id}/calibration/apply", params: { key: "resolves_request" }, as: :json
    assert_response :success

    criterion = @evaluation.reload.criteria.first
    assert_equal "The answer attempts the request before declining.", criterion.dig("config", "prompt")
    assert_equal "The answer resolves what the user asked.", criterion.dig("revised", "from")
    assert response.parsed_body.dig("calibration", "suggestions").first["applied_at"].present?

    post "/activeagents/api/evaluations/#{@evaluation.id}/calibration/apply", params: { key: "resolves_request" }, as: :json
    assert_response :unprocessable_entity
  end

  test "an evaluation with no llm criterion is checked on the task and gains the suggested criterion" do
    evaluation = @agent.evaluations.create!(name: "Rules", judge_kind: "rules",
      criteria: [ { "key" => "response_present", "type" => "response_present", "config" => {} } ])
    rated_trace("Cancel order ABC-123", "Sorry, I cannot help with that.", { reviewer: "negative" })
    state = run_check(evaluation)

    key = ActiveAgent::Evals::Calibration::TASK_KEY
    assert_equal [ key ], state["suggestions"].map { |row| row["key"] }

    criterion = Calibration.apply!(evaluation, key)
    assert_equal({ "key" => key, "type" => "llm_judge" }, criterion.slice("key", "type"))
    assert_equal %w[response_present human_agreement], evaluation.reload.criteria.map { |row| row["key"] }
  end

  test "a sampled evaluation's judge is asked as its runs ask it, and one failing criterion fails the answer" do
    @evaluation.update!(criteria: @evaluation.criteria + [
      { "key" => "polite", "type" => "llm_judge", "config" => { "prompt" => "The answer is polite." } }
    ])
    rated_trace("Cancel order ABC-123", "Sorry, I cannot help with that.", { reviewer: "negative" })
    prompts = []
    judge = Class.new
    judge.define_singleton_method(:prompt) do |message:, instructions:|
      prompts << [ instructions, message ]
      JudgeReply.new({ score: message.include?("polite") ? 1.0 : 0.5 }.to_json, "judge-model")
    end

    token = Calibration.start!(@evaluation)["token"]
    service = Calibration.new(@evaluation)
    service.stub(:judge_class, judge) { service.call(token) }
    state = @evaluation.reload.config[Calibration::CONFIG_KEY]

    assert_equal [ ActionAgent::EvaluationRunnerService::SAMPLE_SCORE_INSTRUCTIONS ], prompts.map(&:first).uniq
    assert prompts.none? { |_instructions, message| message.include?("Cancel order ABC-123") }, "a sample run's judge never sees the user's message"
    assert_equal [ "every", 1.0 ], state.values_at("pass_rule", "agreement"), "a mean of 0.75 would have passed an answer the run fails"
  end

  test "a judge that cannot be reached fails the check, and its calls record no message bodies" do
    rated_trace("Where is order ABC-123?", "It shipped on Tuesday.", { end_user: "positive" })
    withheld = []
    judge = Class.new
    judge.define_singleton_method(:prompt) do |**|
      withheld << ActiveAgent::Telemetry.bodies_withheld?
      raise "401 bad key"
    end

    token = Calibration.start!(@evaluation)["token"]
    service = Calibration.new(@evaluation)
    assert_raises(RuntimeError) { service.stub(:judge_class, judge) { service.call(token) } }
    state = @evaluation.reload.config[Calibration::CONFIG_KEY]

    assert_equal [ "failed", "401 bad key" ], state.values_at("status", "error")
    assert_equal [ true ], withheld
    assert_not ActiveAgent::Telemetry.bodies_withheld?
  end

  test "a check cannot start without credentials for the judge" do
    ActionAgent::ProviderKey.delete_all

    error = ActiveAgent.stub(:configuration, {}) { assert_raises(Calibration::Refused) { Calibration.start!(@evaluation) } }

    assert_match(/provider credentials/, error.message)
  end

  test "a failed check records why and a job for a replaced check does nothing" do
    rated_trace("Cancel order ABC-123", "Sorry, I cannot help with that.", { reviewer: "negative" })
    token = Calibration.start!(@evaluation)["token"]

    assert_nil Calibration.call(@evaluation, "another-token")
    assert_equal "pending", @evaluation.reload.config.dig(Calibration::CONFIG_KEY, "status")

    service = Calibration.new(@evaluation)
    service.stub(:collect_examples, -> { raise "trace store unavailable" }) do
      assert_raises(RuntimeError) { service.call(token) }
    end
    state = @evaluation.reload.config[Calibration::CONFIG_KEY]
    assert_equal [ "failed", "trace store unavailable" ], state.values_at("status", "error")
  end
end
