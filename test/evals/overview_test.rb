# frozen_string_literal: true

require "test_helper"

# The words of a run's Overview are written twice: ActiveAgent::Evals::Overview
# for the HTML and Markdown reports, and
# actionagent/frontend/utils/runOverview.mjs for the dashboard's run page.
# Both are held to one fixture, so a report a stakeholder downloads reads
# like the page the team sees.
class EvalsOverviewTest < ActiveSupport::TestCase
  Overview = ActiveAgent::Evals::Overview
  FIXTURE = File.expand_path("../../actionagent/frontend/test/fixtures/run-overview-words.json", __dir__)

  def setup
    skip "#{FIXTURE} is not in this checkout" unless File.exist?(FIXTURE)
    @words = JSON.parse(File.read(FIXTURE))
  end

  def test_headlines_match_the_dashboard
    @words["headlines"].each do |entry|
      actual = Overview.headline(status: entry["status"], bars: entry["bars"], totals: entry["totals"] || {},
                                 settled: entry["settled"].to_i, expected: entry["expected"].to_i)
      assert_equal entry["text"], actual
    end
  end

  def test_paragraphs_match_the_dashboard
    @words["ledes"].each do |entry|
      actual = Overview.lede(
        status: entry["status"], run_number: entry["runNumber"], agent_name: entry["agentName"],
        scenario_count: entry["scenarioCount"], model_count: entry["modelCount"], judged_by: entry["judgedBy"],
        duration: entry["duration"], cost: entry["cost"], delta: entry["delta"], sandbox: entry["sandbox"]
      )
      assert_equal entry["text"], actual
    end
  end

  def test_what_a_pass_needs_matches_the_dashboard
    @words["needs"].each do |entry|
      options = entry["threshold"] ? { threshold: entry["threshold"] } : {}
      assert_equal entry["text"], Overview.pass_needs_text(entry["expectations"], **options)
    end
  end

  def test_verdicts_match_the_dashboard
    @words["pills"].each do |entry|
      expected = entry.slice("tone", "text", "title")
      assert_equal expected, Overview.verdict_pill(entry["result"], running: entry["running"] == true), entry.inspect
    end
  end

  def test_findings_match_the_dashboard
    findings = @words["findings"]
    found = Overview.findings(findings["fix_items"], findings["results"], findings["columns"])

    assert_equal findings["expected"], found.map { |finding| finding.slice("title", "happened", "fix", "scope", "tone") }
  end

  def test_pass_needs_marks_what_a_view_sets_in_mono
    assert_equal [ { "text" => "A call to " }, { "code" => "a" }, { "text" => " or " }, { "code" => "b" } ],
                 Overview.pass_needs({ "tools" => %w[a b] })
  end
end
