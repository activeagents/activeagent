# actionagent-herb

Page feedback for coding agents. In an app whose views [Herb](https://herb-tools.dev)
renders, point at an element of a running page, write what should change,
and send the notes to a Claude Code or Codex session in the Active Agent
dashboard. Each note carries the template, line and ERB tag that rendered
the element, so the session starts in the right file.

This is an early version: it works in an app that mounts the dashboard
itself, and it has not been released as a gem.

## Requirements

- The `actionagent` dashboard mounted in the same app, with a checkout
  sandbox ready (Settings → Integrations).
- Rails 8.2, which renders HTML templates with Herb, or an earlier Rails with
  the [`reactionview`](https://reactionview.dev) gem in the bundle.

## Installing

```ruby
# Gemfile
gem "actionagent-herb", group: :development
```

That is all in development: open a page of the app, and a Feedback button
sits in its bottom right corner.

1. Choose **Pick an element** and click the element the note is about. The
   label that follows the pointer is the template and line the note will
   carry.
2. Write the note and add it. Pick more elements, on this page or others;
   notes are kept for the browser tab.
3. Choose a checkout and send. The notes become the first message of a new
   code session, and the panel links to its conversation. When a
   conversation is already running in that checkout, the panel offers to
   send the notes as its next message instead.

## Configuration

```ruby
# config/initializers/action_agent_herb.rb
ActionAgent::Herb.configure do |config|
  # Whether the gem does anything in this process. Unset: development only.
  config.enabled = Rails.env.development? || Rails.env.staging?

  # Asked on every request. A true answer marks that page and adds the tool.
  config.show_to = ->(request) { request.session[:staff] }

  # Only when the dashboard's mount cannot be read from the routes.
  config.dashboard_path = "/activeagents"
end
```

A request `show_to` turns down renders exactly what it would without the
gem: no markers, no script.

## How it works

- **Markers.** Herb's `DebugVisitor` writes `data-herb-debug-*` attributes:
  the template on its first root element, and the line, column and source of
  each `<%= %>` tag on a `<span style="display: contents">` around its
  output. The gem's ERB handler compiles each of the app's own HTML
  templates both ways and picks one per request, so turning the markers on
  for one person does not turn them on for everyone. Templates from gems
  are left alone.
- **The tool.** A middleware adds one module script to marked pages. It
  finds the nearest marker at or above the clicked element and builds the
  message.
- **Sending.** The browser posts to the dashboard's own code sessions API
  as the person signed in, with the page's CSRF token. The gem adds no
  endpoint, so the dashboard's checks on who may start a session, and its
  quota, apply unchanged.

A note sends the template path, the ERB tag's source, the page's path, the
element's tag, id and classes, and what the person wrote. It never sends
rendered text or other attribute values, because a page can show text its
visitors wrote and that text would reach the coding agent as if it were
instructions.

## Limits

- An element written as plain HTML names its template but no line. So does
  an ERB tag inside an attribute, a helper called with a block, and a
  `render` call.
- A template with several root elements marks only the first. An element
  under a later root resolves to the template that rendered the partial.
- A marked page contains the app's file paths and ERB source. Outside
  development, set `show_to` to the people who may read them.
- Fragment caching is not aware of the markers: a fragment cached from a
  marked request is served to unmarked ones, and the reverse. Turn the gem
  on only where fragment caching is off, or vary the cache key yourself.
- The wrapper spans change the page's structure. Selectors such as `>` and
  `:first-child` can match differently on a marked page.
- An app with a nonce-based Content Security Policy gets the nonce on the
  tool's script; one that allows scripts by hash does not load it.
- Marked pages render slower: each marked template is evaluated when it
  renders. A page of 500 partials took 34 ms marked and 10 ms unmarked on
  the test app.

## Tests

```bash
bin/test    # Ruby: the handler and the middleware, against a small host app
npm test    # the client's source lookup and message
```
