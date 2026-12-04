# frozen_string_literal: true

module ActiveAgent
  module Evals
    # What the HTML and Markdown reports lead with: the run as a short
    # report a stakeholder can read without the dashboard — the result in
    # one sentence, a paragraph for what ran, what was found with the fix
    # for each, a pass bar per model, and every scenario as what the user
    # asks, what a pass needs and each model's verdict, with the reason,
    # the tools called and the answer behind a disclosure.
    #
    # It is the page the dashboard's run view opens on (RunOverview.jsx),
    # written from the same words (Overview) and painted with the same
    # tokens (DesignTokens), so a run reads alike in the dashboard, on its
    # report page and in a downloaded file. The figures the dashboard keeps
    # under Details follow it on the HTML page, folded under "Full details".
    module ReportOverview
      ANSWER_COST_METHOD = "Average answer cost uses priced, completed attempts, including failures. Judge fees are tracked separately."

      # Count the recorded replays on every model.
      def overview_headline
        Overview.headline(status: "complete", totals: { "passed" => @results.count(&:passed?), "total" => @results.size })
      end

      # The paragraph identifies the suite, models, judge and recorded cost.
      def overview_lede
        costs = run_costs
        lede = Overview.lede(
          status: "complete", agent_name: @agent_name == "the agent" ? nil : @agent_name,
          scenario_count: scenario_cohorts.size, model_count: @models.size, judged_by: judge_name,
          cost: costs["total"] && !incomplete_run_cost? ? Format.money(costs["total"], estimated: costs["estimated"]) : nil
        )
        trials > 1 ? "#{lede} Scenarios had up to #{trials} trials per model." : lede
      end

      # The same unit as the headline: a result for one model and trial.
      def overview_bars
        @overview_bars ||= @models.map do |spec|
          cohort = @results.select { |result| result.label == spec.label }
          { "label" => spec.label, "short" => short_name(spec), "passed" => cohort.count(&:passed?), "total" => cohort.size,
            "average_cost" => overview_average_cost(cohort) }
        end
      end

      # Overview.findings over the report's fix items.
      def overview_findings
        @overview_findings ||= Overview.findings(
          fix_items,
          @results.map { |result| { "scenario_key" => result.scenario.key, "model" => result.label, "fault" => result.fault, "summary" => result.summary } },
          @models.map(&:label)
        )
      end

      # The Markdown report's opening lines: the headline in bold, then the
      # paragraph.
      def overview_markdown_lines
        lines = [ "**#{overview_headline}.** #{overview_lede}", overview_cost_line, history_summary, overview_performance ].compact.flat_map { |paragraph| [ paragraph, "" ] }
        lines.concat([ ANSWER_COST_METHOD, "" ])
        return lines if overview_families.empty?

        lines + [ "## Results by question family", "", "| Question family | Passed | Avg. answer cost |", "|---|---:|---:|" ] +
          overview_families.map { |name, passed, average| "| #{cell(html_text(name))} | #{passed} | #{average} |" } + [ "" ]
      end

      private

      def overview_average_cost(cohort)
        prices = cohort.filter_map { |result| result.replay.cost }
        return "Price unavailable" if prices.empty?

        average = Format.money(prices.sum.to_f / prices.length, estimated: cohort.any?(&:estimated_cost?))
        prices.length == cohort.size ? average : "#{average} (#{prices.length}/#{cohort.size} priced)"
      end

      def overview_cost_line
        return if @results.empty?

        text = "Average answer cost #{overview_average_cost(@results)}"
        costs = run_costs
        text += " · Known run cost #{Format.money(costs['total'], estimated: costs['estimated'])}" if costs["total"] && incomplete_run_cost?
        if judge_usage
          overhead = judge_usage["cost"] ? Format.money(judge_usage["cost"], estimated: judge_usage["estimated"]) : "unpriced"
          label = judge_usage["cost"] && unpriced_judge_usage? ? "Known judge cost" : "Judge total"
          text += " · #{label} #{overhead}"
        end
        text
      end

      def overview_families
        @overview_families ||= @results.group_by { |result| result.scenario.group }.filter_map do |group, cohort|
          next if group.blank?

          [ group_name(cohort.first.scenario), Format.passes(cohort.count(&:passed?), cohort.size), overview_average_cost(cohort) ]
        end
      end

      def overview_performance
        settled = @results.select { |result| %w[passed failed errored].include?(result.status.to_s) }
        return if settled.empty?

        errors = Overview.plural(settled.count(&:errored?), "execution error")
        durations = settled.filter_map { |result| result.replay.duration_ms }
        p95 = Statistics.percentile(durations, 95)
        p95 ? "#{errors} · P95 replay latency #{fmt_ms(p95)} (#{durations.size} timed)" : errors
      end

      def scenario_history
        @scenario_history ||= @scenario_history_lookup&.call
      end

      def history_summary
        summary = scenario_history&.fetch(:summary)
        return unless summary && summary[:total].positive?
        return "No comparable earlier replays." if summary[:matched].zero?

        previous = (100.0 * summary[:previous_passed] / summary[:matched]).round
        current = (100.0 * summary[:current_passed] / summary[:matched]).round
        coverage = "#{summary[:matched]} of #{Overview.plural(summary[:total], 'replay')}"
        "#{previous}% → #{current}% passed on #{coverage} matched to #{history_baselines(summary)}. " \
          "#{summary[:improved]} improved and #{summary[:regressed]} regressed."
      end

      # "run #2", or "their scenario’s last completed run (runs #3 and #2)"
      # when a targeted rerun left scenarios with different baselines.
      def history_baselines(summary)
        numbers = Array(summary[:baselines]).filter_map { |baseline| baseline[:number] }
        return "their scenario’s previous run" if numbers.empty?
        return "run ##{numbers.first}" if numbers.one?

        "their scenario’s last completed run (runs #{Overview.join_words(numbers.map { |number| "##{number}" }, 'and')})"
      end

      def history_for(result)
        history = scenario_history&.dig(:results, result)
        return unless history

        baseline = "run ##{history[:baseline_number]}"
        case history[:kind]
        when "first_seen" then "First recorded run for this scenario."
        when "no_matching_replay" then "No matching model and trial in #{baseline}."
        when "ambiguous_replay" then "Multiple results match this replay in the two runs."
        when "checks_changed" then "The scenario or scoring rules changed since #{baseline}."
        when "checks_unrecorded" then "The scenario definition was not recorded for this replay or for #{baseline}, so no change is measured."
        when "unscored" then "One or both runs have no pass or fail verdict."
        when "improved", "regressed", "unchanged"
          previous = history[:previous_status]
          current = history[:current_status]
          label = previous == current ? "Still #{current}" : "#{previous.capitalize} → #{current}"
          score = if history[:previous_score] && result.score && history[:previous_score] != result.score
            " · score #{Format.score(history[:previous_score])} → #{Format.score(result.score)}"
          end
          "#{label} since #{baseline}#{score}."
        end
      end

      # A reviewer's notes on one replay, each `{ purpose:, label:, body: }`:
      # what the note is for (judging or training), the turn it is attached
      # to, and its text. The dashboard supplies them with the history.
      def notes_for(result)
        Array(scenario_history&.dig(:notes, result)).map do |note|
          kind = note[:purpose].to_s == "training" ? "Training note" : "Judging note"
          { "heading" => "#{kind} · #{note[:label].presence || 'Entire replay'}", "body" => note[:body].to_s }
        end
      end

      def overview_result_hash(result)
        { "status" => result.status.to_s, "fault" => result.fault, "score" => result.score }
      end

      # The pill for one scenario on one model: the first replay that did
      # not pass, else the first, with "2/3" beside it when it took several.
      def overview_cell_pill(cell)
        return Overview.verdict_pill(nil) if cell.blank?

        pill = Overview.verdict_pill(overview_result_hash(cell.find { |result| !result.passed? } || cell.first))
        cell.size > 1 ? pill.merge("text" => "#{pill['text']} · #{cell.count(&:passed?)}/#{cell.size}") : pill
      end

      def html_pill(pill)
        %(<span class="ov-pill #{h(pill['tone'])}" title="#{h(pill['title'])}">#{h(pill['text'])}</span>)
      end

      def html_overview
        <<~OVERVIEW
          <article class="ov">
          #{html_overview_families}
          #{html_overview_findings}
          #{html_overview_results}
          #{html_overview_scenarios}
          #{html_overview_method}
          </article>
        OVERVIEW
      end

      def html_overview_header(title)
        summary = scenario_history&.fetch(:summary)
        trend_text = history_summary
        performance = overview_performance
        change = summary && (summary[:current_passed] <=> summary[:previous_passed])
        trend = { 1 => "text-success", -1 => "text-error" }[change]
        <<~HEADER
          <header class="ov-head">
          <div class="title-row"><span class="ov-eyebrow">#{h(title)}</span>#{copy_button('md-report', label: 'Copy as Markdown', title: 'Copy the whole report as GitHub-flavored Markdown')}</div>
          <h1>#{h(overview_headline)}</h1>
          <p class="ov-lede">#{h(overview_lede)}</p>
          #{%(<p class="ov-method">#{h(overview_cost_line)}</p>) if overview_cost_line}
          #{%(<p class="ov-trend #{trend}">#{h(trend_text)}</p>) if trend_text}
          #{%(<p class="ov-method">#{h(performance)}</p>) if performance}
          </header>
        HEADER
      end

      def html_overview_families
        return "" if overview_families.empty?

        rows = overview_families.map do |name, passed, average|
          %(<tr><th scope="row">#{h(name)}</th><td>#{h(passed)}</td><td>#{h(average)}</td></tr>)
        end
        <<~FAMILIES
          <details class="ov-families"><summary>Results by question family (#{rows.size})</summary>
          <table><thead><tr><th scope="col">Question family</th><th scope="col">Passed</th><th scope="col">Avg. answer cost</th></tr></thead>
          <tbody>#{rows.join}</tbody></table></details>
        FAMILIES
      end

      def html_overview_findings
        return "" if @results.empty?

        found = overview_findings
        if found.empty?
          message = @results.all?(&:passed?) ? "Every replay passed." : "No suggested fixes recorded."
          return %(<section class="ov-section"><div class="ov-h"><h2>What we found</h2><span class="ov-aside">#{message}</span></div></section>)
        end

        cards = found.map do |finding|
          target = scenario_cohorts.find { |cohort| finding["scenario_keys"].include?(cohort.first.scenario.key) }
          scope = target ? %(<a class="ov-scope" href="#ov-#{h(anchor(target.first.scenario))}">#{h(finding['scope'])} →</a>) : %(<span class="ov-scope">#{h(finding['scope'])}</span>)
          <<~CARD
            <div class="ov-finding">
            <h3>#{h(finding['title'])}</h3>
            #{%(<p>#{h(finding['happened'])}</p>) if finding['happened']}
            #{%(<p><strong>Fix: </strong>#{h(finding['fix'])}</p>) if finding['fix']}
            #{scope}
            </div>
          CARD
        end
        %(<section class="ov-section"><div class="ov-h"><h2>What we found</h2></div><div class="ov-findings">#{cards.join}</div></section>)
      end

      # Best model first; models level on passes keep the run's order.
      def html_overview_results
        bars = overview_bars.reject { |bar| bar["total"].zero? }
        return "" if bars.empty?

        rows = bars.each_with_index.sort_by { |bar, index| [ -bar["passed"], index ] }.map do |bar, _index|
          ratio = bar["passed"].to_f / bar["total"]
          <<~BAR
            <div class="ov-bar"><span class="ov-name" title="#{h(bar['label'])}">#{h(bar['short'])}</span><span class="ov-track"><span class="ov-fill #{tone_for(ratio)}" style="width:#{(ratio * 100).round}%"></span></span><span class="ov-score">#{bar['passed']}/#{bar['total']}</span><span class="ov-aside ov-average">Average answer cost #{h(bar['average_cost'])}</span></div>
          BAR
        end
        <<~RESULTS
          <section class="ov-section">
          <div class="ov-h"><h2>Results</h2><span class="ov-aside">Replays passed per model</span></div>
          <div class="ov-bars">#{rows.join}</div>
          </section>
        RESULTS
      end

      def html_overview_scenarios
        return "" if scenario_cohorts.empty?

        heads = @models.map { |spec| %(<span class="ov-model" title="#{h(spec.label)}">#{h(short_name(spec))}</span>) }.join
        <<~SCENARIOS
          <section class="ov-section">
          <div class="ov-h"><h2>Scenario by scenario</h2><span class="ov-aside">Select a scenario to read why it passed or failed.</span></div>
          <div class="ov-table"><div class="ov-inner">
          <div class="ov-grid ov-thead"><span>The user asks</span><span>A pass needs</span>#{heads}</div>
          #{scenario_cohorts.map { |cohort| html_overview_row(cohort) }.join}
          </div></div>
          </section>
        SCENARIOS
      end

      def html_overview_row(cohort)
        scenario = cohort.first.scenario
        cells = @models.map { |spec| cohort.select { |result| result.label == spec.label }.sort_by(&:trial) }
        needs = Overview.pass_needs(scenario.expectations, threshold: @threshold).map do |part|
          part["code"] ? %(<code>#{h(part['code'])}</code>) : h(part["text"])
        end.join
        key = [ scenario.key, group_name(scenario).presence ].compact.join(" · ")
        verdicts = @models.zip(cells).map do |spec, cell|
          price = cell.any? ? %(<small class="ov-unit-cost">#{cell.size > 1 ? "Avg. answer cost" : "Answer cost"} #{h(overview_average_cost(cell))}</small>) : ""
          %(<span data-model="#{h(short_name(spec))}">#{html_pill(overview_cell_pill(cell))}#{price}</span>)
        end
        cards = cells.flat_map do |cell|
          cell.map { |result| html_result_card(result, numbered: cell.size > 1) }
        end
        md_id = "md-#{anchor(scenario)}"
        notes = scenario.notes.present? ? %(<p class="ov-notes">#{h(scenario.notes)}</p>) : ""

        <<~ROW
          <details class="ov-row" id="#{h(anchor(scenario))}">
          <summary class="ov-grid" id="ov-#{h(anchor(scenario))}"><span class="ov-ask">#{h(scenario.prompt)}<span class="ov-key">#{h(key)}</span></span><span class="ov-needs">#{needs}</span>#{verdicts.join}</summary>
          <div class="ov-why">#{notes}<div class="ov-explanations">#{cards.join}</div>
          <div class="drill-copy">#{copy_button(md_id, title: "Copy #{scenario.key} as Markdown")}#{markdown_store(md_id, scenario_markdown(scenario.key, answer_limit: ReportHtml::ANSWER_LIMIT))}</div></div>
          </details>
        ROW
      end

      def html_overview_method
        return "" if @results.empty?

        replays = @models.size > 1 || trials > 1 ? " (#{Overview.plural(@results.size, 'replay')} in total)" : ""
        scores = judge_name == "rules" ? "scores come from rules, with no judge model." : "scores come from #{judge_name}."
        legend = run_costs["estimated"] && run_costs["total"] ? " Costs marked ~ are estimated from tokens × model rates." : ""
        subject = @agent_name == "the agent" ? "the agent" : "@#{@agent_name}"
        %(<p class="ov-method"><strong>Method. </strong>#{h("Each scenario is one user message replayed through #{subject} in a fresh conversation#{replays}. A replay passes when its own checks hold and it scores #{Format.score(@threshold)} or more; #{scores} #{ANSWER_COST_METHOD}#{legend}")}</p>)
      end

      # The Overview's styles: the dashboard's RunOverview.jsx, as classes.
      OVERVIEW_STYLES = <<~CSS
        .ov, .ov-head { max-width: 940px; }
        .ov { display: flex; flex-direction: column; gap: 32px; }
        .ov-head { display: flex; flex-direction: column; gap: 10px; }
        .ov-head h1 { font-size: 28px; line-height: 34px; letter-spacing: -0.02em; text-wrap: balance; }
        .ov-eyebrow { font-size: 13px; font-weight: 600; color: var(--color-text-secondary); }
        .ov-lede { margin: 0; max-width: 720px; font-size: 15px; line-height: 24px; color: var(--color-text-cell); text-wrap: pretty; }
        .ov-trend { margin: 0; font-size: 14px; font-weight: 600; }
        .ov-section { display: flex; flex-direction: column; gap: 12px; }
        .ov-h { display: flex; align-items: baseline; gap: 10px; flex-wrap: wrap; }
        .ov h2 { margin: 0; font-size: 17px; font-weight: 650; letter-spacing: -0.01em; }
        .ov-aside, .ov-method, .ov-notes { font-size: 13px; line-height: 19px; color: var(--color-text-secondary); text-wrap: pretty; }
        .ov-method { margin: 0; max-width: 720px; }
        .ov-method strong { color: var(--color-text-cell); }
        .ov-notes { margin: 0 0 12px; font-style: italic; }
        .ov-findings { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(280px, 100%), 1fr)); gap: 12px; }
        .ov-finding { display: flex; flex-direction: column; gap: 8px; min-width: 0; padding: 14px 16px; border: 1px solid var(--color-border); border-radius: 12px; background: var(--color-card); }
        .ov-finding h3 { margin: 0; font-size: 15px; line-height: 21px; font-weight: 650; text-wrap: balance; }
        .ov-finding p { margin: 0; font-size: 13px; line-height: 20px; color: var(--color-text-cell); text-wrap: pretty; }
        .ov-finding strong { color: var(--color-text-primary); }
        .ov-scope { margin-top: auto; padding-top: 4px; font-size: 13px; }
        .ov-bars { display: flex; flex-direction: column; gap: 10px; max-width: 720px; }
        .ov-bar { display: grid; grid-template-columns: minmax(110px, 200px) minmax(80px, 1fr) 56px; align-items: center; gap: 12px; }
        .ov-families th, .ov-families td { padding: 6px; overflow-wrap: anywhere; }
        .ov-average { grid-column: 1 / -1; }
        .ov-name { font-family: var(--font-mono); font-size: 13px; color: var(--color-text-primary); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .ov-track { height: 12px; border-radius: 999px; background: var(--color-muted); overflow: hidden; }
        .ov-fill { display: block; height: 100%; border-radius: 999px; }
        .ov-fill.success { background: var(--color-success); }
        .ov-fill.warning { background: var(--color-warning); }
        .ov-fill.error { background: var(--color-error); }
        .ov-score { font-size: 14px; font-weight: 650; text-align: right; font-variant-numeric: tabular-nums; }
        .ov-table { border: 1px solid var(--color-border); border-radius: 12px; background: var(--color-card); overflow-x: auto; }
        .ov-grid { display: grid; gap: 0 24px; align-items: start; padding: 12px; }
        .ov-thead { padding: 8px 12px; border-bottom: 1px solid var(--color-border); font-size: 12px; font-weight: 600; color: var(--color-text-secondary); align-items: end; }
        .ov-model { font-family: var(--font-mono); color: var(--color-text-primary); white-space: nowrap; }
        .ov-row { border: 0; border-radius: 0; }
        .ov-row + .ov-row { border-top: 1px solid var(--color-border-light); }
        .ov-row > summary.ov-grid { display: grid; gap: 0 24px; align-items: start; padding: 12px; flex-wrap: nowrap; }
        .ov-row [data-model]::before { display: none; content: attr(data-model); margin-right: 8px; font-family: var(--font-mono); font-size: 12px; color: var(--color-text-secondary); }
        .ov-row[open], .ov-row > summary:hover { background: var(--color-background); }
        .ov-ask { font-size: 14px; line-height: 21px; text-wrap: pretty; }
        .ov-key { display: block; margin-top: 3px; font-family: var(--font-mono); font-size: 11px; color: var(--color-text-muted); }
        .ov-needs { font-size: 13px; line-height: 20px; color: var(--color-text-cell); }
        .ov code { font-family: var(--font-mono); font-size: 0.88em; padding: 1px 5px; border-radius: 4px; background: var(--color-muted); color: var(--color-text-primary); overflow-wrap: anywhere; }
        .ov-unit-cost { display: block; color: var(--color-text-secondary); }
        .ov-pill { display: inline-block; padding: 2px 9px; border-radius: 999px; font-size: 12px; font-weight: 600; white-space: nowrap; background: var(--color-muted); color: var(--color-text-secondary); }
        .ov-pill.success { background: var(--color-success-soft); color: var(--color-success-text); }
        .ov-pill.warning { background: var(--color-warning-soft); color: var(--color-warning-text); }
        .ov-pill.error { background: var(--color-error-soft); color: var(--color-error-text); }
        .ov-why { padding: 4px 12px 16px; }
        .ov-explanations { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(300px, 100%), 1fr)); gap: 20px; }
        .full { border: 0; border-top: 1px solid var(--color-border); border-radius: 0; overflow: visible; }
        .full > summary { padding: 14px 0; font-size: 15px; font-weight: 650; }
        .full > summary::before { content: "+"; font-family: var(--font-mono); color: var(--color-text-muted); }
        .full[open] > summary::before { content: "−"; }
        .full > summary:hover { background: none; }
        .full > summary span { font-size: 13px; font-weight: 400; color: var(--color-text-secondary); }
        .full-body { display: flex; flex-direction: column; gap: 20px; padding-top: 4px; }
        @media (max-width: 640px) {
          .ov-inner { min-width: 0 !important; }
          .ov-thead { display: none; }
          .ov-row > summary.ov-grid { grid-template-columns: 1fr; gap: 6px; }
          .ov-row [data-model]::before { display: inline; }
        }
      CSS
    end
  end
end
