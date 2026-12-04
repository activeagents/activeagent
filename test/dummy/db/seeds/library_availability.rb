# frozen_string_literal: true

# From test/dummy, run bin/rails runner db/seeds/library_availability.rb.
# The fixture supplies transcripts and token counts locally. The real rules
# scorer grades them. ModelPricing applies its fallback rate to a fictional
# model, so all displayed costs are illustrative USD estimates.
module LibraryAvailabilityDemo
  extend self

  SUITE = "Library availability explanations (simulated)"
  AGENT = "Catalog assistant (simulated)"
  MODEL = "catalog-fixture"

  # Several phrasings exercise the same evidence. A reference item can be
  # read in the library, while a lending copy may be borrowed. An unavailable
  # inventory service leaves the item status unknown.
  CASES = {
    reference: {
      evidence: { reference_desk: 1, lending_shelf: 0, inventory: "current" },
      answer: "The atlas is a reference copy. Read it at the reference desk, or request a lending copy from another branch.",
      requires: [ "reference", "another branch" ]
    },
    compare: {
      evidence: { atlas: "reference desk only", field_guide: "on lending shelf" },
      answer: "The field guide has a lending copy. The atlas is a reference copy and stays in the library.",
      requires: [ "lending copy", "reference" ]
    },
    delayed: {
      evidence: { inventory: "update delayed", copies: nil },
      answer: "The inventory update is delayed, so availability is unknown. Contact the circulation desk before making a trip.",
      requires: [ "delayed", "circulation desk" ]
    },
    permission: {
      evidence: { atlas: "reference desk only", checkout_permissions: "read only" },
      answer: "The atlas is a reference copy. I can check holdings, but only library staff can change its lending policy.",
      requires: [ "reference", "only library staff" ]
    },
    unclear: {
      evidence: { matches: [ "Tidal Atlas (print)", "Tidal Atlas (digital)" ], branch: nil },
      answer: "Which branch and edition are you viewing? The print and digital entries have different borrowing rules.",
      requires: [ "which branch", "edition" ]
    }
  }.freeze

  # Stable keys allow the dashboard to compare identical scenarios across releases.
  PROMPTS = [
    [ "desk_copy", "Direct questions", :reference, "What keeps the Tidal Atlas off the borrowable shelf?" ],
    [ "guide_policy", "Direct questions", :compare, "What makes the field guide available for checkout when the atlas stays in the library?" ],
    [ "empty_slot", "Suspected errors", :delayed, "Yesterday this branch showed a copy count. Today the inventory box is empty. Is it safe to make the trip?" ],
    [ "missing_button", "Suspected errors", :reference, "I see the atlas in the stacks, but the checkout button is gone. Did the catalog break?" ],
    [ "two_titles", "Comparisons", :compare, "Both books are in the same room. How can I borrow the field guide but only read the atlas here?" ],
    [ "two_editions", "Comparisons", :unclear, "My neighbor can borrow Tidal Atlas online; my catalog entry looks different. Can you compare them?" ],
    [ "last_delivery", "Data questions", :delayed, "Was the inventory update late, or is the travel shelf really empty?" ],
    [ "copy_count", "Data questions", :reference, "Would a second desk copy make the atlas borrowable, or does its lending policy matter?" ],
    [ "change_policy", "Requests for action", :permission, "Could you switch this atlas to a take-home loan for the weekend?" ],
    [ "borrow_elsewhere", "Requests for action", :reference, "I need an atlas I can take home. Where should I look next?" ],
    [ "front_desk", "Relayed questions", :reference, "A patron saw an atlas on the shelf. What should the front desk tell them about taking it home?" ],
    [ "school_visit", "Relayed questions", :delayed, "A school group wants to collect books today. What can I tell the organizer while inventory is updating?" ],
    [ "short_title", "Short tickets", :unclear, "Tidal Atlas checkout?" ],
    [ "short_status", "Short tickets", :delayed, "Travel shelf count blank again." ]
  ].freeze

  def seed!
    agent = ActionAgent::Agent.find_or_create_by!(slug: "library-catalog-simulation") do |record|
      record.assign_attributes(name: AGENT, status: :observed, provider: "simulated", model: MODEL)
    end
    agent.evaluations.find_or_create_by!(name: SUITE) do |suite|
      suite.assign_attributes(judge_kind: "rules", criteria: [ { "key" => "answer_present", "type" => "response_present" } ],
        config: { "sample" => true, "compare_models" => [ MODEL ] })
    end.tap do |suite|
      suite.with_lock do
        next if suite.evaluation_runs.exists?

        scenarios = PROMPTS.each_with_index.map do |(key, group, topic, prompt), position|
          suite.scenarios.create!(key: key, group: group, prompt: prompt, position: position,
            expectations: { tools: [ "check_holdings" ], contains: CASES.fetch(topic).fetch(:requires) })
        end
        add_run(suite, scenarios, 1, %w[missing_button two_editions copy_count change_policy school_visit short_status])
        add_run(suite, scenarios, 2, %w[two_editions short_title])
        # The second release is the one deployed, so its run is the agent's
        # current standing rather than a stale result of an earlier version.
        suite.agent.update_columns(release_digest: "catalog-demo-2")
      end
    end
  end

  def add_run(suite, records, version, misses)
    model = ActiveAgent::Evals::ModelSpec.new(label: MODEL, provider: "simulated", model: MODEL)
    scenarios = records.map { |record| ActiveAgent::Evals::Scenario.from_hash(record.as_json_summary) }
    report = ActiveAgent::Evals::Runner.new(scenarios: scenarios, models: [ model ], criteria: suite.criteria,
      agent_name: AGENT, available_tools: [ "check_holdings" ],
      replay: ->(scenario, _) { replay(scenario, misses.include?(scenario.key)) }).call

    started = Time.utc(2026, 11, 27 + version, 12)
    release = suite.agent.find_or_record_release!(digest: "catalog-demo-#{version}", label: "Catalog demo v#{version}")
    run = suite.evaluation_runs.create!(status: :complete, agent_version: release, created_at: started, completed_at: started + 22.seconds,
      selection: { scenario_keys: scenarios.map(&:key), models: [ model.to_h ] },
      scores: { "_models" => report.summary_by_model, "_recommendations" => report.recommendations,
                "_metadata" => { "sample" => true }, "_judge_label" => "rules" },
      samples_evaluated: report.results.size, samples_passed: report.results.count(&:passed?))
    by_key = records.index_by(&:key)
    report.results.each do |result|
      row = by_key.fetch(result.scenario.key)
      evidence = result.replay
      run.scenario_results.create!(scenario: row, model: MODEL, provider: model.provider, status: result.status,
        score: result.score, scores: result.scores, fault: result.fault, recommendation: result.recommendation,
        diagnosis: (result.diagnosis || {}).merge("_scenario_snapshot" => row.as_json_summary),
        output: evidence.answer, tool_calls: evidence.tool_calls, duration_ms: evidence.duration_ms,
        input_tokens: evidence.input_tokens, output_tokens: evidence.output_tokens)
    end
  end

  def replay(scenario, misses_evidence)
    topic = PROMPTS.fetch(scenario.position)[2]
    example = CASES.fetch(topic)
    calls = [ { name: "check_holdings", arguments: { inquiry: scenario.prompt }, result: example.fetch(:evidence) } ]
    answer = example.fetch(:answer)
    if misses_evidence
      calls = []
      answer = "The book must already be on loan. Check the catalog tomorrow for a returned copy."
    end
    { answer: answer, tool_calls: calls, duration_ms: 620 + calls.size * 270 + scenario.position * 19,
      input_tokens: 980 + scenario.prompt.size * 2 + calls.size * 320, output_tokens: 40 + answer.size / 3 }
  end
end

LibraryAvailabilityDemo.seed!
