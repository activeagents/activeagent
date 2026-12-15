# frozen_string_literal: true

require "test_helper"
require_relative "evals_test_support"

class EvalsDelegationProposalTest < ActiveSupport::TestCase
  include EvalsTestSupport

  DelegationProposal = ActiveAgent::Evals::DelegationProposal

  PARAMETERS = { type: "object", properties: { id: { type: "string", description: "The record's identifier" } }, required: [ "id" ] }.freeze

  TOOLS = [
    { name: "lookup_order", description: "Find an order by number", parameters: PARAMETERS },
    { name: "order_tracking", description: "Where a shipped order is now", parameters: PARAMETERS },
    { name: "cancel_order", description: "Cancel an order that has not shipped", parameters: PARAMETERS },
    { name: "find_invoice", description: "Find an invoice by number", parameters: PARAMETERS },
    { name: "refund_invoice", description: "Refund a paid invoice", parameters: PARAMETERS },
    { name: "search_help", description: "Search the help centre", parameters: PARAMETERS },
    { name: "export_audit_log", description: "Export the audit log", parameters: PARAMETERS }
  ].freeze

  def used(key, group, *tools, expected: [])
    built = Scenario.from_hash({ "key" => key, "prompt" => "Question #{key}", "expectations" => { "tools" => expected } },
                               group: group, group_name: group.to_s.capitalize.presence)
    Result.new(scenario: built, spec: gpt, replay: replay(tool_calls: tools.map { |name| { "name" => name } }),
               scores: {}, score: 1.0, status: "passed")
  end

  # Orders and billing each use their own tools, and both search the help centre.
  def results
    [
      used("o1", "orders", "lookup_order", "order_tracking", "search_help"),
      used("o2", "orders", "lookup_order", "cancel_order"),
      used("o3", "orders", "lookup_order", "lookup_order"),
      used("b1", "billing", "find_invoice", "refund_invoice", "search_help"),
      used("b2", "billing", "find_invoice"),
      used("b3", "billing", expected: [ "refund_invoice" ]),
      used("h1", "help", "search_help")
    ]
  end

  def propose(**options)
    DelegationProposal.new(tools: TOOLS, results: results, **options).call
  end

  def test_drafts_a_sub_agent_per_group_from_the_tools_that_group_uses
    proposal = propose

    assert_equal %w[orders billing], proposal.agents.map(&:name)
    orders, billing = proposal.agents
    assert_equal %w[lookup_order order_tracking cancel_order], orders.tools
    assert_equal %w[o1 o2 o3], orders.scenario_keys
    assert_equal "OrdersAgent", orders.class_name
    assert_equal "usage", orders.source
    assert_equal %w[find_invoice refund_invoice], billing.tools
    assert_equal %w[b1 b2 b3], billing.scenario_keys, "an expected tool the agent never called still places its scenario"
  end

  def test_a_tool_used_across_groups_and_one_never_used_stay_with_the_main_agent
    proposal = propose

    assert_equal %w[search_help export_audit_log], proposal.orchestrator_tools
    assert_equal %w[export_audit_log], proposal.unused_tools
    assert_equal 4, proposal.usage["lookup_order"]["calls"]
  end

  def test_estimates_what_the_split_takes_out_of_the_main_agents_context
    context = propose.context

    assert_operator context["orchestrator"], :<, context["before"]
    assert_equal context["before"] - context["orchestrator"], context["saved"]
    assert_operator context["saved_percent"], :>, 30
    assert_predicate propose, :worthwhile?
  end

  def test_the_main_agents_instructions_say_what_each_specialist_can_do
    text = propose.orchestrator_instructions

    assert_includes text, "You coordinate specialist agents."
    assert_includes text, "- `orders`: Handles Orders requests and returns what it found. It can use: lookup_order, order_tracking, cancel_order."
    assert_includes text, "Use your own tools (search_help, export_audit_log) for everything else."
  end

  def test_a_group_with_too_few_tools_of_its_own_is_not_split_out
    proposal = propose(min_tools: 3)

    assert_equal %w[orders], proposal.agents.map(&:name)
    assert_includes proposal.orchestrator_tools, "find_invoice"
  end

  def test_max_agents_keeps_the_sub_agents_that_save_the_most
    proposal = propose(max_agents: 1)

    assert_equal %w[orders], proposal.agents.map(&:name)
    assert_includes proposal.orchestrator_tools, "refund_invoice"
  end

  def test_nothing_is_proposed_without_evidence_or_a_judge
    proposal = DelegationProposal.new(tools: TOOLS).call

    assert_empty proposal.agents
    assert_not proposal.worthwhile?
    assert_empty proposal.unused_tools, "without a report nothing is known to be unused"
    assert_equal "", proposal.orchestrator_instructions
    assert_equal 0, proposal.context["saved"]
    assert_includes proposal.to_markdown, "No split is proposed"
  end

  def test_a_judge_names_and_describes_the_sub_agents
    prompts = []
    judge = fake_judge do |_instructions, prompt|
      prompts << prompt
      { agents: [
        { name: "Order Desk Agent", description: "Delegate anything about one order.", tools: %w[lookup_order order_tracking cancel_order],
          instructions: "You look orders up and cancel them." },
        { name: "billing", description: "Delegate invoices and refunds.", tools: %w[find_invoice refund_invoice], instructions: "You handle invoices." }
      ], rationale: "Orders and billing never share a tool." }.to_json
    end

    proposal = propose(judge: judge, instructions: "You are the support desk.")

    assert_equal %w[order_desk billing], proposal.agents.map(&:name)
    assert_equal "OrderDeskAgent", proposal.agents.first.class_name
    assert_equal "You look orders up and cancel them.", proposal.agents.first.instructions
    assert_equal "judge", proposal.agents.first.source
    assert_equal "Orders and billing never share a tool.", proposal.rationale
    assert_includes prompts.first, "You are the support desk."
    assert_includes prompts.first, "- lookup_order: Find an order by number [called 4 times, in: orders]"
    assert_includes prompts.first, "- export_audit_log: Export the audit log [never called]"
    assert_includes prompts.first, "- orders: lookup_order, order_tracking, cancel_order"
  end

  def test_a_judge_cannot_invent_a_tool_or_give_one_to_two_sub_agents
    judge = fake_judge do |_instructions, _prompt|
      { agents: [
        { name: "orders", description: "Orders.", tools: %w[lookup_order cancel_order delete_everything] },
        { name: "shipping", description: "Shipping.", tools: %w[lookup_order order_tracking] },
        { name: "billing", description: "Billing.", tools: %w[find_invoice refund_invoice] }
      ] }.to_json
    end

    proposal = propose(judge: judge)

    assert_equal %w[orders billing], proposal.agents.map(&:name)
    assert_equal %w[lookup_order cancel_order], proposal.agents.first.tools
    assert_includes proposal.orchestrator_tools, "order_tracking", "shipping was left with one tool and dropped"
  end

  def test_a_judge_that_answers_unusably_leaves_the_draft_and_one_that_declines_is_heard
    unusable = propose(judge: fake_judge { |_instructions, _prompt| "no idea" })
    declined = propose(judge: fake_judge { |_instructions, _prompt| '{"agents": [], "rationale": "Seven tools fit one agent."}' })

    assert_equal %w[orders billing], unusable.agents.map(&:name)
    assert_empty declined.agents
    assert_equal "Seven tools fit one agent.", declined.rationale
  end

  def test_a_judge_can_propose_from_a_plain_roster_without_a_report
    judge = fake_judge { |_instructions, _prompt| { agents: [ { name: "billing", description: "Billing.", tools: %w[find_invoice refund_invoice] } ] }.to_json }

    proposal = DelegationProposal.new(tools: TOOLS.to_h { |tool| [ tool[:name], tool[:description] ] }, judge: judge).call

    assert_equal %w[billing], proposal.agents.map(&:name)
    assert_empty proposal.agents.first.scenario_keys
  end

  def test_reads_tool_use_from_a_report_and_serializes
    proposal = DelegationProposal.new(tools: TOOLS, report: Report.new(results: results, models: [ gpt ])).call

    assert_equal %w[orders billing], proposal.to_h["agents"].map { |agent| agent["name"] }
    assert_equal true, proposal.to_h["worthwhile"]
    assert_includes proposal.to_markdown, "## OrdersAgent"
    assert_includes proposal.to_markdown, "- Never used in this evaluation: export_audit_log"
    assert_nothing_raised { JSON.generate(proposal.to_h) }
  end
end
