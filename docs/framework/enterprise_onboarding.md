---
title: Enterprise Onboarding
description: Set up an Enterprise workspace on activeagents.ai, invite your team, issue telemetry and API keys, choose between the hosted and self-hosted dashboard, and find out who to contact for support.
---

# {{ $frontmatter.title }}

This guide is for the person setting up ActiveAgents for a team on an
Enterprise plan: usually an engineering lead or platform owner. It takes you
from a new subscription to a team that is sending traces and publishing
evaluations, and it links to the page that covers each step in depth.

1. [Set up your workspace](#set-up-your-workspace)
2. [Invite your team](#invite-your-team)
3. [Issue keys](#issue-keys)
4. [Connect your applications](#connect-your-applications)
5. [Choose hosted or self-hosted](#choose-hosted-or-self-hosted)
6. [Get support](#get-support)

A developer who has been invited to an existing workspace can skip straight to
[Hosted Dashboard](/framework/hosted_dashboard), which starts from the
invitation email.

## Set up your workspace

Everything on [activeagents.ai](https://activeagents.ai) belongs to a
**workspace**: agents, traces, evaluations, members and keys.

1. Sign up at [activeagents.ai](https://activeagents.ai) with the address that
   should own the workspace, and verify the email. Prefer a person's work
   address over a shared mailbox, because invitations and keys are tied to the
   signed-in account.
2. Tell us which workspace to put on the Enterprise plan. Reply to your
   onboarding email with the owner's address, and we apply the plan to that
   workspace once the subscription is active.
   <!-- CONFIRM (Justin): is the plan applied by hand after payment, or automatically when checkout completes? -->
3. Open **Organization** from the account menu and check that the plan shows
   Enterprise.

<!-- CONFIRM (Justin): these limits are the ones the dashboard's Organization page shows for Enterprise. Check they match what the customer is sold. -->
An Enterprise workspace has no limit on seats, workspaces or agents, and
includes 500,000 or more traces a month.

Decide two things before you invite anyone:

- **Which environments report to the workspace.** With telemetry on, every
  generation in that environment is sent, not only evaluation runs. Most teams
  start with development and staging and add production once they have settled
  what content to capture.
- **What content leaves your systems.** Traces can carry prompts, outputs and
  tool calls. [Telemetry](/framework/telemetry) covers the `redact_attributes`
  setting, and a published evaluation report carries every scenario's prompt
  and answer whatever that setting is. If prompts and outputs must stay on
  your infrastructure, see
  [Choose hosted or self-hosted](#choose-hosted-or-self-hosted).

## Invite your team

An owner or admin invites people from **Workspace → Members**.

- The invitation email's subject is *Join &lt;workspace&gt; on ActiveAgents*.
- The invited person opens the link while signed in as the invited address. If
  they have no account yet, they sign up with that same address, verify it,
  then open the link again and accept.
- The link works once and expires after 7 days. Resending it from the members
  page replaces the old link.

Give at least two people the admin role, so that invitations and key
management do not depend on one person being available. When someone leaves,
remove them from the members page and revoke the API keys they created.

## Issue keys

The dashboard issues two kinds of key.

| Key | Where | Use it for |
|---|---|---|
| **API key** (`aa_...`) | **Settings → API Keys** | One per developer or machine. Sends traces and evaluation reports, and is what the [command line](/framework/cli) signs in with |
| **Workspace telemetry key** | **Organization → Telemetry** | One per workspace, shared. Also sends traces and reports, and is the key the command line's `evals report` needs on activeagents.ai |

Recommended practice for a team:

- Each developer creates their own API key and names it after the machine it
  lives on. The key is shown once, when it is created.
- Create a separate API key for each deployed environment and for CI, named
  for where it runs, so one can be revoked without touching the others.
- Prefer API keys wherever both kinds work. The telemetry key is shared by the
  whole workspace, so keep it in your secret manager and hand it out only
  where a command needs it.
- Store keys in your shell environment, `.env` file, encrypted credentials or
  secret manager, never in the repository. A key reads and writes everything
  in its workspace.

## Connect your applications

Point an application's telemetry at the workspace in
`config/active_agent.yml`:

```yaml
# config/active_agent.yml
staging:
  telemetry:
    enabled: true
    endpoint: https://api.activeagents.ai/v1/traces
    api_key: <%= ENV["ACTIVEAGENTS_API_KEY"] %>
```

Run an agent in that environment, then open **Traces** in the workspace to see
it arrive. From there:

- [Hosted Dashboard](/framework/hosted_dashboard) walks a developer through
  publishing an evaluation suite from a script or from the test suite, and
  reading runs back from the terminal.
- [Telemetry](/framework/telemetry) covers sampling, redaction and every
  configuration option.
- [Dashboard for RubyLLM Apps](/framework/ruby_llm_dashboard) covers
  applications that use RubyLLM without `ActiveAgent::Base`, and
  [Self-Hosted Dashboard](/framework/self-hosted-observability#getting-traces-in-from-opentelemetry)
  describes the OpenTelemetry ingest format for applications in other
  languages.
  <!-- CONFIRM (Justin): does the hosted collector accept OTLP, or is that self-hosted only today? -->

## Choose hosted or self-hosted

The hosted platform and the self-hosted dashboard are the same engine with the
same features. The difference is where the data lives and who operates it.

| | Hosted (activeagents.ai) | Self-hosted |
|---|---|---|
| Where data lives | Your workspace on the platform | Your database, on your domain |
| Setup | Create a key and point telemetry at it | Add the `actionagent` gem and mount its engine in a Rails app |
| Accounts, members and invitations | Included | Your app's own authentication |
| Upgrades, retention and backups | Managed for you | Yours to operate |
| Managed sandbox infrastructure | Included | Bring your own backend |

Choose **hosted** when you want the team working the same day and are
comfortable sending trace and evaluation content to the platform.

Choose **self-hosted** when prompts and outputs must not leave your
infrastructure, when you need the dashboard on a private network, or when you
already run the Rails app it would mount in.
[Self-Hosted Dashboard](/framework/self-hosted-observability) covers the
install, authentication, ingest keys and operations.

The wire format is identical, so the choice is per environment, not per
application. A common split is production on a self-hosted mount and
development on the hosted workspace; only the `endpoint` and `api_key` in
`config/active_agent.yml` differ.

<!-- CONFIRM (Justin): is help with a self-hosted install covered by the Enterprise plan, or does Enterprise support cover the hosted workspace only? -->

## Get support

<!-- CONFIRM (Justin): everything in this section about Enterprise support is a placeholder. The repository documents only sales@activeagents.ai, the Discord server and GitHub issues. The support address, the response target and the security contact below are guesses. -->

| For | Contact |
|---|---|
| Help with your workspace, keys, invitations or data | <!-- CONFIRM: address --> [support@activeagents.ai](mailto:support@activeagents.ai), from an address that belongs to the workspace |
| Your plan, seats, invoices or renewal | [sales@activeagents.ai](mailto:sales@activeagents.ai) |
| A bug or feature request in the open source framework | [GitHub issues](https://github.com/activeagents/activeagent/issues) |
| Questions and discussion with other developers | [Discord](https://discord.gg/JRUxkkHKmh) |
| A security concern | <!-- CONFIRM: address --> Email support privately. Do not open a public issue |

Enterprise workspaces get dedicated support. The response times and hours
that apply to you are the ones in your agreement.
<!-- CONFIRM (Justin): state the response target and hours here once decided, for example "one business day, Monday to Friday, US Pacific". -->

When you write in, include:

- the workspace name and the environment affected,
- the trace id or evaluation run id, and the time it happened,
- the versions of `activeagent` and, if self-hosted, `actionagent`,
- what you expected and what you saw.

Never send API keys, telemetry keys or provider keys in a support request. If
a key may have been exposed, revoke it from **Settings → API Keys** first and
create a new one.
