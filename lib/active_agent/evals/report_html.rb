# frozen_string_literal: true

require "cgi"

module ActiveAgent
  module Evals
    # Report#to_html: the run as one self-contained page on the dashboard's
    # design system (DesignTokens) — inline styles, no external assets — so a
    # run's outcome can be archived next to a CI run or handed to a teammate,
    # and so the dashboard can serve the same page for a persisted run.
    #
    # Its one inline script (COPY_SCRIPT) backs the "Copy as Markdown"
    # buttons: the whole report, the verdict, What to fix (for the model the
    # filter shows), each fix card and each scenario. The Markdown each copies
    # is ReportMarkdown's, embedded in a hidden textarea, so the page copies
    # exactly what the dashboard and the CLI write.
    #
    # It opens on the run's Overview (ReportOverview): the result in a
    # sentence, what was found, a bar per model and each scenario with the
    # reason behind its verdict. Under "Full details" comes the same
    # content as Report#to_markdown, laid out the way the dashboard's
    # Details view is: metadata chips and stat tiles, the MODELS panel with the judge's
    # pick and verdict, the SCENARIOS matrix, a per-scenario disclosure with
    # every answer, and WHAT TO FIX cards from Report#fix_items.
    module ReportHtml
      THEMES = %w[light dark].freeze
      ANSWER_LIMIT = 3_000
      ERROR_LIMIT = 500

      # @param theme [String, nil] "light" or "dark" pins the palette by putting
      #   `theme-light` / `theme-dark` on `<html>`; nil follows the viewer's
      #   `prefers-color-scheme`.
      def to_html(theme: nil)
        theme = theme.to_s.presence
        theme = nil unless THEMES.include?(theme)
        title = html_title

        <<~HTML
          <!doctype html>
          <html lang="en"#{%( class="theme-#{theme}") if theme}>
          <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>#{h(title)}</title>
          <style>
          #{html_styles}
          </style>
          </head>
          <body>
          <main class="page">
          #{html_overview_header(title)}
          #{html_overview}
          <details class="full">
          <summary>Full details<span>costs and timing, the model comparison, every answer and each fix with its actions</span></summary>
          <div class="full-body">
          #{html_header}
          #{html_stat_tiles}
          <section class="card">
          #{html_models_panel}
          #{html_matrix}
          #{html_details}
          #{html_fixes}
          #{html_footer}
          </section>
          </div>
          </details>
          </main>
          #{markdown_store("md-report", to_markdown)}
          <script>#{COPY_SCRIPT}</script>
          </body>
          </html>
        HTML
      end

      private

      def h(value)
        CGI.escapeHTML(value.to_s)
      end

      def plural(count, word)
        "#{count} #{count == 1 ? word : word.pluralize}"
      end

      def fault_name(fault)
        fault.to_s.tr("_", " ")
      end

      # ≥ 1.0 success, ≥ 0.7 warning, else error — the same thresholds the
      # dashboard colors every pass ratio with.
      def tone_for(ratio)
        if ratio >= 1.0
          "success"
        elsif ratio >= 0.7
          "warning"
        else
          "error"
        end
      end

      # "openrouter/meta-llama/llama-3.1-8b" → ["llama-3.1-8b", "openrouter/meta-llama"];
      # a bare label reads its provider from the spec.
      def split_label(spec)
        label = spec.label.to_s
        slash = label.rindex("/")
        return [ label, spec.provider.to_s ] if slash.nil? || slash.zero?

        [ label[(slash + 1)..], label[0...slash] ]
      end

      def short_name(spec)
        split_label(spec).first
      end

      def model_by_label(label)
        @models.find { |spec| spec.label == label } || ModelSpec.new(label: label, provider: "", model: label)
      end

      # The judge to name in the header chip and the footer: the judge that
      # ran, the label a rebuilt run recorded, or the rules that scored it.
      def judge_name
        @judge_label || @judge&.label || "rules"
      end

      # Who picked the best model, the way the dashboard's suite panel reads
      # it: the verdict's judge — unless that is only the framework's
      # pass-rate ranking, which is not a judge.
      def judged_by
        judge = verdict&.dig("judge").presence
        judge && judge != Report::PASS_RATE_JUDGE ? judge : judge_name
      end

      # Results per scenario, in run order.
      def scenario_cohorts
        @scenario_cohorts ||= @results.group_by { |result| result.scenario.key }.values
      end

      # Consecutive scenarios that share a group, in run order.
      def scenario_groups
        @scenario_groups ||= scenario_cohorts.chunk_while { |a, b| a.first.scenario.group == b.first.scenario.group }.to_a
      end

      def group_name(scenario)
        scenario.group_name.presence || scenario.group.presence
      end

      def anchor(scenario)
        "scenario-#{scenario.key.to_s.gsub(/[^\w-]+/, '-')}"
      end

      def fmt_k(value)
        n = value.to_f
        if n.abs >= 1_000_000
          format("%.1fM", n / 1_000_000)
        elsif n.abs >= 1_000
          format("%.1fK", n / 1_000)
        else
          n.round.to_s
        end
      end

      def fmt_ms(ms)
        return "—" if ms.nil?

        n = ms.to_f
        return "#{n.round}ms" if n < 1_000

        "#{format("%.#{n >= 10_000 ? 1 : 2}f", n / 1_000).sub(/\.?0+\z/, '')}s"
      end

      # "4.02s / 22.2s": a model's P50 and P95 latency; "—" when no replay
      # was timed.
      def fmt_percentiles(stats)
        return "—" if stats["p50_duration_ms"].nil?

        "#{fmt_ms(stats['p50_duration_ms'])} / #{fmt_ms(stats['p95_duration_ms'])}"
      end

      # Money reads "~$0.0243" when any part of it was estimated from tokens
      # × a model rate rather than reported (Format.money); the footer's
      # legend explains the mark once.
      def fmt_cost(value, estimated: false)
        Format.money(value, estimated: estimated)
      end

      # A 0..1 score as a whole percent, "—" when there is none.
      def fmt_score(value)
        Format.score(value)
      end

      # "14/16 · 88%" — a fraction always carries its percentage.
      def fmt_passes(passed, total)
        Format.passes(passed, total)
      end

      # Whether the page shows a "~" anywhere, so the footer carries the legend.
      def estimated_anywhere?
        run_costs["estimated"] || summary_by_model.values.any? { |stats| estimated_cost?(stats) }
      end

      # The tooltip of an estimated figure, worked out from the results it
      # sums: their tokens at the rate the first estimated one recorded.
      # Nothing for a reported figure.
      def cost_title_attr(results, estimated:)
        return "" unless estimated

        priced = results.select(&:estimated_cost?)
        rate = priced.filter_map(&:cost_rate).first
        title = Format.cost_title(
          input_tokens: priced.sum { |result| result.replay.input_tokens.to_i },
          output_tokens: priced.sum { |result| result.replay.output_tokens.to_i },
          rate: rate
        )
        %( title="#{h(title)}")
      end

      def results_for(label)
        @results.select { |result| result.label == label }
      end

      def judge_estimated?
        judge_usage&.dig("estimated") == true
      end

      # --- page ------------------------------------------------------------

      def html_title
        with_trials("Evaluation — #{plural(scenario_cohorts.size, 'scenario')} × #{plural(@models.size, 'model')}")
      end

      # +text+ with "3 trials per scenario" beside it when each scenario was
      # replayed more than once; +text+ alone otherwise.
      def with_trials(text)
        trials > 1 ? "#{text} · #{trials} trials per scenario" : text
      end

      def html_styles
        [
          DesignTokens.css(scope: ":root", color_scheme: "light"),
          "@media (prefers-color-scheme: dark) {",
          DesignTokens.css(scope: ":root:not(.theme-light)", tokens: DesignTokens::DARK, color_scheme: "dark"),
          "}",
          DesignTokens.css(scope: ":root.theme-dark", tokens: DesignTokens::DARK, color_scheme: "dark"),
          STYLES,
          ReportOverview::OVERVIEW_STYLES,
          ".ov-grid { grid-template-columns: minmax(220px, 1.7fr) minmax(170px, 1.2fr) repeat(#{@models.size}, minmax(118px, 0.6fr)); }",
          ".ov-inner { min-width: #{420 + 142 * @models.size}px; }",
          ".mx { grid-template-columns: minmax(240px, 1.6fr) 150px repeat(#{@models.size}, minmax(170px, 1fr)) 120px; }",
          # One rule per model: with that chip checked, hide every fix card
          # attributed to other models (cards attributed to none stay).
          *@models.each_index.map { |i| ".fix-section:has(input[value=\"m#{i}\"]:checked) .fix[data-models]:not([data-models~=\"m#{i}\"]) { display: none; }" },
          ".matrix .inner { min-width: #{520 + 185 * @models.size}px; }"
        ].join("\n")
      end

      # One chip per scalar metadata value — an array or a hash (the judge's
      # trace ids, say) is a record, not a label — then the release when the
      # report names one, and the judge with its calls and spend.
      def html_header
        chips = metadata_chips.map { |key, value| html_chip(key, value) }
        chips << html_chip("release", release_label) if release_label
        chips << html_chip("judge", judge_chip_text)

        %(<header><div class="chips">#{chips.join}</div></header>)
      end

      def html_chip(key, value)
        %(<span class="chip"><b>#{h(key)}</b>#{h(value)}</span>)
      end

      # The metadata worth a chip: scalar values, minus the judge's trace
      # ids, which the dashboard follows but nobody reads.
      def metadata_chips
        @metadata.to_h.reject { |key, value| key.to_s == "judge_trace_ids" || value.is_a?(Hash) || value.is_a?(Array) || value.nil? }
      end

      # "1a2b3c4d5e6f · abc1234", or the label the caller gave the release.
      def release_label
        return nil unless release

        release["label"].presence || [ release["digest"], release["revision"] ].compact_blank.join(" · ").presence
      end

      # "gpt-5 · 12 calls · ~$0.0315" when the judge spent anything.
      def judge_chip_text
        usage = judge_usage
        return judge_name unless usage

        parts = [ judge_name, plural(usage["calls"].to_i, "call") ]
        parts << fmt_cost(usage["cost"], estimated: judge_estimated?) if usage["cost"]
        parts.join(" · ")
      end

      def html_stat_tiles
        total = @results.size
        passed = @results.count(&:passed?)
        ratio = total.positive? ? passed.to_f / total : 0.0
        tiles = [
          html_tile("Scenario runs", total, with_trials("#{plural(scenario_cohorts.size, 'scenario')} × #{plural(@models.size, 'model')}")),
          html_tile("Pass rate", Format.percent(total.positive? ? ratio : nil), "#{passed}/#{total} passed", tone: tone_for(ratio)),
          html_tile("Open faults", total - passed, plural(fix_items.size, "fix item")),
          html_cost_tile,
          html_tile("Models", @models.size, models_subline)
        ]
        %(<section class="stats">#{tiles.join}</section>)
      end

      def html_tile(label, value, sub, tone: nil, title: nil)
        %(<div class="tile"#{%( title="#{h(title)}") if title}><div class="micro">#{h(label)}</div>) +
          %(<div class="value#{" tone-#{tone}" if tone}">#{h(value)}</div><div class="sub">#{h(sub)}</div></div>)
      end

      # The run's spend: agent plus judge, with the two apart underneath.
      # A run with nothing priced says so rather than showing a blank.
      def html_cost_tile
        costs = run_costs
        sub =
          if costs["total"].nil?
            "nothing priced"
          elsif judge_usage
            "agent #{fmt_cost(costs['cost'], estimated: costs['estimated'])} · judge #{fmt_cost(costs['judge_cost'], estimated: judge_estimated?)}"
          else
            "agent only · #{plural(costs['priced'], 'scenario run')} priced"
          end
        html_tile("Cost", fmt_cost(costs["total"], estimated: costs["estimated"]), sub)
      end

      def models_subline
        if comparing? && winner
          "judge's pick · #{short_name(model_by_label(winner))}"
        else
          @models.map { |spec| short_name(spec) }.join(" · ")
        end
      end

      # --- MODELS panel ----------------------------------------------------

      def html_models_panel
        blocks = summary_by_model.map { |label, stats| html_model_block(label, stats) }
        verdict_row = verdict ? %(<div class="verdict"><span class="micro sm">Verdict</span>#{h(verdict['rationale'])}</div>) : ""

        <<~PANEL
          <div class="panel">
          <div class="panel-head"><span class="micro">Models</span><span class="right">judged by #{h(judged_by)}</span>#{copy_button('md-verdict', title: 'Copy the verdict and the model comparison as Markdown')}</div>
          #{markdown_store('md-verdict', verdict_markdown)}
          #{html_comparison_table if comparing?}
          #{html_intervals}
          #{blocks.join}
          #{verdict_row}
          </div>
        PANEL
      end

      # The comparison read across: one row per model, best first (pass rate,
      # then mean score) — passed, mean score, average latency, average
      # tokens per scenario, cost (and per scenario), the judge's spend on
      # the cohort when a judge was asked, and the model's typical fault.
      # The blocks under it carry the same figures per model with bars and
      # every fault.
      def html_comparison_table
        rows = summary_by_model.sort_by do |label, stats|
          total = stats["scenarios"].to_i
          [ total.positive? ? -stats["passed"].to_f / total : 0.0, -(stats["avg_score"] || -1).to_f, @models.index(model_by_label(label)).to_i ]
        end
        judge_head = judge_usage ? %(<th class="num" title="What the judge spent scoring this model's answers">Judge</th>) : ""

        <<~TABLE
          <div class="compare"><table>
          <thead><tr><th>Model</th><th class="num">Passed</th><th class="num">Mean score</th><th class="num">Avg latency</th><th class="num" title="Median and 95th percentile latency, nearest rank">P50 / P95</th><th class="num" title="Average input + output tokens per scenario">Avg tokens</th><th class="num" title="Cohort spend, and per scenario">Cost</th>#{judge_head}<th class="fault">Typical fault</th></tr></thead>
          <tbody>#{rows.map { |label, stats| html_comparison_row(label, stats) }.join}</tbody>
          </table></div>
        TABLE
      end

      # The ranked interval plot under the comparison table (Report#comparison):
      # one row per model, best first, its pass rate a dot inside its interval
      # on a fixed 0-100% axis, so a narrow gap is not magnified, with the
      # figures written out beside it; then the conclusion and how the
      # intervals were computed. Nothing for a single model. The rows and the
      # axis share one grid (.iv-row is display: contents), so every track
      # spans the same width and a tick sits under the dots it names.
      def html_intervals
        return "" unless comparison

        method = comparison["method"]
        confidence = "#{(method['confidence'].to_f * 100).round}% CI"
        rows = comparison["ranking"].map { |label| html_interval_row(label, comparison["models"][label] || {}) }
        ticks = [ 0, 25, 50, 75, 100 ].map { |tick| %(<span class="iv-tick" style="left:#{tick}%">#{tick}%</span>) }

        <<~PLOT
          <div class="intervals">
          <div class="micro sm">Pass rate · #{h(confidence)}</div>
          #{rows.join}
          <div class="iv-row iv-axis" aria-hidden="true"><span></span><span class="iv-track">#{ticks.join}</span><span></span></div>
          <p class="iv-conclusion">#{h(comparison['conclusion'])}</p>
          <p class="iv-caption">#{h(confidence)} from #{h(Format.delimited(method['resamples']))} resamples of whole scenarios</p>
          </div>
        PLOT
      end

      def html_interval_row(label, stats)
        rate = stats["pass_rate"]
        low, high = stats["interval"]
        range = high ? %(<span class="iv-range" style="left:#{low}%;width:#{(high - low).round(1)}%"></span>) : ""
        point = rate ? %(<span class="iv-point" style="left:#{rate}%"></span>) : ""
        figures = "<b>#{rate ? "#{rate}%" : '—'}</b> #{high ? "#{low} to #{high}" : 'no interval'} · #{h(plural(stats['scenarios'].to_i, 'scenario'))}"

        %(<div class="iv-row"><span class="iv-name">#{h(short_name(model_by_label(label)))}</span>) +
          %(<span class="iv-track">#{range}#{point}</span><span class="iv-figures">#{figures}</span></div>\n)
      end

      def html_comparison_row(label, stats)
        short, provider = split_label(model_by_label(label))
        total = stats["scenarios"].to_i
        ratio = total.positive? ? stats["passed"].to_f / total : 0.0
        pick = comparing? && winner == label ? %(<span class="pick" title="picked by the judge">★ pick</span>) : ""
        per = ->(value) { value.nil? || total.zero? ? nil : value.to_f / total }
        avg_tokens = per.call(stats["input_tokens"].to_i + stats["output_tokens"].to_i)
        tokens_cell = avg_tokens ? h(fmt_k(avg_tokens.round)) : "—"
        tokens_title = avg_tokens ? %( title="#{per.call(stats['input_tokens']).to_f.round} in · #{per.call(stats['output_tokens']).to_f.round} out per scenario") : ""
        per_cost = cost_per_priced(stats)
        estimated = estimated_cost?(stats)
        cost_cell = h(fmt_cost(stats["cost"], estimated: estimated))
        cost_cell += "<span class=\"per\">#{h(fmt_cost(per_cost, estimated: estimated))}/scenario</span>" if per_cost
        judge_cell = judge_usage ? %(<td class="num">#{html_judge_cost(stats)}</td>) : ""

        <<~ROW
          <tr>
          <td class="model-cell"><span class="name">#{h(short)}</span>#{pick}<span class="provider">#{h(provider)}</span></td>
          <td class="num ratio tone-#{tone_for(ratio)}">#{h(fmt_passes(stats['passed'], total))}</td>
          <td class="num">#{h(fmt_score(stats['avg_score']))}</td>
          <td class="num">#{h(fmt_ms(stats['avg_duration_ms']))}</td>
          <td class="num">#{h(fmt_percentiles(stats))}</td>
          <td class="num"#{tokens_title}>#{tokens_cell}</td>
          <td class="num"#{cost_title_attr(results_for(label), estimated: estimated)}>#{cost_cell}</td>
          #{judge_cell}<td class="fault">#{typical_fault_text(label, stats)}</td>
          </tr>
        ROW
      end

      # "~$0.0030<span class="per">3 calls</span>" — the judge's spend on a
      # model's answers; "—" when it was not asked about them.
      def html_judge_cost(stats)
        calls = stats["judge_calls"].to_i
        return "—" if stats["judge_cost"].nil? && calls.zero?

        h(fmt_cost(stats["judge_cost"], estimated: judge_estimated?)) + %(<span class="per">#{h(plural(calls, 'call'))}</span>)
      end

      # "missing content ×2 · refund_window: The answer is missing expected
      # content: 30." — the model's most frequent fault, and the diagnosis of
      # the first result that carries it; "no faults" for a clean cohort.
      def typical_fault_text(label, stats)
        tally = stats["faults"] || {}
        return %(<span class="clean">no faults</span>) if tally.empty?

        mine = @results.select { |result| result.label == label }
        example_of = ->(fault) { mine.find { |result| result.fault == fault } }
        # Most frequent first; between equals, a fault a result can explain,
        # then a specific fault over the judge's catch-all, then the name.
        fault, count = tally.min_by { |name, n| [ -n, example_of.call(name) ? 0 : 1, name == "low_quality" ? 1 : 0, name ] }
        example = example_of.call(fault)
        head = "#{fault_name(fault)} ×#{count}"
        return h(head) unless example&.summary.present?

        detail = "#{example.scenario.key}: #{example.summary}"
        detail = "#{detail[0, 119]}…" if detail.length > 120
        "#{h(head)} <span class=\"detail\">· #{h(detail)}</span>"
      end

      def html_model_block(label, stats)
        short, provider = split_label(model_by_label(label))
        total = stats["scenarios"]
        ratio = total.positive? ? stats["passed"].to_f / total : 0.0
        tone = tone_for(ratio)
        pick = comparing? && winner == label ? %(<span class="badge info xs">judge's pick</span>) : ""
        faults = stats["faults"].map { |fault, count| %(<span class="badge error">#{h(fault_name(fault))} ×#{count}</span>) }
        faults_html = faults.any? ? faults.join : %(<span class="clean">[+] no faults</span>)

        estimated = estimated_cost?(stats)
        judge_line = ""
        if stats["judge_cost"] || stats["judge_calls"].to_i.positive?
          judge_line = %(<span>judge <b>#{h(fmt_cost(stats['judge_cost'], estimated: judge_estimated?))}</b> · #{h(plural(stats['judge_calls'].to_i, 'call'))}</span>)
        end

        <<~BLOCK
          <div class="model">
          <div class="line"><span class="name">#{h(short)}</span><span class="provider">#{h(provider)}</span>#{pick}<span class="pass"><span class="bar bar-#{tone}"><span style="width:#{(ratio * 100).round}%"></span></span><span class="ratio tone-#{tone}">#{h(fmt_passes(stats['passed'], total))}</span></span></div>
          <div class="stats-line"><span>score <b>#{h(fmt_score(stats['avg_score']))}</b></span><span>latency <b>#{h(fmt_ms(stats['avg_duration_ms']))}</b></span><span>p50 / p95 <b>#{h(fmt_percentiles(stats))}</b></span><span class="tok"><span class="in">in</span> #{h(fmt_k(stats['input_tokens']))} · <span class="out">out</span> #{h(fmt_k(stats['output_tokens']))}</span><span#{cost_title_attr(results_for(label), estimated: estimated)}>cost <b>#{h(fmt_cost(stats['cost'], estimated: estimated))}</b></span>#{judge_line}</div>
          <div class="faults">#{faults_html}</div>
          </div>
        BLOCK
      end

      # --- SCENARIOS matrix ------------------------------------------------

      def html_matrix
        columns = @models.map do |spec|
          short, provider = split_label(spec)
          %(<span class="col"><span class="name">#{h(short)}</span><span class="provider">#{h(provider)}</span></span>)
        end
        rows = [ %(<div class="mx head"><span class="micro sm">Scenario</span><span class="micro sm">Expects</span>#{columns.join}<span class="micro sm cost-head" title="What the scenario cost across every model, and what judging it cost">Cost</span></div>) ]
        scenario_groups.each do |cohorts|
          rows << html_group_row(cohorts) if group_name(cohorts.first.first.scenario)
          cohorts.each { |cohort| rows << html_scenario_row(cohort) }
        end
        groups = scenario_groups.count { |cohorts| group_name(cohorts.first.first.scenario) }
        meta = plural(scenario_cohorts.size, "scenario")
        meta += " in #{plural(groups, 'group')}" if groups.positive?

        <<~MATRIX
          <section class="section">
          <div class="section-head"><span class="micro">Scenarios</span><span class="meta">#{h(with_trials(meta))}</span></div>
          <div class="matrix"><div class="inner">#{rows.join}</div></div>
          </section>
        MATRIX
      end

      # A group's row: each model's passes over every replay of the row's
      # scenarios, toned against the group's bar when the suite declared one —
      # the row's own pass rate at or above it green, below it red, an ungated
      # group plain, with the bar as the tooltip — and otherwise green when
      # every replay passed and red when none did. A row with a group name but
      # no group key has no bar to read.
      def html_group_row(cohorts)
        scenario = cohorts.first.first.scenario
        name = group_name(scenario)
        gated = pass_thresholds && scenario.group.present?
        gates_by_label = gated ? gates.select { |gate| gate.group == scenario.group }.index_by(&:label) : {}
        passes = @models.map do |spec|
          results = cohorts.flat_map { |cohort| cohort.select { |result| result.label == spec.label } }
          next %(<span class="group-pass">—</span>) if results.empty?

          passed = results.count(&:passed?)
          tone, title = html_group_tone(passed, results.size, gates_by_label[spec.label])
          %(<span class="group-pass#{tone}"#{title}>#{h(fmt_passes(passed, results.size))} passed</span>)
        end
        %(<div class="mx group"><span class="group-name">#{h(name)}</span>) +
          %(<span class="count">#{h(plural(cohorts.size, 'scenario'))}</span>#{passes.join}#{html_group_cost(cohorts)}</div>)
      end

      # [tone class, title attribute] for a group-pass span: the row's own
      # counts against its gate's bar when there is one, so a group split
      # across the run tones each row by what that row shows; else from the
      # counts alone, with no title.
      def html_group_tone(passed, total, gate)
        if gate
          tone = gate.gated ? (passed.to_f / total >= gate.min_pass_rate ? " text-success" : " text-error") : ""
          [ tone, %( title="#{h(gate.gated ? "pass rate ≥ #{Format.percent(gate.min_pass_rate)}" : 'not gated')}") ]
        elsif passed == total then [ " text-success", "" ]
        elsif passed.zero? then [ " text-error", "" ]
        else [ "", "" ]
        end
      end

      # The group's subtotal — its scenarios' costs summed, judge apart — in
      # the trailing column, so the grid stays aligned under a group row.
      def html_group_cost(cohorts)
        costs = cohorts.map { |cohort| scenario_costs[cohort.first.scenario.key] }.compact
        agent = costs.filter_map { |entry| entry["cost"] }
        judge = costs.filter_map { |entry| entry["judge_cost"] }
        estimated = costs.any? { |entry| entry["estimated"] }
        return %(<span class="cost"><span class="muted">—</span></span>) if agent.empty? && judge.empty?

        html_cost_block(agent.any? ? agent.sum : nil, judge.any? ? judge.sum : nil, estimated: estimated)
      end

      # "<b>~$0.0243</b><span class="judge">judge ~$0.0015</span>" — a
      # scenario's (or group's) spend across every model.
      def html_cost_block(cost, judge_cost, estimated:)
        judge = judge_cost ? %(<span class="judge">judge #{h(fmt_cost(judge_cost, estimated: estimated))}</span>) : ""
        %(<span class="cost"><b>#{h(fmt_cost(cost, estimated: estimated))}</b>#{judge}</span>)
      end

      def html_scenario_row(cohort)
        scenario = cohort.first.scenario
        expects = scenario.expected_tools.map { |tool| %(<span class="expect">#{h(tool)}</span>) }.join
        cells = @models.map do |spec|
          mine = cohort.select { |candidate| candidate.label == spec.label }.sort_by(&:trial)
          if mine.empty? then %(<div class="cell"><div class="top"><span class="muted">—</span></div></div>)
          elsif mine.one? then html_result_cell(mine.first)
          else html_trials_cell(mine)
          end
        end
        costs = scenario_costs[scenario.key] || {}
        total_cell = if costs["cost"].nil? && costs["judge_cost"].nil?
          %(<span class="cost"><span class="muted">—</span></span>)
        else
          html_cost_block(costs["cost"], costs["judge_cost"], estimated: costs["estimated"])
        end
        %(<div class="mx"><div><div class="key"><a href="##{h(anchor(scenario))}">#{h(scenario.key)}</a></div>) +
          %(<div class="prompt">#{h(scenario.prompt)}</div></div><div class="expects">#{expects}</div>#{cells.join}#{total_cell}</div>)
      end

      def html_result_cell(result)
        tone = result.passed? ? "success" : "error"
        glyph = result.passed? ? "[+]" : "[!]"
        fault = result.fault ? %(<span class="f">#{h(fault_name(result.fault))}</span>) : ""
        %(<div class="cell"><div class="top"><span class="g tone-#{tone}">#{glyph}</span>) +
          %(<span class="s tone-#{tone}">#{h(fmt_score(result.score))}</span>#{fault}</div>) +
          %(<div class="calls">#{html_calls(result, empty: 'no tools called')}</div>#{html_cell_cost(result)}</div>)
      end

      # The cell of a scenario replayed more than once under one model: how
      # many replays passed, one line per trial (its number, the glyph, the
      # score and the fault), and what the replays cost together.
      def html_trials_cell(results)
        passed = results.count(&:passed?)
        tone =
          if passed == results.size then " tone-success"
          elsif passed.zero? then " tone-error"
          else ""
          end
        lines = results.map do |result|
          glyph_tone = result.passed? ? "success" : "error"
          fault = result.fault ? %(<span class="f">#{h(fault_name(result.fault))}</span>) : ""
          %(<div class="top trial"><span class="muted">#{result.trial}</span><span class="g tone-#{glyph_tone}">#{result.passed? ? '[+]' : '[!]'}</span>) +
            %(<span class="s tone-#{glyph_tone}">#{h(fmt_score(result.score))}</span>#{fault}</div>)
        end
        %(<div class="cell"><div class="top"><span class="s#{tone}">#{h(fmt_passes(passed, results.size))} passed</span></div>) +
          %(#{lines.join}#{html_trials_cost(results)}</div>)
      end

      # "~$0.0243 · judge ~$0.0015" under a cell: what this answer cost and
      # what judging it cost. A result with no cost at all shows no line.
      def html_cell_cost(result)
        text = result_cost_text(result)
        return "" if text.nil?

        %(<div class="cost-line"#{cost_title_attr([ result ], estimated: result.estimated_cost?)}>#{h(text)}</div>)
      end

      # The cost line under a trials cell: the replays' costs summed, the
      # judge's apart. The sum reads as an estimate when any replay's cost
      # is one, or when a replay went unpriced (a lower bound), and shows its
      # working in a tooltip only when a replay was priced from tokens.
      # Nothing when no replay carried a cost.
      def html_trials_cost(results)
        costs = results.filter_map { |result| result.replay.cost }
        judge_costs = results.filter_map { |result| result.judge_usage&.dig("cost") }
        return "" if costs.empty? && judge_costs.empty?

        priced_from_tokens = results.any?(&:estimated_cost?)
        estimated = priced_from_tokens || (costs.any? && costs.size < results.size)
        parts = [ fmt_cost(costs.any? ? costs.sum : nil, estimated: estimated) ]
        if judge_costs.any?
          parts << "judge #{fmt_cost(judge_costs.sum, estimated: results.any? { |result| estimated_usage?(result.judge_usage) })}"
        end
        %(<div class="cost-line"#{cost_title_attr(results, estimated: priced_from_tokens)}>#{h(parts.join(' · '))}</div>)
      end

      def result_cost_text(result)
        judge_cost = result.judge_usage&.dig("cost")
        return nil if result.replay.cost.nil? && judge_cost.nil?

        parts = [ fmt_cost(result.replay.cost, estimated: result.estimated_cost?) ]
        parts << "judge #{fmt_cost(judge_cost, estimated: estimated_usage?(result.judge_usage))}" if judge_cost
        parts.join(" · ")
      end

      def html_calls(result, empty:)
        calls = tool_call_labels(result)
        return %(<span>#{h(empty)}</span>) if calls.empty?

        calls.map { |label, kind| %(<span#{%( class="#{kind}") if kind}>#{h(label)}</span>) }.join
      end

      # One [label, css class] per distinct call: a call of an expected tool
      # is a hit, an errored call carries ` ✗`, repeats carry ` ×k`.
      def tool_call_labels(result)
        expected = result.scenario.expected_tools
        result.replay.tool_calls.group_by { |call| [ call["name"].to_s, call["error"] ? true : false ] }.map do |(name, errored), calls|
          label = name.dup
          label << " ✗" if errored
          label << " ×#{calls.size}" if calls.size > 1
          kind = errored ? "call-err" : (expected.include?(name) ? "call-hit" : nil)
          [ label, kind ]
        end
      end

      # --- per-scenario details --------------------------------------------

      def html_details
        return "" if scenario_cohorts.empty?

        <<~DETAILS
          <section class="section">
          <div class="section-head"><span class="micro">Details</span><span class="meta">answers and tool calls per scenario</span></div>
          <div class="details">#{scenario_cohorts.map { |cohort| html_scenario_details(cohort) }.join}</div>
          </section>
        DETAILS
      end

      def html_scenario_details(cohort)
        scenario = cohort.first.scenario
        expects = scenario.expected_tools.any? ? %(<span class="exp">expects <b>#{h(scenario.expected_tools.join(' or '))}</b></span>) : ""
        labels = @models.map(&:label)
        # A model that replayed the scenario more than once numbers its cards.
        repeated = cohort.map(&:label).tally.select { |_label, count| count > 1 }
        cards = cohort.sort_by { |result| [ labels.index(result.label) || labels.size, result.trial ] }
                      .map { |result| html_result_card(result, numbered: repeated.key?(result.label)) }
        md_id = "md-#{anchor(scenario)}"

        <<~BLOCK
          <div id="#{h(anchor(scenario))}">
          <details>
          <summary><span class="chev">&gt;</span><span class="key">#{h(scenario.key)}</span><span class="prompt">#{h(scenario.prompt)}</span>#{expects}</summary>
          <div class="drill">#{cards.join}<div class="drill-copy">#{copy_button(md_id, title: "Copy #{scenario.key} as Markdown")}#{markdown_store(md_id, scenario_markdown(scenario.key, answer_limit: ANSWER_LIMIT))}</div></div>
          </details>
          </div>
        BLOCK
      end

      # +numbered+ names the card's trial, for a model with several cards on
      # one scenario.
      def html_result_card(result, numbered: false)
        short, = split_label(result.spec)
        trial = numbered ? %(<span class="micro sm">trial #{result.trial}</span>) : ""
        status =
          if result.passed? then %(<span class="badge success">passed · #{h(fmt_score(result.score))}</span>)
          elsif result.errored? then %(<span class="badge error">errored</span>)
          else %(<span class="badge error">failed · #{h(fmt_score(result.score))}</span>)
          end
        fault = result.fault ? %(<div class="fault-box"><b>[!] #{h(fault_name(result.fault))}</b> — #{h(result.summary)} #{h(result.recommendation)}</div>) : ""
        error = result.replay.error ? %(<div class="error-line">Error: #{h(result.replay.error.to_s.truncate(ERROR_LIMIT))}</div>) : ""
        answer =
          if result.replay.answer.present?
            %(<div class="answer">#{h(result.replay.answer.to_s.truncate(ANSWER_LIMIT))}</div>)
          else
            %(<div class="no-answer">answer not retained for this run</div>)
          end

        <<~CARD
          <div class="result">
          <div class="head"><span class="name">#{h(short)}</span>#{trial}#{status}<span class="meta">#{h(result_meta(result))}</span></div>
          <div class="body"><div class="tools-line"><span class="micro sm">Tools</span>#{html_calls(result, empty: 'none called')}</div>#{fault}#{error}#{answer}</div>
          </div>
        CARD
      end

      def result_meta(result)
        replay = result.replay
        [
          replay.duration_ms && fmt_ms(replay.duration_ms),
          replay.total_tokens.positive? ? "#{fmt_k(replay.total_tokens)} tokens" : nil,
          result_cost_text(result)
        ].compact.join(" · ")
      end

      # --- WHAT TO FIX -----------------------------------------------------

      # The section stands even for a run with nothing to fix — the dashboard
      # keeps it too, so a clean run reads as clean rather than as a page
      # missing a section. A report over no results at all has nothing to say.
      def html_fixes
        return "" if @results.empty?

        items = fix_items
        faulted = @results.reject(&:passed?)
        meta = "#{plural(items.size, 'item')} · #{plural(faulted.size, 'fault')} across " \
               "#{plural(faulted.map { |result| result.scenario.key }.uniq.size, 'scenario')}"
        body =
          if items.any?
            %(<div class="fixes">#{items.each_with_index.map { |item, index| html_fix_card(item, index) }.join}</div>)
          else
            %(<div class="nothing">[+] nothing to fix</div>)
          end

        <<~FIXES
          <section class="section fix-section" aria-label="Recommendations">
          <div class="section-head"><span class="micro">What to fix</span><span class="meta">#{h(meta)}</span>#{copy_button('md-fixes', model_filtered: comparing? && items.any?, title: 'Copy What to fix as Markdown, for the model the filter shows')}</div>
          #{markdown_store('md-fixes', fix_items_markdown)}
          #{@models.each_index.map { |index| markdown_store("md-fixes-m#{index}", fix_items_markdown(model: @models[index].label)) }.join if comparing? && items.any?}
          #{html_fix_filter(items) if comparing? && items.any?}
          #{body}
          </section>
        FIXES
      end

      # A model filter for the fix cards — a fault one model keeps making is
      # that model's to fix, so the list narrows to what was attributed to
      # it. Radio chips and stylesheet rules alone (the page carries no
      # script): each card names its models in data-models, and a checked
      # model hides every card that does not name it. Cards attributed to no
      # model (an older run) stay under every filter.
      def html_fix_filter(items)
        chips = [ %(<label class="chip pick-model"><input type="radio" name="fix-model" value="all" checked><span>all models #{items.size}</span></label>) ]
        @models.each_with_index do |spec, index|
          count = items.count { |item| Array(item["models"]).empty? || item["models"].include?(spec.label) }
          chips << %(<label class="chip pick-model"><input type="radio" name="fix-model" value="m#{index}"><span>#{h(short_name(spec))} #{count}</span></label>)
        end
        %(<div class="fix-filter"><span class="micro sm">for</span>#{chips.join}</div>)
      end

      def fix_model_tokens(item)
        labels = Array(item["models"])
        return "" if labels.empty?

        labels.filter_map { |label| (index = @models.index(model_by_label(label))) && "m#{index}" }.join(" ")
      end

      def html_fix_card(item, index)
        tone = item["kind"] == "instruction" ? "info" : "error"
        glyph = tone == "info" ? "[i]" : "[!]"
        title = fault_name(item["fault"]) + (item["count"].to_i > 1 ? " ×#{item['count']}" : "")

        parts = [ %(<div class="head"><span class="glyph tone-#{tone}">#{glyph}</span>) +
                  %(<span class="badge #{tone}">#{h(title)}</span><span class="scope">#{h(fix_scope(item))}</span></div>) ]
        parts << %(<p>#{h(item['recommendation'])}</p>) if item["recommendation"].present?
        parts << %(<div class="quote">“#{h(item['quote'])}”</div>) if item["quote"].present?
        parts << html_fix_tools(item) if item["tools"].any?
        parts << html_fix_server(item["server"]) if item["server"]
        parts << %(<div class="note">#{h(item['note'])}</div>) if item["note"].present?
        parts << html_fix_action(item["action"]) if item["action"]
        parts << %(<div class="fix-copy">#{copy_button("md-fix-#{index}", title: 'Copy this fix as Markdown')}#{markdown_store("md-fix-#{index}", fix_item_markdown(item))}</div>)
        models = fix_model_tokens(item)
        %(<div class="fix"#{%( data-models="#{models}") if models.present?}>#{parts.join}</div>)
      end

      def html_fix_tools(item)
        chips = item["tools"].map do |tool|
          note = tool["note"].presence
          %(<span class="tool"><b>#{h(tool['name'])}</b>#{%(<span class="note">#{h(note)}</span>) if note}</span>)
        end
        %(<div class="tools"><span class="micro sm">#{h(item['tools_label'])}</span><div class="list">#{chips.join}</div></div>)
      end

      # "available · not enabled for Assistant", "unknown · not enabled for
      # Assistant" — every status but "enabled" leads with the status word, the
      # way the dashboard's fix list reads it.
      def html_fix_server(server)
        badge =
          if server["status"] == "enabled"
            %(<span class="badge success xs">enabled for #{h(@agent_name)}</span>)
          else
            %(<span class="badge warning xs">#{h(server['status'].presence || 'unknown')} · not enabled for #{h(@agent_name)}</span>)
          end
        %(<div class="served"><span>served by</span><b>#{h(server['name'].presence || server['key'])}</b>#{badge}</div>)
      end

      # With a route the action is a button; without one, the page can only
      # say where in the dashboard the fix lives. The link targets the top
      # window: served in the dashboard's report iframe it would otherwise
      # open the whole dashboard inside the frame.
      def html_fix_action(action)
        button = action["path"].present? ? %(<a class="btn" target="_top" href="#{h(action['path'])}">#{h(action['label'])}</a>) : ""
        %(<div class="action">#{button}<span class="hint">#{h(action['hint'])}</span></div>)
      end

      # "3 scenarios · both models" — the models are worth naming only on a
      # comparison run; on a single-model run the count says it all.
      def fix_scope(item)
        return "#{item['scenario_keys'].join(', ')} · judge suggestion" if item["kind"] == "instruction"

        scenarios = plural(item["scenario_keys"].size, "scenario")
        labels = Array(item["models"])
        return scenarios unless comparing? && labels.any?

        models =
          if labels.size >= @models.size
            @models.size == 2 ? "both models" : "all models"
          else
            labels.map { |label| short_name(model_by_label(label)) }.join(", ")
          end
        "#{scenarios} · #{models}"
      end

      # --- Copy as Markdown -------------------------------------------------

      # A button COPY_SCRIPT answers by copying the textarea +id+ names; with
      # +model_filtered+, the one for the model the fix filter has checked.
      def copy_button(id, label: "Copy as Markdown", title: nil, model_filtered: false)
        %(<button type="button" class="copy-md" data-md="#{h(id)}"#{' data-md-model' if model_filtered}) +
          %(#{%( title="#{h(title)}") if title}>#{h(label)}</button>)
      end

      def markdown_store(id, markdown)
        %(<textarea class="md-store" id="#{h(id)}" hidden readonly>#{h(markdown)}</textarea>)
      end

      # --- footer ----------------------------------------------------------

      # The run's terms: the judge, the criteria and the pass mark, what it
      # cost on each side, the metadata, and — once, when any figure on the
      # page carries a "~" — what the mark means.
      def html_footer
        criteria = criterion_keys.map { |key| key.to_s.tr("_", " ") }.join(" · ")
        spans = [ %(<span class="nowrap">judge #{h(judge_name)}</span>) ]
        spans << %(<span class="criteria">criteria #{h(criteria)}</span>) if criteria.present?
        spans << %(<span class="nowrap">#{h(Format.threshold(@threshold))}</span>)
        spans << %(<span class="nowrap">#{h(footer_cost_text)}</span>) if footer_cost_text
        spans << %(<span class="nowrap">release #{h(release_label)}</span>) if release_label
        spans.concat(metadata_chips.map { |key, value| %(<span class="nowrap">#{h(key)} #{h(value)}</span>) })
        spans << %(<span class="legend">#{h(Format::LEGEND)}</span>) if estimated_anywhere?
        %(<footer>#{spans.join}</footer>)
      end

      # "cost ~$0.0412 · agent ~$0.0397 · judge ~$0.0015", or nil when
      # nothing was priced.
      def footer_cost_text
        costs = run_costs
        return nil if costs["total"].nil?

        parts = [ "cost #{fmt_cost(costs['total'], estimated: costs['estimated'])}" ]
        if judge_usage
          parts << "agent #{fmt_cost(costs['cost'], estimated: costs['estimated'])}"
          parts << "judge #{fmt_cost(costs['judge_cost'], estimated: judge_estimated?)}"
        end
        parts.join(" · ")
      end

      # Colors only through the token variables; radii 4 badges · 6 chips ·
      # 8 controls · 10 nested panels · 12 cards · 999 bars; no shadows.
      # Copies the Markdown a button names: the async Clipboard API where the
      # page may use it, else a selected textarea and the copy command, which
      # still works on an http:// host and in the dashboard's frame.
      COPY_SCRIPT = <<~JS.gsub(/\n\s*/, "").freeze
        document.addEventListener("click", function (event) {
          var button = event.target.closest && event.target.closest("button.copy-md");
          if (!button) return;
          event.preventDefault();
          var id = button.getAttribute("data-md");
          if (button.hasAttribute("data-md-model")) {
            var picked = document.querySelector('input[name="fix-model"]:checked');
            if (picked && picked.value !== "all") id += "-" + picked.value;
          }
          var store = document.getElementById(id);
          if (!store) return;
          var text = store.value;
          var label = button.getAttribute("data-label") || button.textContent;
          button.setAttribute("data-label", label);
          var done = function (ok) {
            button.textContent = ok ? "Copied" : "Copy failed";
            setTimeout(function () { button.textContent = label; }, 1500);
          };
          var legacy = function () {
            var area = document.createElement("textarea");
            area.value = text;
            area.style.position = "fixed";
            area.style.opacity = "0";
            document.body.appendChild(area);
            area.select();
            var ok = false;
            try { ok = document.execCommand("copy"); } catch (error) {}
            document.body.removeChild(area);
            done(ok);
          };
          if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(text).then(function () { done(true); }, legacy);
          } else {
            legacy();
          }
        });
      JS

      STYLES = <<~CSS.freeze
        * { box-sizing: border-box; }
        html, body { margin: 0; min-height: 100%; }
        body { background: var(--color-background); color: var(--color-text-primary); font-family: var(--font-text); font-size: 13px; line-height: 1.45; -webkit-font-smoothing: antialiased; }
        a { color: var(--color-info); text-decoration: none; }
        a:hover { color: var(--color-info-text); text-decoration: underline; }
        .page { max-width: 1440px; margin: 0 auto; padding: 24px; display: flex; flex-direction: column; gap: 20px; }
        .micro { font-family: var(--font-mono); font-size: 11px; font-weight: 600; letter-spacing: 0.06em; text-transform: uppercase; color: var(--color-text-secondary); }
        .micro.sm { font-size: 10px; color: var(--color-text-muted); }
        .muted { color: var(--color-text-muted); }
        h1 { margin: 0; font-size: 24px; font-weight: 700; letter-spacing: -0.01em; }
        .chips { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 8px; }
        .chip { display: inline-flex; align-items: center; gap: 5px; padding: 2px 8px; border-radius: 6px; background: var(--color-muted); font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .chip b { font-weight: 600; color: var(--color-text-secondary); }
        .badge { display: inline-flex; align-items: center; padding: 2px 7px; border-radius: 4px; font-family: var(--font-mono); font-size: 11px; font-weight: 600; white-space: nowrap; }
        .badge.xs { padding: 1px 6px; font-size: 10px; }
        .badge.success { background: var(--color-success-soft); color: var(--color-success-text); }
        .badge.warning { background: var(--color-warning-soft); color: var(--color-warning-text); }
        .badge.error { background: var(--color-error-soft); color: var(--color-error-text); }
        .badge.info { background: var(--color-info-soft); color: var(--color-info-text); }
        .tone-success { color: var(--color-success); }
        .tone-warning { color: var(--color-warning); }
        .tone-error { color: var(--color-error); }
        .tone-info { color: var(--color-info); }
        .text-success { color: var(--color-success-text); }
        .text-error { color: var(--color-error-text); }
        .stats { display: grid; grid-template-columns: repeat(auto-fit, minmax(190px, 1fr)); gap: 16px; }
        .tile { background: var(--color-card); border: 1px solid var(--color-border); border-radius: 12px; padding: 20px; }
        .tile .value { margin-top: 8px; font-family: var(--font-mono); font-size: 32px; font-weight: 700; line-height: 1.1; }
        .tile .sub { margin-top: 8px; font-size: 13px; color: var(--color-text-secondary); }
        .card { background: var(--color-card); border: 1px solid var(--color-border); border-radius: 12px; padding: 16px; display: flex; flex-direction: column; gap: 16px; }
        .section { display: flex; flex-direction: column; gap: 10px; }
        .section-head { display: flex; align-items: baseline; gap: 10px; flex-wrap: wrap; }
        .section-head .meta { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .panel { border: 1px solid var(--color-border-light); border-radius: 10px; overflow: hidden; }
        .panel-head { display: flex; align-items: center; gap: 10px; padding: 8px 12px; background: var(--color-muted); }
        .panel-head .right { margin-left: auto; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .model { padding: 10px 12px; border-top: 1px solid var(--color-border-light); display: flex; flex-direction: column; gap: 6px; }
        .model .line { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
        .model .name { font-family: var(--font-mono); font-size: 12px; font-weight: 600; }
        .model .provider { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .model .pass { margin-left: auto; display: flex; align-items: center; gap: 10px; }
        .bar { display: inline-block; width: 120px; height: 6px; border-radius: 999px; background: var(--color-muted); overflow: hidden; }
        .bar span { display: block; height: 100%; border-radius: 999px; }
        .bar-success span { background: var(--color-success); }
        .bar-warning span { background: var(--color-warning); }
        .bar-error span { background: var(--color-error); }
        .ratio { font-family: var(--font-mono); font-size: 12px; font-weight: 600; }
        .stats-line { display: flex; gap: 14px; flex-wrap: wrap; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-secondary); }
        .stats-line b { font-weight: 600; color: var(--color-text-primary); }
        .tok { white-space: nowrap; }
        .tok .in { color: var(--color-token-in); }
        .tok .out { color: var(--color-token-out); }
        .faults { display: flex; gap: 6px; flex-wrap: wrap; }
        .compare { overflow-x: auto; border-top: 1px solid var(--color-border-light); }
        .compare table { width: 100%; border-collapse: collapse; }
        .compare th { padding: 8px 12px; text-align: left; vertical-align: bottom; white-space: nowrap; font-family: var(--font-mono); font-size: 10px; font-weight: 600; letter-spacing: 0.05em; text-transform: uppercase; color: var(--color-text-muted); background: var(--color-muted); }
        .compare td { padding: 9px 12px; vertical-align: top; border-top: 1px solid var(--color-border-light); font-size: 13px; color: var(--color-text-cell); }
        .compare th.num, .compare td.num { text-align: right; }
        .compare td.num { font-family: var(--font-mono); font-size: 12px; white-space: nowrap; }
        .compare td.ratio { font-weight: 600; }
        .compare .per { display: block; font-weight: 400; color: var(--color-text-muted); }
        .compare .model-cell { white-space: nowrap; }
        .compare .model-cell .name { font-family: var(--font-mono); font-size: 12px; font-weight: 600; color: var(--color-text-primary); }
        .compare .model-cell .provider { display: block; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .compare .pick { margin-left: 6px; font-family: var(--font-mono); font-size: 10px; font-weight: 700; color: var(--color-warning-text); }
        .compare th.fault, .compare td.fault { width: 34%; }
        .compare td.fault .detail { color: var(--color-text-secondary); }
        .fix-filter { display: flex; align-items: center; gap: 6px; flex-wrap: wrap; }
        .pick-model { cursor: pointer; border: 1px solid var(--color-border); background: var(--color-card); }
        .pick-model input { position: absolute; opacity: 0; width: 0; height: 0; }
        .pick-model:has(input:checked) { border-color: var(--color-accent-ui); background: var(--color-accent-ui-tint); color: var(--color-accent-ui); }
        .clean { font-family: var(--font-mono); font-size: 11px; color: var(--color-success-text); }
        .intervals { padding: 10px 12px; border-top: 1px solid var(--color-border-light); display: grid; grid-template-columns: minmax(120px, 200px) minmax(160px, 1fr) minmax(190px, auto); align-items: center; gap: 6px 12px; }
        .intervals > .micro, .iv-conclusion, .iv-caption { grid-column: 1 / -1; }
        .iv-row { display: contents; }
        .iv-name { font-family: var(--font-mono); font-size: 12px; font-weight: 600; color: var(--color-text-primary); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .iv-track { position: relative; height: 14px; }
        .iv-track::before { content: ""; position: absolute; left: 0; right: 0; top: 6px; height: 2px; background: var(--color-muted); }
        .iv-range { position: absolute; top: 3px; height: 8px; box-sizing: border-box; border: 1px solid var(--color-info); border-radius: 999px; background: var(--color-info-soft); }
        .iv-point { position: absolute; top: 2px; width: 10px; height: 10px; margin-left: -5px; border-radius: 50%; background: var(--color-info); }
        .iv-figures { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-secondary); white-space: nowrap; }
        .iv-figures b { color: var(--color-text-primary); }
        .iv-axis .iv-track::before { display: none; }
        .iv-tick { position: absolute; top: 0; transform: translateX(-50%); font-family: var(--font-mono); font-size: 10px; color: var(--color-text-muted); }
        .iv-conclusion { margin: 4px 0 0; font-size: 12px; line-height: 18px; color: var(--color-text-cell); }
        .iv-caption { margin: 0; font-family: var(--font-mono); font-size: 10px; color: var(--color-text-muted); }
        @media (max-width: 640px) { .intervals { grid-template-columns: minmax(0, 1fr); row-gap: 4px; } .iv-row + .iv-row .iv-name { margin-top: 6px; } .iv-axis { display: none; } }
        .verdict { padding: 10px 12px; border-top: 1px solid var(--color-border-light); font-size: 12px; line-height: 18px; color: var(--color-text-cell); }
        .verdict .micro { margin-right: 8px; }
        .fixes { display: grid; grid-template-columns: repeat(auto-fit, minmax(320px, 1fr)); gap: 12px; }
        .nothing { border: 1px solid var(--color-border-light); border-radius: 10px; padding: 14px 12px; text-align: center; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .fix { border: 1px solid var(--color-border); border-radius: 10px; padding: 12px 14px; display: flex; flex-direction: column; gap: 10px; min-width: 0; }
        .fix .head { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
        .fix .glyph { font-family: var(--font-mono); font-size: 12px; font-weight: 700; }
        .fix .scope { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .fix p { margin: 0; font-size: 13px; line-height: 19px; color: var(--color-text-cell); }
        .fix .quote { background: var(--color-muted); border-radius: 8px; padding: 8px 10px; font-size: 12px; line-height: 18px; color: var(--color-text-cell); font-style: italic; }
        .tools { display: flex; flex-direction: column; gap: 6px; }
        .tools .list { display: flex; flex-wrap: wrap; gap: 6px; }
        .tool { display: inline-flex; align-items: center; gap: 6px; padding: 3px 8px; border-radius: 6px; border: 1px solid var(--color-border); font-family: var(--font-mono); font-size: 11px; max-width: 100%; }
        .tool b { font-weight: 600; color: var(--color-text-primary); }
        .tool .note { color: var(--color-text-muted); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
        .served { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; font-size: 12px; color: var(--color-text-cell); }
        .served b { font-weight: 600; color: var(--color-text-primary); }
        .fix .note { font-size: 12px; line-height: 18px; color: var(--color-text-secondary); }
        .action { display: flex; align-items: center; gap: 10px; margin-top: auto; padding-top: 2px; flex-wrap: wrap; }
        .btn { display: inline-block; padding: 6px 12px; border-radius: 8px; font-size: 13px; font-weight: 500; color: var(--color-text-cell); border: 1px solid var(--color-border-strong); background: transparent; white-space: nowrap; }
        .btn:hover { background: var(--color-hover); color: var(--color-text-primary); text-decoration: none; }
        .copy-md { font-family: var(--font-mono); font-size: 11px; padding: 3px 8px; border-radius: 6px; border: 1px solid var(--color-border); background: transparent; color: var(--color-text-secondary); cursor: pointer; white-space: nowrap; }
        .copy-md:hover { background: var(--color-hover); color: var(--color-text-primary); }
        .title-row { display: flex; align-items: center; gap: 12px; flex-wrap: wrap; }
        .section-head .copy-md, .panel-head .copy-md { margin-left: auto; }
        .panel-head .right + .copy-md { margin-left: 0; }
        .drill-copy, .fix-copy { display: flex; justify-content: flex-end; }
        .drill-copy { grid-column: 1 / -1; }
        @media print { .copy-md { display: none; } }
        .hint { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); white-space: nowrap; }
        .matrix { border: 1px solid var(--color-border-light); border-radius: 10px; overflow-x: auto; }
        .mx { display: grid; gap: 12px; padding: 10px 12px; border-top: 1px solid var(--color-border-light); }
        .mx.head { padding: 8px 12px; background: var(--color-muted); align-items: end; border-top: 0; }
        .mx.group { padding: 7px 12px; background: var(--color-background); align-items: center; }
        .mx .col { display: flex; flex-direction: column; gap: 1px; min-width: 0; }
        .mx .col .name { font-family: var(--font-mono); font-size: 11px; font-weight: 600; color: var(--color-text-primary); }
        .mx .col .provider { font-family: var(--font-mono); font-size: 10px; color: var(--color-text-muted); }
        .group-name { font-size: 12px; font-weight: 600; }
        .count { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .group-pass { font-family: var(--font-mono); font-size: 11px; font-weight: 600; color: var(--color-text-cell); }
        .mx .cost { display: flex; flex-direction: column; gap: 1px; min-width: 0; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-secondary); text-align: right; }
        .mx .cost b { font-weight: 600; color: var(--color-text-primary); }
        .mx .cost .judge { color: var(--color-text-muted); white-space: nowrap; }
        .mx .cost-head { text-align: right; }
        .key { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); margin-bottom: 2px; }
        .key a { color: inherit; }
        .prompt { font-size: 13px; line-height: 18px; color: var(--color-text-primary); }
        .expects { display: flex; flex-wrap: wrap; gap: 4px; align-content: flex-start; min-width: 0; }
        .expect { font-family: var(--font-mono); font-size: 11px; padding: 2px 6px; border: 1px solid var(--color-border); border-radius: 4px; color: var(--color-text-cell); white-space: nowrap; }
        .cell { min-width: 0; display: flex; flex-direction: column; gap: 3px; }
        .cell .top { display: flex; align-items: baseline; gap: 6px; flex-wrap: wrap; font-family: var(--font-mono); font-size: 12px; }
        .cell .top .g { font-weight: 700; }
        .cell .top .s { font-weight: 600; }
        .cell .top .f { font-size: 11px; color: var(--color-error-text); }
        .calls { display: flex; flex-wrap: wrap; gap: 2px 8px; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .call-hit { color: var(--color-success-text); font-weight: 600; }
        .call-err { color: var(--color-error); font-weight: 600; }
        .cost-line { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-secondary); white-space: nowrap; }
        .details { display: flex; flex-direction: column; gap: 8px; }
        details { border: 1px solid var(--color-border-light); border-radius: 10px; overflow: hidden; }
        summary { display: flex; align-items: center; gap: 10px; padding: 10px 12px; cursor: pointer; list-style: none; flex-wrap: wrap; }
        summary::-webkit-details-marker { display: none; }
        summary:hover { background: var(--color-hover); }
        summary .chev { font-family: var(--font-mono); font-size: 12px; color: var(--color-text-muted); display: inline-block; transition: transform 0.15s ease; }
        details[open] > summary .chev { transform: rotate(90deg); }
        summary .key { margin: 0; }
        summary .exp { margin-left: auto; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        summary .exp b { font-weight: 600; color: var(--color-text-primary); }
        .drill { border-top: 1px solid var(--color-border-light); background: var(--color-background); padding: 12px; display: grid; grid-template-columns: repeat(auto-fit, minmax(300px, 1fr)); gap: 12px; }
        .result { background: var(--color-card); border: 1px solid var(--color-border-light); border-radius: 10px; overflow: hidden; min-width: 0; }
        .result .head { display: flex; align-items: center; gap: 8px; padding: 8px 12px; border-bottom: 1px solid var(--color-border-light); flex-wrap: wrap; }
        .result .head .name { font-family: var(--font-mono); font-size: 12px; font-weight: 600; }
        .result .head .meta { margin-left: auto; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .result .body { padding: 10px 12px; display: flex; flex-direction: column; gap: 10px; }
        .tools-line { display: flex; align-items: baseline; gap: 8px; flex-wrap: wrap; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .fault-box { background: var(--color-error-soft); border-radius: 8px; padding: 8px 10px; font-size: 12px; line-height: 18px; color: var(--color-error-text); }
        .fault-box b { font-family: var(--font-mono); font-weight: 700; }
        .error-line { font-family: var(--font-mono); font-size: 11px; color: var(--color-error); overflow-wrap: anywhere; }
        .answer { font-family: var(--font-text); font-size: 13px; line-height: 19px; color: var(--color-text-cell); max-height: 190px; overflow: auto; white-space: pre-wrap; overflow-wrap: anywhere; }
        .no-answer { font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        footer { display: flex; align-items: center; gap: 16px; flex-wrap: wrap; padding-top: 12px; border-top: 1px solid var(--color-border-light); font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        footer .criteria { min-width: 0; }
        footer .nowrap { white-space: nowrap; }
        footer .legend { margin-left: auto; white-space: nowrap; color: var(--color-text-muted); }
      CSS
    end
  end
end
