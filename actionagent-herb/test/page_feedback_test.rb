# frozen_string_literal: true

require "test_helper"

class PageFeedbackTest < ActionDispatch::IntegrationTest
  teardown do
    ActionAgent::Herb.enabled = true
    ActionAgent::Herb.show_to = ->(_request) { true }
    ActionAgent::Herb.dashboard_path = nil
  end

  test "a page shown the tool says where its elements were written" do
    get "/posts"

    assert_response :success
    assert_includes response.body, 'data-herb-debug-file-relative-path="app/views/posts/_post.html.erb"'
    assert_includes response.body, 'data-herb-debug-line="3"'
    assert_includes response.body, %(<script type="module" src="/action_agent_herb/client.js"></script></head>)
    assert_includes response.body, %(content="{&quot;dashboard&quot;:&quot;/activeagents&quot;}")
    assert_equal response.body.bytesize.to_s, response.headers["content-length"] if response.headers["content-length"]
  end

  test "a page not shown the tool renders as it does without the gem, from the same compiled templates" do
    get "/posts"
    ActionAgent::Herb.show_to = ->(request) { request.params[:review] == "1" }
    get "/posts"

    refute_includes response.body, "data-herb-debug"
    refute_includes response.body, "action_agent_herb"
    assert_includes response.body, %(<a class="read" href="/posts/first">Read</a>)

    get "/posts", params: { review: "1" }
    assert_includes response.body, "data-herb-debug"
  end

  test "nothing is marked or served when the gem is off" do
    ActionAgent::Herb.enabled = false

    get "/posts"
    refute_includes response.body, "data-herb-debug"
    assert_raises(ActionController::RoutingError) { get "/action_agent_herb/client.js" }
  end

  test "an error in a template still names the template's line, marked or not" do
    [ ->(_request) { true }, ->(_request) { false } ].each do |show_to|
      ActionAgent::Herb.show_to = show_to
      error = assert_raises(ActionView::Template::Error) { get "/broken" }

      assert_equal "boom", error.message
      assert_equal "2", error.line_number
    end
  end

  test "a response that is not an HTML page passes through" do
    get "/text"

    assert_equal "plain", response.body
  end

  test "serves the tool's scripts and nothing else" do
    ActionAgent::Herb::Middleware::ASSETS.each do |name|
      get "/action_agent_herb/#{name}"

      assert_response :success
      assert_equal "text/javascript; charset=utf-8", response.headers["content-type"]
    end

    get "/action_agent_herb/%2e%2e/%2e%2e/version.rb"
    assert_response :not_found
  end

  test "the dashboard path comes from the routes unless it is set" do
    assert_equal "/activeagents", ActionAgent::Herb.dashboard_mount_path

    ActionAgent::Herb.dashboard_path = "/admin/agents"
    assert_equal "/admin/agents", ActionAgent::Herb.dashboard_mount_path
  end
end
