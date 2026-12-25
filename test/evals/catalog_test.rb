# frozen_string_literal: true

require "test_helper"
require "active_agent/evals"

class ActiveAgentEvalsCatalogTest < ActiveSupport::TestCase
  FIXTURES = File.expand_path("fixtures", __dir__)

  def catalog
    @catalog ||= ActiveAgent::Evals::Catalog.load(File.join(FIXTURES, "support_catalog.yml"))
  end

  test "loads products, sets and scenarios from a catalog document" do
    assert_equal "support_desk", catalog.key
    assert_equal "Support Desk", catalog.name
    assert_equal({ "owner_team" => "support" }, catalog.metadata)
    assert_equal %w[triage billing], catalog.products.map(&:key)

    triage = catalog.product(:triage)
    assert_equal "TriageAgent", triage.agent
    assert_equal({ "repository" => "example/support" }, triage.metadata)
    assert_equal %w[smoke production], triage.sets.map(&:key)
    assert_equal %w[shared terse], triage.criteria.keys
    assert_equal [ { "key" => "short", "type" => "min_length", "config" => { "chars" => 20 } } ], triage.criteria["terse"]
    assert_equal({}, catalog.product(:billing).criteria)
    assert_equal({ "kind" => "rules" }, catalog.set(:triage, :smoke).judge)
    assert_equal %w[response_present no_apology], catalog.set(:triage, :smoke).criteria.map { |criterion| criterion["key"] }
    assert_equal 4, catalog.scenario_count
  end

  test "scenarios carry their set as group, with tags and params kept" do
    refund = catalog.scenarios(product: :triage, keys: [ "refund_request" ]).sole

    assert_equal "smoke", refund.group
    assert_equal "Smoke", refund.group_name
    assert_equal [ "lookup_order" ], refund.expected_tools
    assert_equal [ "refund" ], refund.expected_patterns
    assert_equal [ "billing" ], refund.tags
    assert_equal({ "locale" => "en" }, refund.params)
    assert_equal({ "tools" => [ "lookup_order" ], "contains" => [ "refund" ] }, refund.expectations)
  end

  test "narrows by product, set and production_only" do
    assert_equal %w[refund_request angry_customer open_tickets], catalog.scenarios(product: :triage).map(&:key)
    assert_equal %w[refund_request angry_customer], catalog.scenarios(product: :triage, include_production_only: false).map(&:key)
    assert_equal %w[open_tickets], catalog.scenarios(set: :production).map(&:key)
    assert_equal %w[invoice_copy], catalog.scenarios(product: :billing).map(&:key)
  end

  test "strict keys must each name a scenario somewhere in the catalog" do
    assert_equal %w[refund_request invoice_copy], catalog.scenarios(keys: "invoice_copy, refund_request", strict: true).map(&:key)
    assert_equal catalog.all_scenarios.map(&:key), catalog.scenarios(strict: true).map(&:key), "blank keys select everything"
    assert_equal [], catalog.scenarios(product: :triage, keys: [ :invoice_copy ], strict: true)
    assert_equal [], catalog.scenarios(keys: [ "nope" ])

    error = assert_raises(ActiveAgent::Evals::Suite::NotFound) { catalog.scenarios(keys: %w[refund_request nope], strict: true) }
    assert_equal "no scenario nope in support_desk", error.message
  end

  test "a product's sets read as a suite of groups" do
    suite = catalog.suite_for(:triage)
    assert_equal "support_desk/triage", suite.name
    assert_equal %w[smoke production], suite.group_keys
    assert_equal 3, suite.all_scenarios.size

    one_set = catalog.suite_for(:triage, :smoke)
    assert_equal "support_desk/triage/smoke", one_set.name
    assert_equal %w[refund_request angry_customer], one_set.all_scenarios.map(&:key)
  end

  test "a product's criteria lists reach the suite it reads as" do
    suite = catalog.suite_for(:triage)

    assert_equal %w[shared terse], suite.criteria_names
    assert_equal catalog.product(:triage).criteria["shared"], suite.criteria(:shared)
    assert_equal %w[cites_order short], suite.criteria("shared", "terse").map { |criterion| criterion["key"] }
    assert_equal [], catalog.suite_for(:billing).criteria
  end

  test "a suite document's criteria land on its product, a bare list as the default list" do
    shared = [ { "key" => "cites_order", "type" => "contains", "config" => { "pattern" => "ABC-" } } ]
    named = ActiveAgent::Evals::Catalog.new([ { "suite" => "support_tasks", "criteria" => { "shared" => shared }, "groups" => [] } ])
    bare = ActiveAgent::Evals::Catalog.new([ { "suite" => "support_tasks", "criteria" => shared, "groups" => [] } ])
    layered = ActiveAgent::Evals::Catalog.new([
      { "suite" => "support_tasks", "criteria" => { "shared" => shared }, "groups" => [] },
      { "products" => [ { "key" => "support_tasks", "criteria" => shared } ] }
    ])

    assert_equal({ "shared" => shared }, named.product(:support_tasks).criteria)
    assert_equal({ "default" => shared }, bare.product(:support_tasks).criteria)
    assert_equal({ "shared" => shared, "default" => shared }, layered.product(:support_tasks).criteria)
    assert_equal({}, named.product(:support_tasks).metadata)
  end

  test "a suite document is a catalog of one product whose sets are its groups" do
    suite_catalog = ActiveAgent::Evals::Catalog.load(File.join(FIXTURES, "support_suite.yml"))
    suite = ActiveAgent::Evals::Suite.load(File.join(FIXTURES, "support_suite.yml"))

    assert_equal 1, suite_catalog.products.size
    assert_equal suite.name, suite_catalog.key
    assert_equal suite.group_keys, suite_catalog.products.first.sets.map(&:key)
    assert_equal suite.all_scenarios.map(&:key), suite_catalog.scenarios.map(&:key)
  end

  test "later documents layer over earlier ones by key" do
    layered = ActiveAgent::Evals::Catalog.new([
      YAML.safe_load_file(File.join(FIXTURES, "support_catalog.yml")),
      { "products" => [ { "key" => "triage", "agent" => "TriageAgentV2", "sets" => [
        { "key" => "smoke", "scenarios" => [
          { "key" => "refund_request", "prompt" => "A customer asks for a refund on order 2042." },
          { "key" => "late_delivery", "prompt" => "My parcel is a week late." }
        ] },
        { "key" => "regressions", "name" => "Regressions", "scenarios" => [ { "key" => "r1", "prompt" => "Reopen ticket 9." } ] }
      ] } ] }
    ])

    assert_equal "TriageAgentV2", layered.product(:triage).agent
    assert_equal %w[smoke production regressions], layered.product(:triage).sets.map(&:key)
    assert_equal %w[refund_request angry_customer late_delivery], layered.set(:triage, :smoke).scenarios.map(&:key)
    assert_equal "A customer asks for a refund on order 2042.", layered.scenarios(keys: [ "refund_request" ]).sole.prompt
    assert_equal "Billing agent", layered.product(:billing).name
  end

  test "a product's criteria lists layer by name and key, apart from its metadata" do
    layered = ActiveAgent::Evals::Catalog.new([
      YAML.safe_load_file(File.join(FIXTURES, "support_catalog.yml")),
      { "products" => [ { "key" => "triage", "criteria" => {
        "shared" => [ { "key" => "cites_order", "type" => "contains", "config" => { "pattern" => "ORD-" } } ],
        "terse" => [ { "key" => "no_filler", "type" => "not_contains", "config" => { "pattern" => "as an AI" } } ],
        "agents_team" => [ { "key" => "names_tool", "type" => "contains", "config" => { "pattern" => "lookup_order" } } ]
      } } ] }
    ])
    criteria = layered.product(:triage).criteria

    assert_equal %w[shared terse agents_team], criteria.keys
    assert_equal [ { "key" => "cites_order", "type" => "contains", "config" => { "pattern" => "ORD-" } } ], criteria["shared"]
    assert_equal %w[short no_filler], criteria["terse"].map { |criterion| criterion["key"] }
    assert_equal({ "repository" => "example/support" }, layered.product(:triage).metadata)
  end

  test "a set's criteria layer by key across documents, a criterion without a key appended once" do
    base = YAML.safe_load_file(File.join(FIXTURES, "support_catalog.yml"))
    overlay = { "products" => [ { "key" => "triage", "sets" => [ { "key" => "smoke", "criteria" => [
      { "key" => "no_apology", "type" => "not_contains", "config" => { "pattern" => "sorry" } },
      { "key" => "short", "type" => "min_length", "config" => { "chars" => 40 } },
      { "type" => "response_present" }
    ] } ] } ] }
    layered = ActiveAgent::Evals::Catalog.new([ base, overlay ])
    restated = ActiveAgent::Evals::Catalog.new([ base, overlay, overlay ])
    criteria = layered.set(:triage, :smoke).criteria

    assert_equal [ "response_present", "no_apology", "short", nil ], criteria.map { |criterion| criterion["key"] }
    assert_equal({ "pattern" => "sorry" }, criteria[1]["config"])
    assert_equal({ "type" => "response_present" }, criteria.last)
    assert_equal criteria, restated.set(:triage, :smoke).criteria
    assert_equal({}, layered.set(:triage, :smoke).metadata)
    assert_equal [], ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ key: p, sets: [{ key: s, criteria: {} }] }]").set(:p, :s).criteria
  end

  test "writes a canonical document that reads back the same, with a stable digest" do
    yaml = catalog.to_yaml
    reparsed = ActiveAgent::Evals::Catalog.parse(yaml)

    assert_equal catalog.to_h, reparsed.to_h
    assert_equal catalog.digest, reparsed.digest
    assert_equal catalog.digest, ActiveAgent::Evals::Catalog.parse(reparsed.to_yaml).digest
    assert_includes yaml, "catalog: support_desk"
    assert_includes yaml, "production_only: true"
    assert_not_includes yaml, "production_only: false"
    assert_equal({ "repository" => "example/support" }, reparsed.product(:triage).metadata)
    assert_equal catalog.product(:triage).criteria, reparsed.product(:triage).criteria
    assert_equal catalog.set(:triage, :smoke).criteria, reparsed.set(:triage, :smoke).criteria

    plain = ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ key: p }]")
    assert_not_includes plain.to_yaml, "criteria"
    assert_equal plain.digest, ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ key: p, criteria: [] }]").digest
    assert_equal plain.digest, ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ key: p, criteria: {} }]").digest
  end

  # The fixture layered twice, then under any `overlays`: the first overlay
  # declares bars on the triage product and its smoke set, the second
  # lowers one key at each level.
  def gated_catalog(*overlays)
    ActiveAgent::Evals::Catalog.new([
      YAML.safe_load_file(File.join(FIXTURES, "support_catalog.yml")),
      { "products" => [ { "key" => "triage", "pass" => { "threshold" => 0.8, "min_pass_rate" => 0.9 },
                          "sets" => [ { "key" => "smoke", "pass" => { "gated" => false } } ] } ] },
      { "products" => [ { "key" => "triage", "pass" => { "min_pass_rate" => 0.5 },
                          "sets" => [ { "key" => "smoke", "pass" => { "min_pass_rate" => 0.75 } } ] } ] },
      *overlays
    ])
  end

  test "a product's and a set's pass block layer key by key and stay out of the metadata" do
    triage = gated_catalog.product(:triage)

    assert_equal({ "threshold" => 0.8, "min_pass_rate" => 0.5 }, triage.pass)
    assert_equal({ "gated" => false, "min_pass_rate" => 0.75 }, triage.set(:smoke).pass)
    assert_equal({}, triage.set(:production).pass)
    assert_equal({}, gated_catalog.product(:billing).pass)
    assert_equal({ "repository" => "example/support" }, triage.metadata)
    assert_equal({}, triage.set(:smoke).metadata)
    assert_equal({}, catalog.product(:triage).pass, "a product without a pass block has an empty one")
  end

  test "a suite document's pass block lands on the product it becomes" do
    suite_catalog = ActiveAgent::Evals::Catalog.parse(<<~YAML)
      suite: support_tasks
      pass: { min_pass_rate: 0.8 }
      groups:
        - key: orders
          pass: { gated: false }
          scenarios:
            - key: order_lookup
              prompt: Where is order ABC-123?
    YAML
    product = suite_catalog.product(:support_tasks)

    assert_equal({ "min_pass_rate" => 0.8 }, product.pass)
    assert_equal({ "gated" => false }, product.set(:orders).pass)
    assert_equal({}, suite_catalog.metadata)
  end

  test "pass blocks round-trip through the canonical document with the digest unchanged" do
    yaml = gated_catalog.to_yaml
    reparsed = ActiveAgent::Evals::Catalog.parse(yaml)

    assert_includes yaml, "pass:"
    assert_includes yaml, "min_pass_rate: 0.75"
    assert_equal gated_catalog.to_h, reparsed.to_h
    assert_equal gated_catalog.digest, reparsed.digest
    assert_equal({ "threshold" => 0.8, "min_pass_rate" => 0.5 }, reparsed.product(:triage).pass)
    assert_equal({ "gated" => false, "min_pass_rate" => 0.75 }, reparsed.set(:triage, :smoke).pass)
    assert_not_includes catalog.to_yaml, "pass:", "a catalog without bars writes none"
    assert_equal catalog.digest, ActiveAgent::Evals::Catalog.parse(catalog.to_yaml).digest
  end

  test "a product's suite and its pass thresholds carry the catalog's bars" do
    suite = gated_catalog.suite_for(:triage)
    thresholds = suite.pass_thresholds

    assert_equal 0.8, thresholds.threshold
    assert_equal 0.5, thresholds.min_pass_rate
    assert_equal 0.75, thresholds.min_pass_rate("smoke")
    assert_not thresholds.gated?("smoke")
    assert_equal 0.5, thresholds.min_pass_rate("production")
    assert thresholds.gated?("production")
    assert_equal({ "gated" => false, "min_pass_rate" => 0.75 }, suite.groups.first["pass"])
    assert_equal thresholds, gated_catalog.pass_thresholds(:triage)
    assert_equal ActiveAgent::Evals::PassThresholds.default, catalog.pass_thresholds(:billing)

    both = gated_catalog({ "products" => [ { "key" => "triage", "sets" => [ { "key" => "production", "pass" => { "min_pass_rate" => 0.9 } } ] } ] })
    assert_equal %w[smoke production], both.pass_thresholds(:triage).to_h["groups"].keys
    assert_equal %w[smoke], both.pass_thresholds("triage", "smoke").to_h["groups"].keys, "narrowed to one set, the other sets' bars are left out"
    assert_equal 0.5, both.pass_thresholds("triage", "smoke").min_pass_rate, "the product's bars still apply"
  end

  test "a product's criteria and pass block round-trip side by side and both reach its suite" do
    document = YAML.safe_load(<<~YAML)
      catalog: support_desk
      products:
        - key: triage
          agent: TriageAgent
          criteria:
            shared:
              - key: cites_order
                type: contains
                config: { pattern: "ABC-" }
          pass: { threshold: 0.8, min_pass_rate: 0.9 }
          sets:
            - key: smoke
              criteria:
                - key: response_present
                  type: response_present
              pass: { gated: false }
              scenarios:
                - key: refund_request
                  prompt: A customer asks for a refund on order 1042.
    YAML
    both = ActiveAgent::Evals::Catalog.new([ document ])
    yaml = both.to_yaml
    reparsed = ActiveAgent::Evals::Catalog.parse(yaml)

    assert_equal %w[key name agent criteria pass sets], YAML.safe_load(yaml)["products"].first.keys
    assert_equal both.to_h, reparsed.to_h
    assert_equal both.digest, reparsed.digest
    assert_equal({ "threshold" => 0.8, "min_pass_rate" => 0.9 }, reparsed.product(:triage).pass)
    assert_equal [ "cites_order" ], reparsed.product(:triage).criteria["shared"].map { |criterion| criterion["key"] }
    assert_equal({}, reparsed.product(:triage).metadata)

    suite = reparsed.suite_for(:triage)
    assert_equal [ "shared" ], suite.criteria_names
    assert_equal [ "cites_order" ], suite.criteria(:shared).map { |criterion| criterion["key"] }
    assert_equal 0.8, suite.pass_thresholds.threshold
    assert_equal 0.9, suite.pass_thresholds.min_pass_rate
    assert_not suite.pass_thresholds.gated?("smoke")
    assert_equal [ "response_present" ], suite.groups.first["criteria"].map { |criterion| criterion["key"] }
    assert_equal suite.criteria, reparsed.suite_for(:triage, :smoke).criteria, "one set's suite keeps the product's lists"

    layered = ActiveAgent::Evals::Catalog.new([
      document,
      { "products" => [ { "key" => "triage", "pass" => { "min_pass_rate" => 0.5 } } ] },
      { "products" => [ { "key" => "triage", "criteria" => { "terse" => [ { "key" => "short", "type" => "min_length", "config" => { "chars" => 20 } } ] } } ] }
    ])
    assert_equal({ "threshold" => 0.8, "min_pass_rate" => 0.5 }, layered.product(:triage).pass, "a criteria-only document leaves the bars alone")
    assert_equal %w[shared terse], layered.product(:triage).criteria.keys, "a pass-only document leaves the lists alone"

    from_suite = ActiveAgent::Evals::Catalog.parse("suite: support_tasks\ncriteria: [{ key: short, type: min_length }]\npass: { min_pass_rate: 0.8 }\ngroups: []")
    assert_equal [ "default" ], from_suite.product(:support_tasks).criteria.keys
    assert_equal({ "min_pass_rate" => 0.8 }, from_suite.product(:support_tasks).pass)
    assert_equal({}, from_suite.product(:support_tasks).metadata)
  end

  test "refuses a pass block the suite would refuse, naming the product or set it sits on" do
    error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) do
      ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ key: triage, pass: { retries: 2 } }]")
    end
    assert_equal 'unknown key "retries" in "pass" of product "triage"; expected one of threshold, min_pass_rate', error.message

    error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) do
      ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ key: triage, sets: [{ key: smoke, pass: { min_pass_rate: 2 } }] }]")
    end
    assert_equal '"min_pass_rate" in "pass" of set "smoke" of product "triage" must be a number from 0 to 1, got 2', error.message,
                 "a set is named the same way whatever is wrong with its block"

    error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) { ActiveAgent::Evals::Catalog.parse("suite: s\npass: 0.8\ngroups: []") }
    assert_equal '"pass" of product "s" must be a mapping, got 0.8', error.message

    error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) do
      ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ key: triage, sets: [{ key: smoke, pass: [1] }] }]")
    end
    assert_equal '"pass" of set "smoke" of product "triage" must be a mapping, got [1]', error.message

    error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) do
      ActiveAgent::Evals::Catalog.new([ { "catalog" => "x", "products" => [ { "key" => "triage", "pass" => { "threshold" => 0.5 } } ] },
                                       { "products" => [ { "key" => "triage", "pass" => 0.8 } ] } ])
    end
    assert_equal '"pass" of product "triage" must be a mapping, got 0.8', error.message, "a layered document is held to the same check"
  end

  test "refuses documents that are not a catalog, and entries without keys or prompts" do
    assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) { ActiveAgent::Evals::Catalog.parse("- just\n- a list\n") }
    assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) { ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ name: no key }]") }
    assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) do
      ActiveAgent::Evals::Catalog.parse("catalog: x\nproducts: [{ key: p, sets: [{ key: s, scenarios: [{ key: k }] }] }]")
    end
    assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) { ActiveAgent::Evals::Catalog.parse("products: [{ key: p }]") }
    assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) { ActiveAgent::Evals::Catalog.parse("catalog: [\n") }
    assert_raises(ActiveAgent::Evals::Catalog::NotFound) { catalog.product(:nope) }
    assert_raises(ActiveAgent::Evals::Catalog::NotFound) { catalog.set(:triage, :nope) }
    assert_raises(ActiveAgent::Evals::Catalog::NotFound) { ActiveAgent::Evals::Catalog.load(File.join(FIXTURES, "missing.yml")) }
  end

  # The document is read with YAML.safe_load, which refuses a tag naming a
  # Ruby class and an alias to an anchor the document never defines with
  # errors of its own, apart from Psych::SyntaxError.
  test "refuses YAML that safe loading will not read, as an invalid document" do
    {
      "--- !ruby/object:Object {}\n" => /Tried to load unspecified class: Object/,
      "catalog: x\nproducts: [{ key: p, at: !ruby/object:OpenStruct { a: 1 } }]\n" => /unspecified class: OpenStruct/,
      "catalog: x\nproducts: *undefined\n" => /undefined/
    }.each do |document, reason|
      error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument, document) { ActiveAgent::Evals::Catalog.parse(document) }
      assert_match(/\Athe catalog is not valid YAML: /, error.message)
      assert_match reason, error.message
    end
  end

  test "keeps reading the symbols and aliases a catalog may use" do
    catalog = ActiveAgent::Evals::Catalog.parse(<<~YAML)
      catalog: x
      products:
        - key: p
          judge: :rules
          sets:
            - key: s
              scenarios:
                - &first { key: a, prompt: Which tickets are open? }
                - *first
    YAML

    assert_equal [ "a" ], catalog.scenarios.map(&:key).uniq
  end

  test "refuses malformed criteria, naming the product or set and the list" do
    refused = {
      "catalog: x\nproducts: [{ key: p, criteria: oops }]" => /criteria of product "p" are not a list or a mapping of lists/,
      "catalog: x\nproducts: [{ key: p, criteria: [response_present] }]" => /criterion in list "default" of product "p" is not a mapping/,
      "catalog: x\nproducts: [{ key: p, criteria: { shared: [{ type: contains }] } }]" => /criterion in list "shared" of product "p" has no key/,
      "catalog: x\nproducts: [{ key: p, criteria: { shared: { key: a } } }]" => /criteria list "shared" of product "p" is not a list/,
      "catalog: x\nproducts: [{ key: p, criteria: { shared: } }]" => /criteria list "shared" of product "p" is not a list/,
      "catalog: x\nproducts: [{ key: p, sets: [{ key: s, criteria: { key: a, type: contains } }] }]" => /criteria of set "s" of product "p" are not a list/,
      "catalog: x\nproducts: [{ key: p, sets: [{ key: s, criteria: oops }] }]" => /criteria of set "s" of product "p" are not a list/,
      "catalog: x\nproducts: [{ key: p, sets: [{ key: s, criteria: [contains] }] }]" => /criterion in set "s" of product "p" is not a mapping/
    }

    refused.each do |document, message|
      error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument, document) { ActiveAgent::Evals::Catalog.parse(document) }
      assert_match message, error.message
    end
  end

  test "forbidden tools and tool arguments survive the canonical document" do
    document = <<~YAML
      catalog: support
      products:
        - key: triage
          sets:
            - key: smoke
              scenarios:
                - key: order_lookup
                  prompt: Where is order ABC-123?
                  expect:
                    tools: [lookup_order]
                    not_tools: [cancel_order]
                    tool_arguments:
                      lookup_order: { number: ABC-123, include: { includes: tracking } }
                  owner: an extension field
    YAML
    parsed = ActiveAgent::Evals::Catalog.parse(document)
    scenario = parsed.set(:triage, :smoke).scenarios.first
    reparsed = ActiveAgent::Evals::Catalog.parse(parsed.to_yaml)

    assert_equal %w[cancel_order], scenario.forbidden_tools
    assert_equal({ "lookup_order" => { "number" => "ABC-123", "include" => { "includes" => "tracking" } } }, scenario.expected_tool_arguments)
    assert_equal({ "owner" => "an extension field" }, scenario.metadata)
    assert_equal parsed.to_h, reparsed.to_h
    assert_equal parsed.digest, reparsed.digest
    assert_equal scenario.expectations, reparsed.set(:triage, :smoke).scenarios.first.expectations
  end

  test "forbidden tools and tool arguments beside a scenario's tools are expectations, not extension fields" do
    document = <<~YAML
      catalog: support
      products:
        - key: triage
          sets:
            - key: smoke
              scenarios:
                - key: order_lookup
                  prompt: Where is order ABC-123?
                  tools: [lookup_order]
                  not_tools: [cancel_order]
                  tool_arguments:
                    lookup_order: { number: ABC-123 }
    YAML
    parsed = ActiveAgent::Evals::Catalog.parse(document)
    scenario = parsed.set(:triage, :smoke).scenarios.first
    canonical = YAML.safe_load(parsed.to_yaml).dig("products", 0, "sets", 0, "scenarios", 0)

    assert_equal %w[cancel_order], scenario.forbidden_tools
    assert_equal({ "lookup_order" => { "number" => "ABC-123" } }, scenario.expected_tool_arguments)
    assert_equal({}, scenario.metadata)
    assert_equal scenario.expectations, canonical["expect"]
    assert_not canonical.key?("not_tools")
  end

  test "refuses a scenario's malformed or doubled expectations as an invalid document, naming the scenario" do
    document = lambda do |scenario|
      { "catalog" => "c", "products" => [ { "key" => "support", "sets" => [ { "key" => "orders", "scenarios" => [ scenario ] } ] } ] }.to_yaml
    end

    error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) do
      ActiveAgent::Evals::Catalog.parse(document.call("key" => "orders_1", "prompt" => "Where is it?", "expect" => { "tool_arguments" => { "lookup_order" => "ABC" } }))
    end
    assert_equal 'scenario "orders_1" of set "orders" of product "support": tool_arguments must map each tool name to a hash of argument expectations',
                 error.message

    error = assert_raises(ActiveAgent::Evals::Catalog::InvalidDocument) do
      ActiveAgent::Evals::Catalog.parse(document.call("key" => "orders_2", "prompt" => "Where is it?", "not_tools" => [ "a" ], "expect" => { "not_tools" => [ "b" ] }))
    end
    assert_match(/\Ascenario "orders_2" of set "orders" of product "support": not_tools is given both/, error.message)
  end
end
