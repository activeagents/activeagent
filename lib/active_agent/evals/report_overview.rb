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
      # The headline: "claude-sonnet-5 passed 6 of 8 scenarios".
      def overview_headline
        Overview.headline(status: "complete", bars: overview_bars, totals: { "passed" => 0, "total" => 0 })
      end

      # The paragraph under it. A report has no run number, no wall clock
      # and no earlier run to move against; it names what it knows.
      def overview_lede
        costs = run_costs
        lede = Overview.lede(
          status: "complete", agent_name: @agent_name == "the agent" ? nil : @agent_name,
          scenario_count: scenario_cohorts.size, model_count: @models.size, judged_by: judge_name,
          cost: costs["total"] && Format.money(costs["total"], estimated: costs["estimated"])
        )
        trials > 1 ? "#{lede} Each scenario was replayed #{trials} times and passes only when every replay does." : lede
      end

      # One `{ "label", "short", "passed", "total" }` per model, counted in
      # scenarios: with several trials a scenario passes on a model only
      # when each of its replays did.
      def overview_bars
        @overview_bars ||= @models.map do |spec|
          cells = scenario_cohorts.filter_map { |cohort| cohort.select { |result| result.label == spec.label }.presence }
          { "label" => spec.label, "short" => short_name(spec), "passed" => cells.count { |cell| cell.all?(&:passed?) }, "total" => cells.size }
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
        [ "**#{overview_headline}.** #{overview_lede}", "" ]
      end

      private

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
          #{html_overview_findings}
          #{html_overview_results}
          #{html_overview_scenarios}
          #{html_overview_method}
          </article>
        OVERVIEW
      end

      def html_overview_header(title)
        <<~HEADER
          <header class="ov-head">
          <div class="title-row"><span class="ov-eyebrow">#{h(title)}</span>#{copy_button('md-report', label: 'Copy as Markdown', title: 'Copy the whole report as GitHub-flavored Markdown')}</div>
          <h1>#{h(overview_headline)}</h1>
          <p class="ov-lede">#{h(overview_lede)}</p>
          </header>
        HEADER
      end

      def html_overview_findings
        return "" if @results.empty?

        found = overview_findings
        if found.empty?
          return %(<section class="ov-section"><div class="ov-h"><h2>What we found</h2><span class="ov-aside">Nothing to fix — every replay passed.</span></div></section>)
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
            <div class="ov-bar"><span class="ov-name" title="#{h(bar['label'])}">#{h(bar['short'])}</span><span class="ov-track"><span class="ov-fill #{tone_for(ratio)}" style="width:#{(ratio * 100).round}%"></span></span><span class="ov-score">#{bar['passed']}/#{bar['total']}</span></div>
          BAR
        end
        <<~RESULTS
          <section class="ov-section">
          <div class="ov-h"><h2>Results</h2><span class="ov-aside">Scenarios passed, out of #{scenario_cohorts.size}</span></div>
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
        explanations = @models.zip(cells).flat_map do |spec, cell|
          cell.map { |result| html_overview_explanation(spec, result, numbered: cell.size > 1) }
        end
        notes = scenario.notes.present? ? %(<p class="ov-notes">#{h(scenario.notes)}</p>) : ""

        <<~ROW
          <details class="ov-row" id="ov-#{h(anchor(scenario))}">
          <summary class="ov-grid"><span class="ov-ask">#{h(scenario.prompt)}<span class="ov-key">#{h(key)}</span></span><span class="ov-needs">#{needs}</span>#{@models.zip(cells).map { |spec, cell| %(<span data-model="#{h(short_name(spec))}">#{html_pill(overview_cell_pill(cell))}</span>) }.join}</summary>
          <div class="ov-why">#{notes}<div class="ov-explanations">#{explanations.join}</div></div>
          </details>
        ROW
      end

      # One replay, explained: the verdict, what happened, the fix, the
      # tools it called and what it answered.
      def html_overview_explanation(spec, result, numbered: false)
        happened = result.passed? ? nil : (result.summary.presence || result.replay.error.to_s.truncate(ReportHtml::ERROR_LIMIT).presence)
        fix = result.passed? ? nil : result.recommendation.presence
        calls = tool_call_labels(result).map { |label, kind| %(<code#{' class="err"' if kind == 'call-err'}>#{h(label)}</code>) }
        answer = result.replay.answer.present? ? %(<blockquote>#{h(result.replay.answer.to_s.truncate(ReportHtml::ANSWER_LIMIT))}</blockquote>) : ""

        <<~EXPLANATION
          <div class="ov-explanation">
          <div class="ov-who"><span class="ov-name" title="#{h(spec.label)}">#{h(short_name(spec))}</span>#{%(<span class="ov-aside">trial #{result.trial}</span>) if numbered}#{html_pill(Overview.verdict_pill(overview_result_hash(result)))}</div>
          #{%(<p>#{h(happened)}</p>) if happened}
          #{%(<p><strong>Fix: </strong>#{h(fix)}</p>) if fix}
          <p class="ov-called">#{calls.any? ? "Called #{calls.join(', ')}" : 'Called no tools.'}</p>
          #{answer}
          </div>
        EXPLANATION
      end

      def html_overview_method
        return "" if @results.empty?

        replays = @models.size > 1 ? ", once per model (#{Overview.plural(@results.size, 'replay')})" : ""
        scores = judge_name == "rules" ? "scores come from rules, with no judge model." : "scores come from #{judge_name}."
        legend = run_costs["estimated"] && run_costs["total"] ? " Costs marked ~ are estimated from tokens × model rates." : ""
        subject = @agent_name == "the agent" ? "the agent" : "@#{@agent_name}"
        %(<p class="ov-method"><strong>Method. </strong>#{h("Each scenario is one user message replayed through #{subject} in a fresh conversation#{replays}. A replay passes when its own checks hold and it scores #{Format.score(@threshold)} or more; #{scores}#{legend}")}</p>)
      end

      # The Overview's styles: the dashboard's RunOverview.jsx, as classes.
      OVERVIEW_STYLES = <<~CSS
        .ov, .ov-head { max-width: 940px; }
        .ov { display: flex; flex-direction: column; gap: 32px; }
        .ov-head { display: flex; flex-direction: column; gap: 10px; }
        .ov-head h1 { font-size: 28px; line-height: 34px; letter-spacing: -0.02em; text-wrap: balance; }
        .ov-eyebrow { font-size: 13px; font-weight: 600; color: var(--color-text-secondary); }
        .ov-lede { margin: 0; max-width: 720px; font-size: 15px; line-height: 24px; color: var(--color-text-cell); text-wrap: pretty; }
        .ov-section { display: flex; flex-direction: column; gap: 12px; }
        .ov-h { display: flex; align-items: baseline; gap: 10px; flex-wrap: wrap; }
        .ov h2 { margin: 0; font-size: 17px; font-weight: 650; letter-spacing: -0.01em; }
        .ov-aside, .ov-method, .ov-called, .ov-notes { font-size: 13px; line-height: 19px; color: var(--color-text-secondary); text-wrap: pretty; }
        .ov-method { margin: 0; max-width: 720px; }
        .ov-method strong { color: var(--color-text-cell); }
        .ov-notes { margin: 0 0 12px; font-style: italic; }
        .ov-findings { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(280px, 100%), 1fr)); gap: 12px; }
        .ov-finding { display: flex; flex-direction: column; gap: 8px; min-width: 0; padding: 14px 16px; border: 1px solid var(--color-border); border-radius: 12px; background: var(--color-card); }
        .ov-finding h3 { margin: 0; font-size: 15px; line-height: 21px; font-weight: 650; text-wrap: balance; }
        .ov-finding p, .ov-explanation p { margin: 0; font-size: 13px; line-height: 20px; color: var(--color-text-cell); text-wrap: pretty; }
        .ov-finding strong, .ov-explanation strong { color: var(--color-text-primary); }
        .ov-scope { margin-top: auto; padding-top: 4px; font-size: 13px; }
        .ov-bars { display: flex; flex-direction: column; gap: 10px; max-width: 720px; }
        .ov-bar { display: grid; grid-template-columns: minmax(110px, 200px) minmax(80px, 1fr) 56px; align-items: center; gap: 12px; }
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
        .ov code.err { color: var(--color-error-text); }
        .ov-pill { display: inline-block; padding: 2px 9px; border-radius: 999px; font-size: 12px; font-weight: 600; white-space: nowrap; background: var(--color-muted); color: var(--color-text-secondary); }
        .ov-pill.success { background: var(--color-success-soft); color: var(--color-success-text); }
        .ov-pill.warning { background: var(--color-warning-soft); color: var(--color-warning-text); }
        .ov-pill.error { background: var(--color-error-soft); color: var(--color-error-text); }
        .ov-why { padding: 4px 12px 16px; }
        .ov-explanations { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(300px, 100%), 1fr)); gap: 20px; }
        .ov-explanation { display: flex; flex-direction: column; gap: 8px; min-width: 0; }
        .ov-who { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
        .ov-who .ov-name { font-weight: 600; }
        .ov-called { margin: 0; }
        .ov blockquote { margin: 0; padding: 8px 12px; border-left: 3px solid var(--color-border-strong); border-radius: 0 8px 8px 0; background: var(--color-card); font-size: 13px; line-height: 20px; color: var(--color-text-cell); white-space: pre-wrap; max-height: 220px; overflow: auto; }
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
