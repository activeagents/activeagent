# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsDiagnosisTest < ActiveSupport::TestCase
  include EvalsTestSupport

  ROSTER = %w[fetch_url find_tickets].freeze

  def diagnose(scenario:, replay:, scores: { "response_present" => 1.0 }, score: 1.0, available_tools: ROSTER)
    ActiveAgent::Evals::Diagnosis.call(
      scenario: scenario, replay: replay, scores: scores, score: score,
      available_tools: available_tools, threshold: 0.7
    )
  end

  def test_an_invented_answer_with_no_expected_tool_is_ungrounded
    result = diagnose(
      scenario: scenario("k2", "what tickets are on my plate?"),
      replay: replay(answer: "You have 3 open tickets: #412 Login bug (due Friday) and #388 Export timeout.", tool_calls: []),
      score: 1.0, available_tools: %w[list_tickets]
    )

    assert_equal "ungrounded_answer", result.fault
    assert_match(/3 open tickets|#412/, result.evidence["claim"])
    assert_match(/invented/, result.recommendation)
    assert_equal %w[list_tickets], result.evidence["tools_available"]
  end

  def test_a_generic_answer_without_specifics_is_not_ungrounded
    result = diagnose(
      scenario: scenario("k2", "what tickets are on my plate?"),
      replay: replay(answer: "I can look that up for you. Which of your three projects do you mean?", tool_calls: []),
      score: 1.0, available_tools: %w[list_tickets]
    )

    assert_nil result
  end

  def test_specifics_backed_by_a_tool_call_are_grounded
    result = diagnose(
      scenario: scenario("k2", "what tickets are on my plate?"),
      replay: replay(answer: "You have 3 open tickets: #412 and #388.", tool_calls: [ { "name" => "list_tickets" } ]),
      score: 1.0, available_tools: %w[list_tickets]
    )

    assert_nil result
  end

  def test_an_agent_with_no_tools_is_not_called_ungrounded
    result = diagnose(
      scenario: scenario("k2", "what tickets are on my plate?"),
      replay: replay(answer: "You have 3 open tickets: #412 and #388.", tool_calls: []),
      score: 1.0, available_tools: []
    )

    assert_nil result
  end

  def test_a_fabricated_answer_where_a_tool_was_expected_names_the_fabrication
    result = diagnose(
      scenario: scenario(tools: [ "find_tickets" ]),
      replay: replay(answer: "Alice changed it on 2026-09-01, in ticket #12.", tool_calls: []),
      score: 0.7
    )

    assert_equal "expected_tool_not_called", result.fault
    assert_equal true, result.evidence["ungrounded"]
    assert_match(/2026-09-01|#12/, result.evidence["claim"])
    assert_match(/invented/, result.recommendation)
    assert_match(/specifics no tool supplied/, result.summary)
  end

  def test_an_honest_gap_where_a_tool_was_expected_is_not_marked_invented
    result = diagnose(
      scenario: scenario(tools: [ "find_tickets" ]),
      replay: replay(answer: "I would need to check the change history to answer that.", tool_calls: []),
      score: 0.7
    )

    assert_equal "expected_tool_not_called", result.fault
    assert_nil result.evidence["ungrounded"]
    assert_no_match(/invented/, result.recommendation)
  end

  def test_a_passing_result_has_no_fault
    assert_nil diagnose(scenario: scenario, replay: replay)
  end

  def test_a_failed_run_is_a_run_error_with_credential_guidance
    result = diagnose(scenario: scenario, replay: Replay.failed("No credentials configured for provider 'anthropic'"), score: nil)

    assert_equal "run_error", result.fault
    assert_match(/credentials/, result.recommendation)
  end

  def test_an_empty_answer_is_a_run_error
    result = diagnose(scenario: scenario, replay: replay(answer: ""), score: 0.0)

    assert_equal "run_error", result.fault
    assert_equal "empty answer", result.evidence["error"]
  end

  def test_a_tool_that_errored_outranks_every_other_fault
    result = diagnose(
      scenario: scenario(contains: [ "Alice" ]),
      replay: replay(answer: "I could not look that up.",
                     tool_calls: [ { "name" => "find_tickets", "error" => true, "detail" => "timeout", "arguments" => { "status" => "open" } } ]),
      score: 0.2
    )

    assert_equal "tool_error", result.fault
    assert_equal [ "find_tickets" ], result.evidence["tools"]
    assert_match(/timeout/, result.recommendation)
  end

  def test_an_agent_that_says_it_cannot_do_the_task_is_a_missing_capability
    result = diagnose(
      scenario: scenario,
      replay: replay(answer: "I don't have access to change history for policies, so I can't tell who edited it."),
      score: 0.4
    )

    assert_equal "missing_capability", result.fault
    assert_match(/None of the available tools/, result.recommendation)
    assert_match(/don't have access/, result.evidence["refusal"])
  end

  def test_a_negative_result_is_not_a_missing_capability
    result = diagnose(
      scenario: scenario,
      replay: replay(answer: "I checked the tickets table and can't find any tickets without an assignee; all 40 have one.")
    )

    assert_nil result
  end

  def test_a_refusal_names_the_expected_tool_when_the_agent_lacks_it
    result = diagnose(scenario: scenario(tools: [ "record_history" ]), replay: replay(answer: "I'm unable to retrieve edit history."), score: 0.4)

    assert_equal "missing_capability", result.fault
    assert_match(/record_history/, result.recommendation)
  end

  def test_the_agent_name_appears_in_the_wording
    result = ActiveAgent::Evals::Diagnosis.call(
      scenario: scenario, replay: replay(answer: "I cannot access that."), scores: {}, score: 0.1,
      available_tools: [], threshold: 0.7, agent_name: "Assistant"
    )

    assert_match(/\AAssistant said/, result.summary)
    assert_match(/Assistant has no tools/, result.recommendation)
  end

  def test_an_expected_tool_that_exists_but_was_not_called_points_at_the_instructions
    result = diagnose(scenario: scenario(tools: [ "find_tickets" ]), replay: replay, score: 0.5)

    assert_equal "expected_tool_not_called", result.fault
    assert_match(/available but the agent answered without calling any tool/, result.recommendation)
  end

  def test_an_expected_tool_the_agent_does_not_have_points_at_enabling_it
    result = diagnose(scenario: scenario(tools: [ "record_history" ]), replay: replay, score: 0.5)

    assert_equal "expected_tool_not_called", result.fault
    assert_equal [ "record_history" ], result.evidence["unavailable"]
  end

  def test_forbidden_and_missing_content_are_reported_in_that_order
    forbidden = diagnose(scenario: scenario(not_contains: [ "Alice" ], contains: [ "Bob" ]), replay: replay, score: 0.5)
    missing = diagnose(scenario: scenario(contains: [ "Bob" ]), replay: replay, score: 0.5)

    assert_equal "forbidden_content", forbidden.fault
    assert_equal "missing_content", missing.fault
    assert_equal [ "Bob" ], missing.evidence["missing"]
  end

  def test_a_low_score_with_no_other_evidence_is_low_quality_and_names_the_weakest_criterion
    result = diagnose(scenario: scenario, replay: replay, scores: { "response_present" => 1.0, "helpfulness" => 0.2 }, score: 0.6)

    assert_equal "low_quality", result.fault
    assert_match(/weakest on helpfulness/, result.summary)
  end

  # --- forbidden tools and tool arguments ---------------------------------------

  def test_a_call_to_a_forbidden_tool_is_a_fault_even_with_a_good_answer
    result = diagnose(
      scenario: scenario("k_greet", "Hello!", not_tools: %w[find_tickets fetch_url]),
      replay: replay(answer: "Hello! How can I help?", tool_calls: [ { "name" => "find_tickets", "arguments" => {} } ])
    )

    assert_equal "forbidden_tool_called", result.fault
    assert_equal "The agent called find_tickets, which the scenario forbids.", result.summary
    assert_match(/passes only when find_tickets is not called/, result.recommendation)
    assert_equal({ "forbidden" => [ "find_tickets" ], "called" => [ "find_tickets" ] }, result.evidence)
  end

  def test_no_fault_when_the_forbidden_tool_was_left_alone
    task = scenario("k_greet", "Hello!", not_tools: [ "find_tickets" ])

    assert_nil diagnose(scenario: task, replay: replay(answer: "Hello! How can I help?"))
    assert_nil diagnose(scenario: task, replay: replay(answer: "Hello! How can I help?", tool_calls: [ { "name" => "fetch_url" } ]))
  end

  def test_a_forbidden_tool_that_errored_reads_as_the_tool_error
    result = diagnose(
      scenario: scenario("k_greet", "Hello!", not_tools: [ "find_tickets" ]),
      replay: replay(answer: "Hello!", tool_calls: [ { "name" => "find_tickets", "error" => true, "detail" => "timeout" } ])
    )

    assert_equal "tool_error", result.fault
  end

  def test_a_tool_called_with_other_arguments_is_a_mismatch
    result = diagnose(
      scenario: scenario("k_open", "Which tickets are open?", tools: [ "find_tickets" ], tool_arguments: { "find_tickets" => { "status" => "open" } }),
      replay: replay(answer: "There are none.", tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "closed" } } ])
    )

    assert_equal "tool_arguments_mismatch", result.fault
    assert_equal "The agent called find_tickets, but never with the arguments the scenario expects.", result.summary
    assert_includes result.recommendation, 'called with {"status":"open"}; it was called with {"status":"closed"}'
    assert_equal [ "find_tickets" ], result.evidence["tools"]
    assert_equal({ "find_tickets" => { "status" => "open" } }, result.evidence["expected"])
    assert_equal [ { "status" => "closed" } ], result.evidence["sent"]
    assert_not result.evidence.key?("not_called")
  end

  def test_no_mismatch_when_one_of_the_calls_carried_the_arguments
    result = diagnose(
      scenario: scenario("k_open", "Which tickets are open?", tool_arguments: { "find_tickets" => { "status" => "open" } }),
      replay: replay(answer: "Ticket 12 is open.", tool_calls: [
        { "name" => "find_tickets", "arguments" => { "status" => "closed" } }, { "name" => "find_tickets", "arguments" => { "status" => "open" } }
      ])
    )

    assert_nil result
  end

  def test_arguments_expected_of_a_tool_that_was_never_called
    result = diagnose(
      scenario: scenario("k_open", "Which tickets are open?", tool_arguments: { "find_tickets" => { "status" => "open" } }),
      replay: replay(answer: "Let me know which project you mean.", tool_calls: [ { "name" => "fetch_url" } ])
    )

    assert_equal "tool_arguments_mismatch", result.fault
    assert_equal "The agent never called find_tickets, so the arguments the scenario expects were not sent.", result.summary
    assert_equal [ "find_tickets" ], result.evidence["not_called"]
    assert_equal [], result.evidence["sent"]
  end

  def test_an_expected_tool_that_was_not_called_is_named_before_its_arguments
    result = diagnose(
      scenario: scenario("k_open", "Which tickets are open?", tools: [ "find_tickets" ], tool_arguments: { "find_tickets" => { "status" => "open" } }),
      replay: replay(answer: "Let me know which project you mean.", tool_calls: [])
    )

    assert_equal "expected_tool_not_called", result.fault
  end

  def test_a_forbidden_tool_is_named_before_a_refusal
    result = diagnose(
      scenario: scenario("k_greet", "Hello!", not_tools: [ "find_tickets" ]),
      replay: replay(answer: "I don't have access to that.", tool_calls: [ { "name" => "find_tickets" } ]),
      score: 0.2
    )

    assert_equal "forbidden_tool_called", result.fault
  end

  def test_mismatched_arguments_are_named_before_what_the_answer_says
    task = scenario("k_open", "Which tickets are open?", contains: [ "Bob" ], not_contains: [ "Alice" ],
                    tool_arguments: { "find_tickets" => { "status" => "open" } })
    ungrounded = diagnose(scenario: task, replay: replay(answer: "There are 5 open tickets, says Alice.", tool_calls: []))
    content = diagnose(scenario: task, replay: replay(answer: "Alice says none.", tool_calls: [ { "name" => "find_tickets", "arguments" => {} } ]))

    assert_equal "tool_arguments_mismatch", ungrounded.fault, "ahead of ungrounded_answer"
    assert_equal "tool_arguments_mismatch", content.fault, "ahead of forbidden_content and missing_content"
  end

  def test_a_mismatch_keeps_only_the_first_calls_as_evidence
    limit = ActiveAgent::Evals::Diagnosis::ARGUMENTS_EVIDENCE_LIMIT
    calls = Array.new(limit + 2) { |page| { "name" => "find_tickets", "arguments" => { "status" => "closed", "page" => page } } }
    result = diagnose(
      scenario: scenario("k_open", "Which tickets are open?", tool_arguments: { "find_tickets" => { "status" => "open" } }),
      replay: replay(answer: "There are none.", tool_calls: calls)
    )

    assert_equal 5, limit
    assert_equal (0...limit).to_a, result.evidence["sent"].map { |arguments| arguments["page"] }
  end

  def test_arguments_the_scores_say_were_met_are_not_checked_again
    task = scenario("k_open", "Which tickets are open?", tool_arguments: { "find_tickets" => { "status" => "open" } })
    wrong = replay(answer: "There are none.", tool_calls: [ { "name" => "find_tickets", "arguments" => { "status" => "closed" } } ])

    assert_nil diagnose(scenario: task, replay: wrong, scores: { "expected_tool_arguments" => 1.0 })
    assert_equal "tool_arguments_mismatch", diagnose(scenario: task, replay: wrong, scores: { "expected_tool_arguments" => 0.0 }).fault
  end

  def test_the_new_faults_are_part_of_the_taxonomy
    assert_includes ActiveAgent::Evals::Diagnosis::FAULTS, "forbidden_tool_called"
    assert_includes ActiveAgent::Evals::Diagnosis::FAULTS, "tool_arguments_mismatch"
  end

  def test_a_mismatch_of_type_only_says_so
    expects = scenario("k_order", "Where is order 5?", tools: [ "lookup_order" ], tool_arguments: { "lookup_order" => { "id" => 5, "express" => true } })
    typed = diagnose(scenario: expects,
                     replay: replay(answer: "On its way.", tool_calls: [ { "name" => "lookup_order", "arguments" => { "id" => "5", "express" => "true" } } ]))

    assert_equal "tool_arguments_mismatch", typed.fault
    assert_includes typed.recommendation, "A call differed only in type"
    assert_equal true, typed.evidence["type_only"]

    other = diagnose(scenario: expects,
                     replay: replay(answer: "On its way.", tool_calls: [ { "name" => "lookup_order", "arguments" => { "id" => "6", "express" => true } } ]))
    assert_equal "tool_arguments_mismatch", other.fault
    assert_not_includes other.recommendation, "differed only in type"
    assert_not other.evidence.key?("type_only")
  end
end
