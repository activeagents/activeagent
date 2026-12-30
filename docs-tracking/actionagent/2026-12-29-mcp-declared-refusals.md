# MCP facade: refusals declared with `denies_with`

Branch: `fix/mcp-declared-refusals`

## What changed

- `Api::McpController#run_refused?` reads `authorization_errors` from the
  class the run executed, and counts subclasses of a named error. A run of the
  dynamic runtime keeps `ActiveAgent::Base`'s list.
- A direct schema tool call runs no agent, so it uses `ApplicationAgent`'s
  list, or `ActiveAgent::Base`'s in an app without one. An error that only one
  agent names stays `-32000 Internal error`, so its message is not sent out.
- `AgentExecutionService.host_class_for` holds the rule for which class a run
  executes, so the facade and the service cannot disagree.

## What was tested

`actionagent/test/mcp_authorization_test.rb`, with runs that execute real host
classes. Three of its tests fail without the change.

## Still open

Nothing known.
