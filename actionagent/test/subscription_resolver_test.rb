# frozen_string_literal: true

require "test_helper"

# ActionAgent.subscription_resolver: the host app's plan, reduced to what the
# Billing tab renders, and handed to the dashboard as its `subscription` prop.
class SubscriptionResolverTest < ActionDispatch::IntegrationTest
  def teardown
    ActionAgent.subscription_resolver = nil
  end

  def dashboard_subscription
    get "/activeagents"
    assert_response :success
    JSON.parse(Nokogiri::HTML(response.body).at("#active-agent-dashboard")["data-props"])["subscription"]
  end

  test "a bare mount reports no subscription" do
    assert_nil ActionAgent.subscription_for(nil)
    assert_nil dashboard_subscription
  end

  test "the dashboard is handed the host's subscription" do
    owners = []
    ActionAgent.subscription_resolver = ->(owner) {
      owners << owner
      { plan_name: "Enterprise", status: "active", price: "$269/month",
        renews_on: Date.new(2027, 1, 10), cancel_at_period_end: false, manage_url: "/billing",
        payment_method: { brand: "Visa", last4: "4242", expires: "04/2028" },
        invoices: [ { id: "in_1", date: Time.utc(2026, 12, 10, 8), amount: "$269.00", status: "paid", url: "https://pay.example.com/in_1" } ] }
    }

    subscription = dashboard_subscription

    assert_equal 1, owners.size
    assert_equal "Enterprise", subscription["plan_name"]
    assert_equal "active", subscription["status"]
    assert_equal "$269/month", subscription["price"]
    assert_equal "2027-01-10", subscription["renews_on"]
    assert_equal false, subscription["cancel_at_period_end"]
    assert_equal "/billing", subscription["manage_url"]
    assert_equal({ "brand" => "Visa", "last4" => "4242", "expires" => "04/2028" }, subscription["payment_method"])
    assert_equal [ { "id" => "in_1", "date" => "2026-12-10", "amount" => "$269.00", "status" => "paid", "url" => "https://pay.example.com/in_1" } ],
      subscription["invoices"]
  end

  test "only the plan name is required, and string keys work" do
    ActionAgent.subscription_resolver = ->(_owner) { { "plan_name" => " Pro " } }

    assert_equal({ plan_name: "Pro" }, ActionAgent.subscription_for(nil))
  end

  test "keys the dashboard does not render never reach the browser" do
    ActionAgent.subscription_resolver = ->(_owner) {
      { plan_name: "Pro", stripe_customer_id: "cus_123",
        payment_method: { brand: "Visa", last4: "4242", fingerprint: "secret" },
        invoices: [ { id: "in_1", customer_email: "a@example.com" }, "not an invoice" ] }
    }

    subscription = ActionAgent.subscription_for(nil)

    assert_equal %i[invoices payment_method plan_name], subscription.keys.sort
    assert_equal({ brand: "Visa", last4: "4242" }, subscription[:payment_method])
    assert_equal [ { id: "in_1" } ], subscription[:invoices]
  end

  test "links that are not a site path or http(s) are dropped" do
    ActionAgent.subscription_resolver = ->(_owner) {
      { plan_name: "Pro", manage_url: "javascript:alert(1)",
        invoices: [ { id: "a", url: "//evil.example.com/x" }, { id: "b", url: "data:text/html,x" }, { id: "c", url: "/invoices/c" } ] }
    }

    subscription = ActionAgent.subscription_for(nil)

    assert_not subscription.key?(:manage_url)
    assert_equal [ { id: "a" }, { id: "b" }, { id: "c", url: "/invoices/c" } ], subscription[:invoices]
  end

  test "an empty invoice list is kept, so the tab can say there are none yet" do
    ActionAgent.subscription_resolver = ->(_owner) { { plan_name: "Pro", invoices: [] } }

    assert_equal [], ActionAgent.subscription_for(nil)[:invoices]
  end

  test "the invoice list is capped" do
    ActionAgent.subscription_resolver = ->(_owner) { { plan_name: "Pro", invoices: Array.new(40) { |i| { id: "in_#{i}" } } } }

    assert_equal ActionAgent::SUBSCRIPTION_INVOICE_LIMIT, ActionAgent.subscription_for(nil)[:invoices].size
  end

  test "a date the host worded itself is passed through" do
    ActionAgent.subscription_resolver = ->(_owner) { { plan_name: "Pro", renews_on: "the 1st of each month" } }

    assert_equal "the 1st of each month", ActionAgent.subscription_for(nil)[:renews_on]
  end

  test "no plan name means no subscription" do
    [ nil, {}, { plan_name: "  " }, { status: "active" }, "enterprise" ].each do |answer|
      ActionAgent.subscription_resolver = ->(_owner) { answer }

      assert_nil ActionAgent.subscription_for(nil), "expected no subscription for #{answer.inspect}"
    end
  end

  test "a resolver that raises leaves the dashboard up with no subscription" do
    ActionAgent.subscription_resolver = ->(_owner) { raise "billing is down" }

    assert_nil dashboard_subscription
  end

  test "reset! clears the resolver" do
    ActionAgent.subscription_resolver = ->(_owner) { { plan_name: "Pro" } }
    saved = ActionAgent.instance_variables.to_h { |name| [ name, ActionAgent.instance_variable_get(name) ] }

    ActionAgent.reset!
    assert_nil ActionAgent.subscription_resolver
  ensure
    saved&.each { |name, value| ActionAgent.instance_variable_set(name, value) }
  end
end
