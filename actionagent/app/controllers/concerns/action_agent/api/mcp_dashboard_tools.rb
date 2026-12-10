# frozen_string_literal: true

module ActionAgent
  module Api
    # The dashboard's own evaluation and telemetry tools, served by the MCP
    # facade (Api::MCPController) so a client's coding harness can edit an
    # agent in its own checkout, run the agent's evaluations, read the runs'
    # fix items and failing traces, and iterate. The harness brings its own
    # model; the dashboard only answers these calls.
    #
    # Each tool reads under the key's owner the way the dashboard's JSON API
    # reads under the signed-in owner: evaluations of the agents the owner
    # can reach (Api::EvaluationsController), traces of the owner's tenant
    # (Api::TraceReportsController). A record outside that scope reads as
    # nonexistent.
    #
    # Two tools write: `evaluations_create` and `scenarios_merge`, so a
    # harness that has read or browsed the app can seed the suite it then
    # runs. Both ask ActionAgent.permitted? for :replace_scenarios as the
    # key's user, and neither removes, disables or reorders a scenario it
    # was not given. `explorations_submit` stores candidate scenarios for a
    # person to review on the dashboard instead (Exploration), which needs
    # only the key: accepting them there is what asks :replace_scenarios.
    #
    # Names are a noun family followed by a verb (`evaluations_list`,
    # `traces_get`). Host schema tools are always `find_`, `count_` or `get_`
    # plus a model name, and agent tools are `run_<slug>`, so no host model or
    # agent slug can produce one of these names.
    #
    # A call the client can correct (an unknown id, a sandbox it cannot use)
    # comes back as a tool result with isError. The execution switch and the
    # execution quota answer as JSON-RPC errors, as they do for `run_<slug>`.
    module MCPDashboardTools
      extend ActiveSupport::Concern

      include EvaluationRunStarting
      include TraceEvaluationTools

      NAMES = %w[
        evaluations_list evaluations_get evaluations_create scenarios_merge explorations_submit evaluations_run
        evaluation_runs_get evaluation_runs_compare evaluations_calibration evaluations_calibrate
        traces_search traces_get traces_export traces_attention traces_evaluate trace_evaluations_report
        input_requests_list input_requests_answer catalogs_list catalogs_import catalogs_preview catalogs_export catalog_set_run agents_versions
      ].freeze

      # The kinds input_requests_answer answers. An approval and a secret are
      # answered in the dashboard only: a secret must not pass through the
      # client's model, and an approval is a person's decision.
      MCP_ANSWERABLE_KINDS = %w[text choice].freeze

      LIST_LIMIT = 20
      MAX_LIST_LIMIT = 50
      SCENARIO_LIMIT = 200
      RUN_HISTORY_LIMIT = 10
      RESULT_LIMIT = 50
      MAX_RESULT_LIMIT = 200
      TRACE_WINDOW_MINUTES = 60 * 24
      MAX_TRACE_WINDOW_MINUTES = TraceReportsController::MAX_WINDOW_MINUTES
      TRACE_LIMIT = 20
      MAX_TRACE_LIMIT = 100
      MAX_TRACE_SPANS = 100
      # Strings in a result row or a span, cut past this many characters.
      MAX_STRING = 1_000
      # Owned credentials read for scrubbing, per kind.
      SECRET_LOOKUP_LIMIT = 100
      # The longest scenario key, scenario group or judge model a write tool
      # accepts, as the report collector does. Each is a string column,
      # VARCHAR(255) on MySQL.
      MAX_LABEL = 200

      SELECTION_PROPERTIES = {
        scenario_ids: { type: "array", items: { type: "integer" }, description: "Replay only these scenarios, by id" },
        keys: { type: "array", items: { type: "string" }, description: "Replay only these scenarios, by key" },
        group: { type: "string", description: "Replay only this scenario group" },
        models: { type: "array", items: { type: "string" }, description: "Candidate models to compare; the agent's own model when omitted" },
        sandbox_id: {
          type: "string",
          description: "A ready checkout sandbox's session id: every replay reaches that checkout's app tools, " \
                       "without the agent being edited"
        }
      }.freeze

      # An expectation list of an explorations_submit candidate.
      EXPLORATION_EXPECTATION_LIST = {
        type: "array", maxItems: Exploration::MAX_ITEMS, items: { type: "string", maxLength: Exploration::MAX_LABEL }
      }.freeze

      # The scenarios evaluations_create and scenarios_merge accept, in the
      # forms POST /api/evaluations accepts them.
      SCENARIO_PROPERTIES = {
        scenarios: {
          type: "array",
          description: "Scenarios as objects. Give `scenarios` or `scenarios_text`.",
          items: {
            type: "object",
            properties: {
              prompt: { type: "string", description: "The message a user would send the agent" },
              key: {
                type: "string",
                description: "A stable key. A scenario whose key the evaluation holds is replaced by this one, " \
                             "keeping its results, position and enabled flag; one without a key gets the next " \
                             "unused <group>_<n>"
              },
              group: { type: "string", description: "The group of related scenarios this one belongs to" },
              notes: { type: "string", description: "What a good answer does: the judge grades the answer against it" },
              tools: { type: "array", items: { type: "string" }, description: "A passing answer calls at least one of these tools" },
              contains: { type: "array", items: { type: "string" }, description: "Patterns the answer must contain" },
              not_contains: { type: "array", items: { type: "string" }, description: "Patterns the answer must not contain" }
            },
            required: [ "prompt" ]
          }
        },
        scenarios_text: {
          type: "string",
          description: "Scenarios as text: one message per line, `# Heading` lines starting a group, and " \
                       "`| tools: a, b | contains: x | not_contains: y | notes: n | key: k` options after a line; or a " \
                       "JSON array, or a YAML or JSON suite document with groups"
        },
        include_production_only: {
          type: "boolean",
          description: "Keep a suite document's production_only scenarios, which are left out by default"
        },
        key_prefix: {
          type: "string",
          description: "A namespace for generated keys: `batch2` makes the first generated Orders key batch2_orders_1. " \
                       "Keys you give are kept as they are"
        }
      }.freeze

      DEFINITIONS = [
        {
          name: "evaluations_list",
          description: "List the evaluations of this key's agents, newest first, each with its latest run's status and " \
                       "score. Filter to one agent by slug or id.",
          inputSchema: {
            type: "object",
            properties: {
              agent: { type: "string", description: "An agent's slug or id" },
              limit: { type: "integer", description: "At most this many (default #{LIST_LIMIT}, max #{MAX_LIST_LIMIT})" }
            }
          }
        },
        {
          name: "evaluations_get",
          description: "One evaluation: its criteria, its scenarios (for a scenario suite) and its #{RUN_HISTORY_LIMIT} " \
                       "most recent runs.",
          inputSchema: {
            type: "object",
            properties: { evaluation_id: { type: "integer", description: "The evaluation's id" } },
            required: [ "evaluation_id" ]
          }
        },
        {
          name: "evaluations_create",
          description: "Create an evaluation of one of this key's agents: a scenario suite, which replays its scenarios " \
                       "through the agent, or, without scenarios, criteria scored against the agent's recorded " \
                       "generations. Runs nothing; start a run with evaluations_run. Add scenarios later with " \
                       "scenarios_merge.",
          inputSchema: {
            type: "object",
            properties: {
              agent: { type: "string", description: "The agent's slug or id" },
              name: { type: "string", description: "The evaluation's name, unique among the agent's evaluations" },
              judge_kind: {
                type: "string", enum: Evaluation::JUDGE_KINDS,
                description: "rules (the default) scores with rule criteria alone; llm adds a judge model; " \
                             "judge_defined lets the judge write the criteria on the first run"
              },
              judge_model: { type: "string", description: "The model the judge runs on" },
              criteria: {
                type: "array",
                description: "Criteria every result is scored on. Rule-based defaults (an answer is present, long " \
                             "enough, fast enough and within a token budget) when omitted",
                items: {
                  type: "object",
                  properties: {
                    key: { type: "string", description: "The criterion's name; its type when omitted" },
                    type: { type: "string", enum: Evaluation::CRITERION_TYPES },
                    config: { type: "object", description: "The type's settings, such as { \"chars\": 40 } for min_length" }
                  },
                  required: [ "type" ]
                }
              },
              compare_models: { type: "array", items: { type: "string" }, description: "Candidate models a run compares" }
            }.merge(SCENARIO_PROPERTIES),
            required: %w[agent name]
          }
        },
        {
          name: "scenarios_merge",
          description: "Add scenarios to an evaluation, and update the ones whose keys it already holds. A scenario " \
                       "the call does not name is left exactly as it is, results included; nothing is removed or " \
                       "disabled. A scenario without a key gets the next <group>_<n> the evaluation does not use. " \
                       "Returns the added, updated and unchanged keys.",
          inputSchema: {
            type: "object",
            properties: { evaluation_id: { type: "integer", description: "The evaluation's id" } }.merge(SCENARIO_PROPERTIES),
            required: [ "evaluation_id" ]
          }
        },
        {
          name: "explorations_submit",
          description: "Submit candidate scenarios you found by reading or browsing a project's app, for a person to " \
                       "review on the dashboard. Each is checked against the tools of the agent the project evaluates: " \
                       "the result gives each candidate's verdict (answerable, needs_tool with the missing tools, or " \
                       "unverified when the tools could not be read) so you can revise, and the review link. Nothing " \
                       "reaches the evaluation until a person accepts it. Pass exploration_id to add to an exploration " \
                       "you submitted earlier.",
          inputSchema: {
            type: "object",
            properties: {
              project_id: { type: "integer", description: "The project whose app you explored" },
              evaluation_id: { type: "integer", description: "An evaluation to propose scenarios for, without a project" },
              exploration_id: {
                type: "integer",
                description: "An exploration submitted from outside the dashboard for this key's owner, to add these candidates to"
              },
              candidates: {
                type: "array",
                description: "At most #{Exploration::MAX_CANDIDATES} per exploration, and " \
                             "#{Exploration::MAX_BYTES / 1.megabyte} MiB of JSON per call and per exploration",
                items: {
                  type: "object",
                  properties: {
                    prompt: {
                      type: "string", maxLength: Exploration::MAX_STRING,
                      description: "A question a user of the app would ask its agent"
                    },
                    group: { type: "string", description: "The scenario group it belongs to" },
                    rubric: {
                      type: "string", maxLength: Exploration::MAX_STRING,
                      description: "What a good answer does; the judge grades the answer against it. Not click steps"
                    },
                    tools: { **EXPLORATION_EXPECTATION_LIST, description: "Tools a good answer calls" },
                    contains: { **EXPLORATION_EXPECTATION_LIST, description: "Patterns the answer must contain" },
                    not_contains: { **EXPLORATION_EXPECTATION_LIST, description: "Patterns the answer must not contain" },
                    provenance: {
                      type: "object",
                      description: "How you found it, shown to the reviewer and never to the judge",
                      properties: {
                        urls: { type: "array", items: { type: "string" } },
                        steps: { type: "array", items: { type: "string" } },
                        screenshots: { type: "array", items: { type: "string" } }
                      }
                    }
                  },
                  required: [ "prompt" ]
                }
              }
            },
            required: [ "candidates" ]
          }
        },
        {
          name: "evaluations_run",
          description: "Start a run of an evaluation. A scenario suite replays each scenario through the agent in the " \
                       "background: the run comes back pending, so poll evaluation_runs_get with its id. A sampling " \
                       "evaluation scores recorded generations and finishes before this returns.",
          inputSchema: {
            type: "object",
            properties: { evaluation_id: { type: "integer", description: "The evaluation's id" } }.merge(SELECTION_PROPERTIES),
            required: [ "evaluation_id" ]
          }
        },
        {
          name: "evaluations_calibration",
          description: "The last check of an evaluation's judge against the people who rated its agent's traces: how " \
                       "often the judge agreed with them, each criterion's own agreement, the traces where they " \
                       "part (lenient: the judge passed what a person rated bad; strict: the reverse) and a proposed " \
                       "rewording for each criterion that sided with the judge. Status none before the first check.",
          inputSchema: {
            type: "object",
            properties: { evaluation_id: { type: "integer", description: "The evaluation's id" } },
            required: [ "evaluation_id" ]
          }
        },
        {
          name: "evaluations_calibrate",
          description: "Start a check of an evaluation's judge against rated traces. It runs in the background and " \
                       "spends the owner's provider credits on judge calls, so poll evaluations_calibration until " \
                       "its status is complete or failed. Only traces with a reviewer's or an end user's rating and " \
                       "a captured prompt and answer are judged.",
          inputSchema: {
            type: "object",
            properties: {
              evaluation_id: { type: "integer", description: "The evaluation's id" },
              limit: {
                type: "integer",
                description: "At most this many rated traces (default #{JudgeCalibration::DEFAULT_LIMIT}, max #{JudgeCalibration::MAX_LIMIT})"
              },
              days: {
                type: "integer",
                description: "How far back to read (default #{JudgeCalibration::DEFAULT_WINDOW_DAYS}, max #{JudgeCalibration::MAX_WINDOW_DAYS})"
              }
            },
            required: [ "evaluation_id" ]
          }
        },
        {
          name: "evaluation_runs_get",
          description: "One evaluation run: status, scores, usage, its fix items (what to change, and where) and its " \
                       "per-scenario, per-model results, each naming its telemetry trace (for traces_get) when one " \
                       "was recorded. Defaults to the evaluation's latest run.",
          inputSchema: {
            type: "object",
            properties: {
              evaluation_id: { type: "integer", description: "The evaluation's id" },
              run_id: { type: "integer", description: "The run's id; the latest run when omitted" },
              failed_only: { type: "boolean", description: "Only results that failed or errored (a running run's pending results are neither)" },
              limit: { type: "integer", description: "At most this many results (default #{RESULT_LIMIT}, max #{MAX_RESULT_LIMIT})" }
            },
            required: [ "evaluation_id" ]
          }
        },
        {
          name: "evaluation_runs_compare",
          description: "Compare two runs of one evaluation, scenario by scenario and model by model: which results " \
                       "were fixed, which regressed, which still fail. Defaults to the latest run against the one before it.",
          inputSchema: {
            type: "object",
            properties: {
              evaluation_id: { type: "integer", description: "The evaluation's id" },
              base_run_id: { type: "integer", description: "The earlier run's id" },
              head_run_id: { type: "integer", description: "The later run's id" }
            },
            required: [ "evaluation_id" ]
          }
        },
        {
          name: "traces_search",
          description: "Search telemetry traces, newest first. Returns summary rows (no spans); read one in full with " \
                       "traces_get.",
          inputSchema: {
            type: "object",
            properties: {
              agent: { type: "string", description: "An agent class name (as traces report it) or a dashboard agent's slug" },
              status: { type: "string", enum: %w[error ok], description: "Only failed traces, or only successful ones" },
              service: { type: "string", description: "The reporting service's name" },
              since_minutes: {
                type: "integer",
                description: "How far back to look (default #{TRACE_WINDOW_MINUTES}, max #{MAX_TRACE_WINDOW_MINUTES})"
              },
              min_tokens: { type: "integer", description: "Only traces that used at least this many input + output tokens" },
              min_duration_ms: { type: "integer", description: "Only traces that took at least this long" },
              limit: { type: "integer", description: "At most this many (default #{TRACE_LIMIT}, max #{MAX_TRACE_LIMIT})" }
            }
          }
        },
        {
          name: "traces_get",
          description: "One trace in full: its spans, tool calls with their arguments and results, tokens, estimated " \
                       "cost and errors. Values longer than #{MAX_STRING} characters are cut and marked.",
          inputSchema: {
            type: "object",
            properties: { trace_id: { type: "string", description: "The trace's id, its OpenTelemetry trace id, or that id's first 8 characters" } },
            required: [ "trace_id" ]
          }
        },
        {
          name: "traces_export",
          description: "One trace, whole, as the payload POST <mount>/api/traces ingests ({ traces: [trace], sdk }): " \
                       "its spans untruncated, with the owner's credentials masked, so the trace can be sent to another " \
                       "dashboard with that dashboard's ingest key. Read one to work with it instead: traces_get.",
          inputSchema: {
            type: "object",
            properties: { trace_id: { type: "string", description: "The trace's id, its OpenTelemetry trace id, or that id's first 8 characters" } },
            required: [ "trace_id" ]
          }
        },
        {
          name: "traces_evaluate",
          description: "Grade one saved trace with one evaluation, without running the agent again: the evaluation's " \
                       "rule criteria are scored on what the trace captured, and its judge criteria are asked of the " \
                       "evaluation's judge at the owner's expense. Name the trace by exactly one of trace_id and trace. " \
                       "A new result comes back pending (created true) and is graded in the background; calling again " \
                       "for the same trace and evaluation version returns the same result (created false), so wait by " \
                       "calling again until its status is complete. A refusal is an error whose message starts with " \
                       "its code.",
          inputSchema: {
            type: "object",
            properties: {
              evaluation_id: { type: "integer", description: "The evaluation's id" },
              trace_id: { type: "integer", description: "The trace's record id" },
              trace: {
                type: "string",
                description: "The whole trace id, as traces_get shows it; a short id is not accepted"
              }
            },
            required: [ "evaluation_id" ]
          }
        },
        {
          name: "trace_evaluations_report",
          description: "The grades of this key's traces over a range of UTC days, by the trace's arrival: counts by " \
                       "source (manual, auto, scenario_replay) and outcome, each criterion's states and reasons, the " \
                       "judge's calls and cost, each grading policy's coverage, the versions graded, and a page of " \
                       "#{TraceEvaluationReport::PER_PAGE} results, newest trace first. source, outcome and page narrow " \
                       "the results only.",
          inputSchema: {
            type: "object",
            properties: {
              from: { type: "string", description: "The first day, YYYY-MM-DD" },
              to: {
                type: "string",
                description: "The last day, YYYY-MM-DD, included; at most #{TraceEvaluationReport::MAX_DAYS} days after from"
              },
              agent: { type: "string", description: "Only the evaluations of this agent, by slug or id" },
              evaluation_id: { type: "integer", description: "Only this evaluation" },
              source: { type: "string", enum: TraceEvaluationResult::SOURCES, description: "Only results of this source" },
              outcome: {
                type: "string", enum: TraceEvaluationReport::ROW_OUTCOMES,
                description: "Only results with this outcome, or pending for those not yet graded"
              },
              page: { type: "integer", description: "The page of results, from 1" }
            },
            required: %w[from to]
          }
        },
        {
          name: "input_requests_list",
          description: "List the requests for input this key's paused agent runs are waiting on, newest first: each " \
                       "request's id, kind (text, choice, confirm or secret), prompt, options, agent, run and expiry.",
          inputSchema: {
            type: "object",
            properties: {
              run_id: { type: "integer", description: "Only this run's requests" },
              limit: { type: "integer", description: "At most this many (default #{LIST_LIMIT}, max #{MAX_LIST_LIMIT})" }
            }
          }
        },
        {
          name: "input_requests_answer",
          description: "Answer a text or choice request for input, which resumes its run once every request of the " \
                       "pause is answered. A choice answer must be one of the request's options. Confirm and secret " \
                       "requests are answered in the dashboard only.",
          inputSchema: {
            type: "object",
            properties: {
              input_request_id: { type: "integer", description: "The request's id" },
              answer: { type: "string", description: "The answer" }
            },
            required: [ "input_request_id", "answer" ]
          }
        },
        {
          name: "catalogs_list",
          description: "The owner's scenario catalogs: YAML catalogs of evaluation scenarios, each a set of products " \
                       "(an agent or a project under test) with named sets of scenarios, with their keys, sources, " \
                       "digests and counts.",
          inputSchema: { type: "object", properties: {} }
        },
        {
          name: "catalogs_import",
          description: "Import a scenario catalog from its YAML document (`catalog:`, `products:` with `sets:` of " \
                       "`scenarios:`; a suite document with `groups:` is one product). Products, sets and scenarios are " \
                       "matched by key and replaced, so importing the same document twice changes nothing. A product's " \
                       "`agent:` names one of the owner's agents; `repository:` or `project:` names a project. Needs the " \
                       "replace_scenarios permission.",
          inputSchema: {
            type: "object",
            properties: {
              document: { type: "string", description: "The catalog as YAML" },
              name: { type: "string", description: "The catalog key when the document sets no `catalog:`" },
              mode: {
                type: "string", enum: ScenarioCatalogImport::MODES,
                description: "replace (the default) makes the catalog the document; merge keeps what the document leaves out"
              }
            },
            required: [ "document" ]
          }
        },
        {
          name: "catalogs_preview",
          description: "What catalogs_import of this document would change, without writing anything: whether the " \
                       "catalog would be created, updated or left unchanged, how many products, sets and scenarios " \
                       "would be created, updated, removed (or kept, in merge mode), and the first " \
                       "#{ScenarioCatalogImport::PREVIEW_LIMIT} changes by path.",
          inputSchema: {
            type: "object",
            properties: {
              document: { type: "string", description: "The catalog as YAML" },
              name: { type: "string", description: "The catalog key when the document sets no `catalog:`" },
              mode: {
                type: "string", enum: ScenarioCatalogImport::MODES,
                description: "replace (the default) makes the catalog the document; merge keeps what the document leaves out"
              }
            },
            required: [ "document" ]
          }
        },
        {
          name: "catalogs_export",
          description: "A catalog's canonical document from its records, as YAML (the default) or JSON: the whole " \
                       "catalog, or one product or one set of it, as a document of the catalog's key that a merge " \
                       "import reads back. The same document the dashboard's Export YAML downloads.",
          inputSchema: {
            type: "object",
            properties: {
              catalog: { type: "string", description: "The catalog's key" },
              product: { type: "string", description: "Only this product, by key" },
              set: { type: "string", description: "Only this set of the product, by key" },
              format: { type: "string", enum: %w[yaml json], description: "yaml (the default) or json" }
            },
            required: [ "catalog" ]
          }
        },
        {
          name: "catalog_set_run",
          description: "Run one set of a catalog as an evaluation of the agent under test: the product's agent, the " \
                       "agent given, or a project's agent, against that project's running sandbox and browser when " \
                       "project_id is given (boot the project on the dashboard first). The run comes back pending; poll " \
                       "evaluation_runs_get with the evaluation's id.",
          inputSchema: {
            type: "object",
            properties: {
              catalog: { type: "string", description: "The catalog's key" },
              product: { type: "string", description: "The product's key" },
              set: { type: "string", description: "The set's key" },
              agent: { type: "string", description: "The agent to run against, by id, slug or name; the product's own when omitted" },
              project_id: { type: "integer", description: "A project whose booted app and browser every replay reaches" },
              keys: { type: "array", items: { type: "string" }, description: "Replay only these scenarios, by key" },
              models: { type: "array", items: { type: "string" }, description: "Candidate models to compare; the agent's own model when omitted" }
            },
            required: %w[catalog product set]
          }
        },
        {
          name: "traces_attention",
          description: "The traces that most need a person to look at them, worst first: those with negative " \
                       "feedback (an end user's thumbs down, an implicit signal such as a regenerated answer, a " \
                       "reviewer's bad mark) or that failed, each with its score and reasons, plus the end users and " \
                       "sessions they belong to. Traces a reviewer marked good are left out.",
          inputSchema: {
            type: "object",
            properties: {
              agent: { type: "string", description: "A dashboard agent's slug" },
              since_minutes: {
                type: "integer",
                description: "How far back to look (default #{FeedbacksController::DEFAULT_ATTENTION_MINUTES}, " \
                             "max #{FeedbacksController::MAX_ATTENTION_MINUTES})"
              },
              limit: { type: "integer", description: "At most this many traces (default #{TRACE_LIMIT}, max #{MAX_TRACE_LIMIT})" }
            }
          }
        },
        {
          name: "agents_versions",
          description: "An agent's versions, newest first: each with its number, what it changed from the version " \
                       "before (diff), who made it, whether it is the agent's current version, and whether it was cut " \
                       "from the agent's code on deploy (release) rather than edited on the dashboard.",
          inputSchema: {
            type: "object",
            properties: {
              agent: { type: "string", description: "The agent's slug or id" },
              limit: { type: "integer", description: "At most this many (default #{LIST_LIMIT}, max #{MAX_LIST_LIMIT})" }
            },
            required: [ "agent" ]
          }
        }
      ].freeze

      OBSERVED_AGENT_REFUSAL = "Observed agents are read-only — duplicate this agent to create an executable copy"

      # Raised by a tool for a call the client can correct. Answered as a tool
      # result with isError.
      class ToolError < StandardError; end

      private

      def dashboard_tools_list
        ActionAgent.mcp_dashboard_tools? ? DEFINITIONS.map(&:dup) : []
      end

      def dashboard_tool?(name)
        ActionAgent.mcp_dashboard_tools? && NAMES.include?(name)
      end

      def dashboard_tool_call(name)
        dashboard_tool_result(dispatch_dashboard_tool(name))
      rescue ToolError, RunSandbox::Refused, LocalEvaluationRunner::Unavailable => e
        message = SecretScrubber.scrub(e.message, dashboard_tool_secrets)
        { content: [ { type: "text", text: message } ], structuredContent: { error: message }, isError: true }
      end

      def dispatch_dashboard_tool(name)
        case name
        when "evaluations_list" then evaluations_list_tool
        when "evaluations_get" then evaluations_get_tool
        when "evaluations_create" then evaluations_create_tool
        when "scenarios_merge" then scenarios_merge_tool
        when "explorations_submit" then explorations_submit_tool
        when "evaluations_run" then evaluations_run_tool
        when "evaluation_runs_get" then evaluation_runs_get_tool
        when "evaluation_runs_compare" then evaluation_runs_compare_tool
        when "evaluations_calibration" then evaluations_calibration_tool
        when "evaluations_calibrate" then evaluations_calibrate_tool
        when "traces_search" then traces_search_tool
        when "traces_get" then traces_get_tool
        when "traces_export" then traces_export_tool
        when "traces_attention" then traces_attention_tool
        when "traces_evaluate" then traces_evaluate_tool
        when "trace_evaluations_report" then trace_evaluations_report_tool
        when "input_requests_list" then input_requests_list_tool
        when "input_requests_answer" then input_requests_answer_tool
        when "catalogs_list" then catalogs_list_tool
        when "catalogs_import" then catalogs_import_tool
        when "catalogs_preview" then catalogs_preview_tool
        when "catalogs_export" then catalogs_export_tool
        when "catalog_set_run" then catalog_set_run_tool
        when "agents_versions" then agents_versions_tool
        end
      end

      # The payload as JSON-compatible data with every credential the owner
      # holds masked.
      def dashboard_tool_result(payload)
        payload = SecretScrubber.scrub(payload.as_json, dashboard_tool_secrets)
        { content: [ { type: "text", text: payload.to_json } ], structuredContent: payload }
      end

      def evaluations_list_tool
        scope = dashboard_evaluations
        if (agent = tool_argument(:agent).presence)
          scope = scope.where(agent: resolve_tool_agent!(agent))
        end
        limit = integer_argument(:limit, default: LIST_LIMIT, min: 1, max: MAX_LIST_LIMIT)
        evaluations = scope.includes(:agent, :scenarios, evaluation_runs: :agent_version).recent.limit(limit).to_a
        EvaluationStanding.preload(evaluations)

        {
          evaluations: evaluations.map do |evaluation|
            summary = EvaluationSerializer.summary(evaluation)
            latest = EvaluationSerializer.recent_runs(evaluation, 1).first
            summary.slice(:id, :name, :agent, :judge_kind, :scenario_suite, :scenario_count, :scenario_groups, :created_at, :run_count,
                          :headline_run_id, :standing, :archived_at)
              .merge(latest_run: latest && EvaluationSerializer.run_summary(latest, number: summary[:run_count]))
          end
        }
      end

      def evaluations_get_tool
        evaluation = find_tool_evaluation!
        run_count = evaluation.evaluation_runs.count
        runs = evaluation.evaluation_runs.recent.limit(RUN_HISTORY_LIMIT).to_a
        scenarios = evaluation.scenarios.ordered.limit(SCENARIO_LIMIT + 1).map(&:as_json_summary)

        {
          evaluation: EvaluationSerializer.summary(evaluation),
          scenarios: PayloadBounds.bound(scenarios.first(SCENARIO_LIMIT), max_string: MAX_STRING, max_items: SCENARIO_LIMIT),
          scenarios_truncated: scenarios.size > SCENARIO_LIMIT,
          runs: runs.each_with_index.map { |run, index| EvaluationSerializer.run_summary(run, number: run_count - index) }
        }
      end

      # Builds the evaluation as POST /api/evaluations does, scenarios
      # before the save, because an evaluation with neither criteria nor
      # scenarios is invalid. Runs nothing, so neither the execution switch
      # nor the execution quota applies.
      def evaluations_create_tool
        agent = resolve_tool_agent!(required_tool_argument!(:agent))
        name = required_tool_argument!(:name).to_s.strip
        if name.length > EvaluationReportImport::MAX_EVALUATION_NAME
          raise ToolError, "name is longer than #{EvaluationReportImport::MAX_EVALUATION_NAME} characters"
        end
        raise ToolError, "judge_model is longer than #{MAX_LABEL} characters" if tool_argument(:judge_model).to_s.length > MAX_LABEL

        attributes = tool_scenario_attributes
        if attributes.size > EvaluationReportImport::MAX_SCENARIOS_PER_EVALUATION
          raise ToolError, "Scenario limit reached (#{EvaluationReportImport::MAX_SCENARIOS_PER_EVALUATION} per " \
                           "evaluation): this call gives #{attributes.size}"
        end

        evaluation = build_tool_evaluation(agent, name, attributes)
        authorize_scenario_write!(evaluation)

        # Locked, so two creates for one agent cannot both pass the limit.
        agent.with_lock do
          if agent.evaluations.count >= EvaluationReportImport::MAX_EVALUATIONS_PER_AGENT
            raise ToolError, "Evaluation limit reached (#{EvaluationReportImport::MAX_EVALUATIONS_PER_AGENT} for this " \
                             "agent); remove evaluations on the dashboard first"
          end
          raise ToolError, evaluation.errors.full_messages.to_sentence unless evaluation.save

          # Checked once saved, because a host adapter resolver is handed a
          # persisted evaluation; the refusal rolls the save back.
          refuse_unexecutable_suite!(evaluation) if attributes.any?
        end

        {
          evaluation: EvaluationSerializer.summary(evaluation),
          added: evaluation.scenarios.ordered.pluck(:key)
        }
      end

      # A scenario given without a key gets the next <group>_<n> the suite
      # does not hold, so a second batch never lands on the first one's keys.
      def scenarios_merge_tool
        evaluation = find_tool_evaluation!
        authorize_scenario_write!(evaluation)
        refuse_unexecutable_suite!(evaluation)

        merged = evaluation.with_lock do
          attributes = tool_scenario_attributes(reserved_keys: evaluation.scenarios.pluck(:key))
          raise ToolError, "Give the scenarios to merge as scenarios or scenarios_text" if attributes.empty?

          evaluation.merge_scenarios!(attributes.map { |attrs| attrs.except("position") },
                                      limit: EvaluationReportImport::MAX_SCENARIOS_PER_EVALUATION)
        end

        {
          evaluation: { id: evaluation.id, name: evaluation.name },
          added: merged[:added],
          updated: merged[:updated],
          unchanged: merged[:unchanged],
          scenario_count: evaluation.scenarios.count
        }
      rescue Evaluation::ScenarioLimitExceeded, ActiveRecord::RecordInvalid => e
        raise ToolError, e.message
      end

      # Candidates are stored as Exploration#add_candidates! stores them:
      # scrubbed, bounded and checked against the target agent's tools.
      def explorations_submit_tool
        list = tool_argument(:candidates)
        raise ToolError, "candidates must be an array of candidate objects" unless list.is_a?(Array)

        list = list.map { |entry| entry.respond_to?(:to_unsafe_h) ? entry.to_unsafe_h : entry }
        exploration = tool_exploration
        stored = exploration.persisted? ? exploration.add_candidates!(list) : exploration.save_with_candidates!(list)

        {
          exploration: exploration.summary,
          candidates: stored.map { |candidate| candidate.slice("id", "prompt", "verdict", "missing_tools", "state") },
          review_url: "#{request.base_url}#{request.script_name}/explorations/#{exploration.id}"
        }
      rescue Exploration::InvalidCandidate, Exploration::CandidateLimitExceeded => e
        raise ToolError, e.message
      end

      # The external exploration exploration_id names, or a new one for the
      # project or evaluation the call names.
      def tool_exploration
        if (id = tool_argument(:exploration_id)).present?
          return owned(Exploration).find_by(id: id.to_s, source: "external") ||
              raise(ToolError, "No exploration #{id.to_s.truncate(32)} submitted from outside the dashboard was found")
        end

        attributes = { source: "external", status: "review", started_at: Time.current, finished_at: Time.current }
        if (project_id = tool_argument(:project_id)).present?
          project = owned(Project).find_by(id: project_id.to_s) or
            raise ToolError, "No project #{project_id.to_s.truncate(32)} was found"
          Exploration.build_for(project: project, **attributes)
        elsif tool_argument(:evaluation_id).present?
          evaluation = find_tool_evaluation!
          refuse_unexecutable_suite!(evaluation)
          Exploration.build_for(evaluation: evaluation, user: current_user, account: current_account, **attributes)
        else
          raise MCPController::McpError.new("Give project_id, evaluation_id or exploration_id", MCPController::JSONRPC_INVALID_PARAMS)
        end
      end

      def build_tool_evaluation(agent, name, attributes)
        judge_kind = tool_argument(:judge_kind).to_s.presence || "rules"
        criteria = tool_criteria
        criteria = EvaluationsController::DEFAULT_CRITERIA.deep_dup if criteria.empty? && judge_kind != "judge_defined"
        compare_models = tool_compare_models

        evaluation = Evaluation.new(
          agent: agent,
          name: name,
          judge_kind: judge_kind,
          judge_model: tool_argument(:judge_model).to_s.presence,
          criteria: criteria,
          config: compare_models.any? ? { "compare_models" => compare_models } : {}
        )
        attributes.each_with_index do |attrs, index|
          evaluation.scenarios.build(
            key: attrs["key"], prompt: attrs["prompt"], group: attrs["group"], notes: attrs["notes"],
            expectations: attrs["expectations"] || {}, position: index
          )
        end
        evaluation
      end

      # The scenarios the call gives, parsed as POST /api/evaluations parses
      # them; empty when it gives none. Generated keys skip +reserved_keys+.
      def tool_scenario_attributes(reserved_keys: [])
        list = tool_argument(:scenarios)
        text = tool_argument(:scenarios_text).to_s
        return [] if list.blank? && text.blank?

        source =
          if list.present?
            raise ToolError, "scenarios must be an array of scenario objects" unless list.is_a?(Array)

            list.map { |entry| entry.respond_to?(:to_unsafe_h) ? entry.to_unsafe_h : entry }.to_json
          else
            text
          end
        parsed = ActiveAgent::Evals::ScenarioParser.parse(
          source,
          include_production_only: boolean_argument(:include_production_only),
          reserved_keys: reserved_keys,
          key_prefix: tool_argument(:key_prefix).to_s
        )
        raise ToolError, "No scenarios matched the import. Check the text or the include_production_only selection." if parsed.empty?

        parsed.each { |attrs| refuse_oversized_scenario!(attrs) }
        refuse_oversized_batch!(parsed)
        parsed
      rescue ActiveAgent::Evals::ScenarioParser::ParseError => e
        raise ToolError, e.message
      end

      # Raises for a scenario whose key or group is longer than MAX_LABEL
      # characters, or whose prompt or notes are larger than a MySQL TEXT
      # column holds.
      def refuse_oversized_scenario!(attrs)
        label = attrs["key"].to_s.truncate(64)
        %w[key group].each do |field|
          next if attrs[field].to_s.length <= MAX_LABEL

          raise ToolError, "Scenario #{label}: #{field} is longer than #{MAX_LABEL} characters"
        end
        %w[prompt notes].each do |field|
          next if attrs[field].to_s.bytesize <= EvaluationReportImport::TEXT_BYTES

          raise ToolError, "Scenario #{label}: #{field} is larger than #{EvaluationReportImport::TEXT_BYTES} bytes"
        end
      end

      # Raises when the scenarios one call gives total more than the report
      # collector accepts in one report, measured as the JSON of the fields
      # a scenario stores.
      def refuse_oversized_batch!(parsed)
        bytes = parsed.sum { |attrs| attrs.slice("key", "group", "prompt", "notes", "expectations").to_json.bytesize }
        return if bytes <= EvaluationReportImport::MAX_BYTES

        raise ToolError, "The scenarios in one call may total #{EvaluationReportImport::MAX_BYTES / 1.megabyte} MiB and " \
                         "these total #{(bytes.to_f / 1.megabyte).round(1)} MiB; give them over several scenarios_merge calls"
      end

      def tool_criteria
        raw = tool_argument(:criteria)
        return [] if raw.blank?
        unless raw.is_a?(Array) && raw.all? { |criterion| criterion.respond_to?(:permit) }
          raise ToolError, "criteria must be an array of { key, type, config } objects"
        end

        raw.map do |criterion|
          criterion.permit(:key, :type, config: {}).to_h.tap do |c|
            c["key"] = c["key"].presence || c["type"]
            c["config"] ||= {}
          end
        end
      end

      def tool_compare_models
        models = tool_argument(:compare_models)
        models = models.to_s.split(",") unless models.is_a?(Array)
        models.map(&:to_s).map(&:strip).reject(&:blank?)
      end

      # Raises unless the key's user may change +evaluation+'s scenarios. With
      # a permission checker set, a multi-tenant key that records no user is
      # refused; with none, every key may (ActionAgent.permitted?).
      def authorize_scenario_write!(evaluation)
        return if ActionAgent.permitted?(current_user, :replace_scenarios, evaluation)

        raise MCPController::McpError.new(
          "This key's user may not change evaluation scenarios (replace_scenarios)", MCPController::JSONRPC_FORBIDDEN
        )
      end

      # Raises for a suite that could never run: its agent is observed and
      # no host adapter replays it, the case evaluations_run refuses.
      def refuse_unexecutable_suite!(evaluation)
        raise ToolError, OBSERVED_AGENT_REFUSAL if unexecutable_scenario_run?(evaluation)
      end

      # Checked in the order Api::EvaluationsController#run checks a request:
      # the execution switch, an executable agent, the execution quota, then
      # the sandbox. Only a scenario suite executes the agent, so a sampling
      # run passes the first three. Each replay counts one execution as it
      # runs (ScenarioEvaluationRunner), so starting the run records none.
      def evaluations_run_tool
        evaluation = find_tool_evaluation!
        if evaluation.scenario_suite?
          raise MCPController::McpError.new("Agent execution is disabled on this dashboard") unless ActionAgent.execution_enabled?
          raise ToolError, OBSERVED_AGENT_REFUSAL if unexecutable_scenario_run?(evaluation)
          if (denial = ActionAgent.quota_denial(current_owner, :execution)).present?
            raise MCPController::McpError.new(denial.is_a?(Hash) ? denial[:message] || denial["message"] : denial)
          end
        end

        selection = evaluation_run_selection(tool_arguments)
        if (sandbox = evaluation_run_sandbox(evaluation, tool_argument(:sandbox_id).presence))
          selection[:sandbox_id] = sandbox.session_id
        end
        run = start_evaluation_run(evaluation, selection)

        {
          evaluation: { id: evaluation.id, name: evaluation.name },
          run: EvaluationSerializer.run_summary(run, number: EvaluationSerializer.run_number(evaluation, run))
            .merge(selection: run.selection, error_message: run.error_message),
          background: evaluation.scenario_suite?
        }
      end

      def evaluation_runs_get_tool
        evaluation = find_tool_evaluation!
        run = find_tool_run!(evaluation, tool_argument(:run_id), label: "run_id")
        limit = integer_argument(:limit, default: RESULT_LIMIT, min: 1, max: MAX_RESULT_LIMIT)

        results = run.scenario_results.includes(:scenario, :agent_run).joins(:scenario)
          .order(EvaluationScenario.arel_table[:position], EvaluationScenario.arel_table[:id], :model)
        results = results.where(status: %i[failed errored]) if boolean_argument(:failed_only)
        total = results.count
        page = results.limit(limit).to_a
        recorded = recorded_trace_ids(page.filter_map { |result| result.agent_run&.trace_id })
        rows = page.map { |result| result_row(result, recorded) }

        {
          evaluation: { id: evaluation.id, name: evaluation.name, agent: evaluation.agent.slug },
          run: EvaluationSerializer.run(run, number: EvaluationSerializer.run_number(evaluation, run)),
          fix_items: PayloadBounds.bound(EvaluationSerializer.fix_items(run, links: dashboard_links(run)), max_string: MAX_STRING),
          results: rows.map { |row| PayloadBounds.bound(row, max_string: MAX_STRING, max_items: 20) },
          results_total: total,
          results_omitted: [ total - rows.size, 0 ].max
        }
      end

      def evaluation_runs_compare_tool
        evaluation = find_tool_evaluation!
        base_id = tool_argument(:base_run_id)
        head_id = tool_argument(:head_run_id)
        head = find_tool_run!(evaluation, head_id, label: "head_run_id")
        base =
          if base_id.present?
            find_tool_run!(evaluation, base_id, label: "base_run_id")
          else
            evaluation.evaluation_runs.where("created_at < ? OR (created_at = ? AND id < ?)", head.created_at, head.created_at, head.id)
              .recent.first or raise ToolError, "Run #{head.id} is the evaluation's first run; there is nothing to compare it with"
          end

        base_rows = comparison_rows(base)
        head_rows = comparison_rows(head)
        changes = (base_rows.keys | head_rows.keys).filter_map do |key|
          before = base_rows[key]
          after = head_rows[key]
          change = comparison_change(before, after)
          next if change == "unchanged_pass"

          { scenario_key: key[0], model: key[1], trial: key[2], change: change, before: before&.status, after: after&.status,
            fault: after&.fault, result_id: after&.id }
        end

        {
          evaluation: { id: evaluation.id, name: evaluation.name },
          base_run: EvaluationSerializer.run_summary(base, number: EvaluationSerializer.run_number(evaluation, base)),
          head_run: EvaluationSerializer.run_summary(head, number: EvaluationSerializer.run_number(evaluation, head)),
          counts: changes.group_by { |change| change[:change] }.transform_values(&:size),
          changes: PayloadBounds.bound(changes, max_items: MAX_RESULT_LIMIT)
        }
      end

      def traces_search_tool
        window = integer_argument(:since_minutes, default: TRACE_WINDOW_MINUTES, min: 1, max: MAX_TRACE_WINDOW_MINUTES)
        limit = integer_argument(:limit, default: TRACE_LIMIT, min: 1, max: MAX_TRACE_LIMIT)
        model = ActionAgent.trace_model

        scope = owned_traces.for_date_range(window.minutes.ago, Time.current)
        if (agent = tool_argument(:agent).presence)
          by_slug = owner_agents.find_by(slug: agent.to_s)
          scope = by_slug ? scope.where(agent_id: by_slug.id).or(scope.for_agent(agent.to_s)) : scope.for_agent(agent.to_s)
        end
        scope = scope.for_service(tool_argument(:service).to_s) if tool_argument(:service).present?
        case tool_argument(:status).to_s.downcase
        when "error" then scope = scope.with_errors
        when "ok" then scope = scope.where.not(status: model::STATUS_ERROR)
        end
        if (min_tokens = integer_argument(:min_tokens, default: nil))
          table = model.quoted_table_name
          scope = scope.where(
            "COALESCE(#{table}.total_input_tokens, 0) + COALESCE(#{table}.total_output_tokens, 0) >= ?", min_tokens
          )
        end
        if (min_duration = integer_argument(:min_duration_ms, default: nil))
          scope = scope.where(model.arel_table[:total_duration_ms].gteq(min_duration))
        end

        traces = scope.recent.limit(limit + 1).to_a

        {
          traces: traces.first(limit).map { |trace| PayloadBounds.bound(TelemetryTraceSerializer.row(trace), max_string: MAX_STRING) },
          truncated: traces.size > limit,
          window_minutes: window
        }
      end

      def evaluations_calibration_tool
        evaluation = find_tool_evaluation!
        report = JudgeCalibration.report(evaluation, owned_traces)
        { evaluation: { id: evaluation.id, name: evaluation.name }, calibration: PayloadBounds.bound(report, max_string: MAX_STRING) }
      end

      def evaluations_calibrate_tool
        evaluation = find_tool_evaluation!
        JudgeCalibration.start!(
          evaluation,
          limit: integer_argument(:limit, default: JudgeCalibration::DEFAULT_LIMIT, min: 1, max: JudgeCalibration::MAX_LIMIT),
          days: integer_argument(:days, default: JudgeCalibration::DEFAULT_WINDOW_DAYS, min: 1, max: JudgeCalibration::MAX_WINDOW_DAYS)
        )
        { evaluation: { id: evaluation.id, name: evaluation.name }, calibration: JudgeCalibration.report(evaluation.reload, owned_traces) }
      rescue JudgeCalibration::Refused => e
        raise ToolError, e.message
      end

      def traces_attention_tool
        window = integer_argument(:since_minutes, default: FeedbacksController::DEFAULT_ATTENTION_MINUTES, min: 1,
          max: FeedbacksController::MAX_ATTENTION_MINUTES)
        limit = integer_argument(:limit, default: TRACE_LIMIT, min: 1, max: MAX_TRACE_LIMIT)
        scope = owned_traces
        if (slug = tool_argument(:agent).presence)
          agent = owner_agents.find_by(slug: slug.to_s) or raise ToolError, "No agent #{slug.to_s.truncate(64)} was found"
          scope = agent.telemetry_traces(scope)
        end

        to = Time.current
        report = FeedbackAttention.new(scope, from: to - window.minutes, to: to, limit: limit).as_json
        PayloadBounds.bound(report, max_string: MAX_STRING).merge(window_minutes: window)
      end

      def traces_get_tool
        trace = find_tool_trace!
        detail = TelemetryTraceSerializer.detail(trace)
        spans = detail.delete(:spans)
        failed_spans = spans.select { |span| span[:error] }.map do |span|
          span.slice(:span_id, :name, :type).merge(message: span.dig(:attributes, "error.message"))
        end

        payload = detail.merge(
          tool_calls: trace.tool_usage,
          failed_spans: failed_spans,
          spans: spans.first(MAX_TRACE_SPANS),
          spans_total: spans.size,
          spans_omitted: [ spans.size - MAX_TRACE_SPANS, 0 ].max
        )
        PayloadBounds.bound(payload, max_string: MAX_STRING, max_items: MAX_TRACE_SPANS)
      end

      # The trace as Api::TracesController#create takes it, whole: the
      # stored trace's spans and resource attributes with the SDK that
      # reported it, so a POST of the result to another install's
      # <mount>/api/traces stores the same trace there (an install skips a
      # trace_id it already holds). Not bounded as traces_get bounds a trace,
      # since the point is a copy; the owner's credentials are masked from
      # it as from every tool's result.
      def traces_export_tool
        trace = find_tool_trace!

        {
          traces: [ {
            trace_id: trace.trace_id,
            service_name: trace.service_name,
            environment: trace.environment,
            timestamp: trace.timestamp&.iso8601(6),
            resource_attributes: trace.resource_attributes.presence || {},
            spans: Array(trace.spans)
          } ],
          sdk: trace.sdk_info.presence || {}
        }
      end

      # The trace `trace_id` names, looked up as Api::TraceReportsController#show
      # looks a trace up: the OpenTelemetry trace id, then a prefix of it,
      # then the record id.
      def find_tool_trace!
        id = tool_argument(:trace_id).to_s
        raise MCPController::McpError.new("Missing required argument: trace_id", MCPController::JSONRPC_INVALID_PARAMS) if id.blank?

        scope = owned_traces
        scope.find_by(trace_id: id) ||
          scope.where("trace_id LIKE ?", "#{ActionAgent.trace_model.sanitize_sql_like(id)}%").first ||
          (id.match?(/\A\d+\z/) && scope.find_by(id: id)) or
          raise ToolError, "No trace #{id.truncate(64)} was found"
      end

      def input_requests_list_tool
        InputRequest.expire_overdue!(owner_input_requests)
        scope = owner_input_requests.pending.for_listing.includes(:subject).recent
        if (run_id = tool_argument(:run_id)).present?
          scope = scope.where(subject_type: AgentRun.polymorphic_name, subject_id: run_id.to_s)
        end
        limit = integer_argument(:limit, default: LIST_LIMIT, min: 1, max: MAX_LIST_LIMIT)

        { input_requests: scope.limit(limit).map { |request| InputRequestSerializer.call(request) } }
      end

      # Answered as the key's user, under the permission check the dashboard
      # applies.
      def input_requests_answer_tool
        id = tool_argument(:input_request_id)
        raise MCPController::McpError.new("Missing required argument: input_request_id", MCPController::JSONRPC_INVALID_PARAMS) if id.blank?
        raise MCPController::McpError.new("Agent execution is disabled on this dashboard") unless ActionAgent.execution_enabled?

        request = owner_input_requests.find_by(id: id.to_s) or raise ToolError, "No input request #{id.to_s.truncate(32)} was found"
        unless MCP_ANSWERABLE_KINDS.include?(request.kind)
          raise ToolError, "Input request #{request.id} is a #{request.kind} request, which is answered in the dashboard, " \
                           "not over MCP: open the run #{request.subject_id} there to answer it"
        end
        raise ToolError, "You do not have permission to answer input request #{request.id}" unless request.answerable_by?(current_user)

        begin
          request.answer!(tool_argument(:answer), user: current_user)
        rescue InputRequest::Conflict, InputRequest::InvalidAnswer => e
          raise ToolError, e.message
        end

        { input_request: InputRequestSerializer.call(request) }
      end

      # `trace_id` names the result's telemetry trace for traces_get, and is
      # nil when telemetry recorded none for the replay.
      def result_row(result, recorded_trace_ids)
        {
          id: result.id,
          scenario_key: result.evaluated_scenario["key"],
          group: result.evaluated_scenario["group"],
          prompt: result.evaluated_scenario["prompt"],
          model: result.model,
          status: result.status,
          score: result.score,
          fault: result.fault,
          recommendation: result.recommendation,
          diagnosis: result.evaluation_diagnosis,
          output: result.output,
          tool_calls: result.tool_calls,
          error_message: result.error_message,
          duration_ms: result.duration_ms,
          input_tokens: result.input_tokens,
          output_tokens: result.output_tokens,
          cost: result.cost&.to_f,
          agent_run_id: result.agent_run_id,
          trace_id: recorded_trace_ids.include?(result.agent_run&.trace_id) ? result.agent_run.trace_id : nil
        }
      end

      # The subset of +trace_ids+ the owner's telemetry holds.
      def recorded_trace_ids(trace_ids)
        return Set.new if trace_ids.empty?

        owned_traces.where(trace_id: trace_ids).pluck(:trace_id).to_set
      end

      # The run's results keyed by [scenario key, model].
      # Results by scenario key, model and trial: a run that replayed each
      # scenario several times compares trial by trial.
      def comparison_rows(run)
        run.scenario_results.includes(:scenario).index_by { |result| [ result.evaluated_scenario["key"], result.model, result.trial ] }
      end

      # One of: removed, added_pass, added_fail, unchanged_pass, regressed,
      # fixed, still_failing.
      def comparison_change(before, after)
        return "removed" if after.nil?
        EvaluationFixComparison.change(before, after)
      end

      # Fix item links at the facade's absolute mount, since a client has no
      # dashboard page to resolve a relative path against.
      def dashboard_links(run)
        run.report_links(mount: "#{request.base_url}#{request.script_name}")
      end

      def dashboard_evaluations
        Evaluation.joins(:agent).where(agent: owner_agents)
      end

      # The owner's scenario catalogs, as GET /api/scenario_catalogs lists them.
      def catalogs_list_tool
        catalogs = owned(ScenarioCatalog).ordered.includes(products: { sets: :scenarios }).limit(MAX_LIST_LIMIT)
        {
          catalogs: catalogs.map { |catalog| ScenarioCatalogSerializer.summary(catalog) },
          storage_available: ScenarioCatalog.attachments_available?
        }
      end

      # Imports a catalog document as POST /api/scenario_catalogs does: the
      # owner's agents and projects resolve the products' targets, and `mode`
      # is replace (the default) or merge, as there.
      def catalogs_import_tool
        document = catalog_document_argument!
        authorize_catalog_write!(ScenarioCatalog.new)
        catalog = catalog_import(document).call

        {
          catalog: ScenarioCatalogSerializer.summary(catalog),
          mode: catalog_mode_argument,
          products: catalog.products.map do |product|
            { key: product.key, agent: product.agent&.name, project_id: product.project_id,
              sets: product.sets.map { |set| { key: set.key, scenario_count: set.scenarios.size } } }
          end
        }
      rescue ScenarioCatalogImport::Invalid => e
        raise ToolError, e.message
      end

      # What catalogs_import of the document would change, as POST
      # /api/scenario_catalogs/preview answers it, writing nothing.
      def catalogs_preview_tool
        catalog_import(catalog_document_argument!).preview
      rescue ScenarioCatalogImport::Invalid => e
        raise ToolError, e.message
      end

      # The catalog's canonical document from its records, as GET
      # /api/scenario_catalogs/:id/export serves it, whole or narrowed to one
      # product or one set.
      def catalogs_export_tool
        catalog = find_tool_catalog!
        format = tool_argument(:format).to_s.presence || "yaml"
        raise ToolError, "format is yaml or json" unless %w[yaml json].include?(format)

        selection = {}
        product = set = nil
        if (product_key = tool_argument(:product).to_s.presence)
          product = catalog.products.find_by(key: product_key) ||
            raise(ToolError, "No product #{product_key.inspect} in catalog #{catalog.key}")
          if (set_key = tool_argument(:set).to_s.presence)
            set = product.sets.find_by(key: set_key) || raise(ToolError, "No set #{set_key.inspect} in product #{product.key}")
            selection[:set_ids] = [ set.id ]
          else
            selection[:product_ids] = [ product.id ]
          end
        elsif tool_argument(:set).present?
          raise ToolError, "set names a set of a product: give product too"
        end

        exported = catalog.export_catalog(**selection)
        {
          catalog: { id: catalog.id, key: catalog.key, name: catalog.name, digest: catalog.digest },
          product: product&.key,
          set: set&.key,
          format: format,
          digest: exported.digest,
          document: format == "json" ? JSON.pretty_generate(exported.to_h) : exported.to_yaml
        }
      end

      def catalog_import(document)
        ScenarioCatalogImport.new(
          owner: current_owner, document: document, name: tool_argument(:name).to_s.presence,
          source_kind: "api", agents: owner_agents, projects: owned(Project), mode: catalog_mode_argument
        )
      end

      def catalog_document_argument!
        document = required_tool_argument!(:document).to_s
        raise ToolError, "document is larger than #{ScenarioCatalog::MAX_BYTES} bytes" if document.bytesize > ScenarioCatalog::MAX_BYTES

        document
      end

      # replace unless the call says merge; ScenarioCatalogImport refuses
      # anything else.
      def catalog_mode_argument
        tool_argument(:mode).to_s.presence || "replace"
      end

      # The owner's catalog `catalog` names by key.
      def find_tool_catalog!
        key = required_tool_argument!(:catalog).to_s
        owned(ScenarioCatalog).find_by(key: key) || raise(ToolError, "No catalog #{key.inspect}; catalogs_list names them")
      end

      # An agent's versions as GET /api/agents/:id/versions lists them, each
      # with its diff from the version before, newest first.
      def agents_versions_tool
        agent = resolve_tool_agent!(required_tool_argument!(:agent))
        limit = integer_argument(:limit, default: LIST_LIMIT, min: 1, max: MAX_LIST_LIMIT)
        versions = agent.agent_versions.recent.limit(limit + 1).to_a

        {
          agent: { id: agent.id, slug: agent.slug, name: agent.name, version_count: agent.agent_versions.count },
          versions: versions.first(limit).map do |version|
            PayloadBounds.bound(AgentVersionSerializer.call(version, include_diff: true), max_string: MAX_STRING)
          end,
          truncated: versions.size > limit
        }
      end

      # Runs one set as POST /api/scenario_catalogs/:id/sets/:set_id/run
      # does, gated as evaluations_run is. A project's sandbox must already
      # be running: booting one is a dashboard action, not a tool's.
      def catalog_set_run_tool
        catalog = find_tool_catalog!
        product = catalog.products.find_by(key: required_tool_argument!(:product).to_s) ||
          raise(ToolError, "No product #{tool_argument(:product).inspect} in catalog #{catalog.key}")
        set = product.sets.find_by(key: required_tool_argument!(:set).to_s) ||
          raise(ToolError, "No set #{tool_argument(:set).inspect} in product #{product.key}")
        authorize_catalog_write!(catalog)

        project = tool_argument(:project_id).present? ? owned(Project).find_by(id: tool_argument(:project_id)) : nil
        raise ToolError, "No project #{tool_argument(:project_id)}" if tool_argument(:project_id).present? && project.nil?
        agent = tool_argument(:agent).present? ? resolve_tool_agent!(tool_argument(:agent)) : nil
        agent ||= project&.target_agent || product.target_agent(owner_agents)
        raise ToolError, "Choose the agent to run against (agent) or a project (project_id)" if agent.nil?
        raise ToolError, OBSERVED_AGENT_REFUSAL if agent.observed?
        raise MCPController::McpError.new("Agent execution is disabled on this dashboard") unless ActionAgent.execution_enabled?
        if (denial = ActionAgent.quota_denial(current_owner, :execution)).present?
          raise MCPController::McpError.new(denial.is_a?(Hash) ? denial[:message] || denial["message"] : denial)
        end
        if project && project.current_sandbox_session.nil?
          raise ToolError, "Project #{project.name} has no running sandbox: boot it on the dashboard first"
        end

        selection = evaluation_run_selection(tool_arguments).except(:scenario_ids, :group)
        run = set.run!(agent: agent, project: project, mount_url: "#{request.base_url}#{request.script_name}", **selection)

        {
          set: set.reload.summary,
          evaluation: { id: run.evaluation_id, name: run.evaluation.name },
          run: EvaluationSerializer.run_summary(run, number: EvaluationSerializer.run_number(run.evaluation, run))
            .merge(selection: run.selection),
          background: true
        }
      rescue ScenarioSet::NoAgent => e
        raise ToolError, e.message
      end

      def authorize_catalog_write!(catalog)
        return if ActionAgent.permitted?(current_user, :replace_scenarios, catalog)

        raise MCPController::McpError.new(
          "This key's user may not change scenario catalogs (replace_scenarios)", MCPController::JSONRPC_FORBIDDEN
        )
      end

      def find_tool_evaluation!
        id = required_tool_argument!(:evaluation_id)

        dashboard_evaluations.find_by(id: id.to_s) or raise ToolError, "No evaluation #{id.to_s.truncate(32)} was found"
      end

      # The evaluation's run +id+ names, or its latest run when +id+ is blank.
      def find_tool_run!(evaluation, id, label:)
        if id.blank?
          evaluation.evaluation_runs.recent.first or raise ToolError, "Evaluation #{evaluation.id} has not been run yet"
        else
          evaluation.evaluation_runs.find_by(id: id.to_s) or
            raise ToolError, "No run #{id.to_s.truncate(32)} of evaluation #{evaluation.id} was found (#{label})"
        end
      end

      def resolve_tool_agent!(value)
        agents = owner_agents
        agents.find_by(slug: value.to_s) || (value.to_s.match?(/\A\d+\z/) && agents.find_by(id: value.to_s)) or
          raise ToolError, "No agent #{value.to_s.truncate(64)} was found"
      end

      def tool_arguments
        @tool_arguments ||= begin
          arguments = params.dig(:params, :arguments)
          arguments.is_a?(ActionController::Parameters) ? arguments : ActionController::Parameters.new({})
        end
      end

      def tool_argument(name)
        tool_arguments[name]
      end

      # The argument, or a JSON-RPC invalid-params error when it is blank.
      def required_tool_argument!(name)
        value = tool_argument(name)
        raise MCPController::McpError.new("Missing required argument: #{name}", MCPController::JSONRPC_INVALID_PARAMS) if value.blank?

        value
      end

      # An integer argument clamped into [min, max], or +default+ when absent
      # or not a number.
      def integer_argument(name, default:, min: nil, max: nil)
        raw = tool_argument(name)
        value = raw.is_a?(Integer) || raw.to_s.match?(/\A-?\d+\z/) ? raw.to_i : default
        return value if value.nil?

        value = [ value, min ].max if min
        value = [ value, max ].min if max
        value
      end

      def boolean_argument(name)
        ActiveModel::Type::Boolean.new.cast(tool_argument(name)) == true
      end

      # Every credential the owner holds, masked out of each tool's output:
      # this key's token and the #owner_credentials (provider keys, the GitHub
      # token, runtime tokens, the owner's other API keys and ingest key),
      # plus every member's personal provider key, each checkout sandbox's
      # browser token, and the values of projects' secrets with their
      # encodings, which an app tool can echo into a recorded output. None of
      # them belongs in these payloads; this keeps one that leaked into a
      # recorded output or a trace from being handed on. A failed lookup
      # masks nothing rather than failing the call.
      def dashboard_tool_secrets
        @dashboard_tool_secrets ||= [
          @api_key&.token,
          *owner_credentials,
          *ProviderCredentials.secrets_for(current_owner, limit: SECRET_LOOKUP_LIMIT),
          *owned(SandboxSession).where.not(browser_token: nil).order(id: :desc).limit(SECRET_LOOKUP_LIMIT).pluck(:browser_token),
          *project_secret_values
        ].compact
      rescue StandardError => e
        Rails.logger.warn("[ActionAgent] MCP secret lookup failed: #{e.class}: #{e.message}")
        @dashboard_tool_secrets = [ @api_key&.token ].compact
      end

      # The owner's entered project secrets, with their encodings and a
      # sign-in secret's parts (ProjectSecret#scrub_parts); a secret that
      # uses the organization's key is masked as that provider key.
      # Empty on an install that has not run the projects migration, so the
      # other credentials are still masked there.
      def project_secret_values
        secrets = owned(ProjectSecret).where(source: "entered").order(id: :desc).limit(SECRET_LOOKUP_LIMIT)
        SecretScrubber.with_encodings(secrets.flat_map(&:scrub_parts))
      rescue StandardError => e
        Rails.logger.warn("[ActionAgent] MCP project secret lookup failed: #{e.class}")
        []
      end
    end
  end
end
