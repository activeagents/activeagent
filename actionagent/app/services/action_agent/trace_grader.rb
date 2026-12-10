# frozen_string_literal: true

module ActionAgent
  # Grades one claimed TraceEvaluationResult from the trace it points at, as
  # stored: every criterion of the result's snapshot of the evaluation gets
  # a state, and the result an outcome. Nothing is run again; the only
  # outbound call is the judge's.
  #
  # A subclass of the sampling runner, so a trace is scored by the same
  # rules (#score_sample), asked about with the same judge prompt
  # (#judge_prompt, #parse_judge_score) and metered the same way as a
  # sampled generation. Its judge runs untraced, without retries and with a
  # timeout (JUDGE_OPTIONS).
  #
  # Every statement that changes the result or one of its criterion rows
  # names the lease token this delivery claimed the result with. One that
  # changes no row means another delivery took the result over, and this
  # one stops without writing more. A judge call is counted on the result
  # (and, for an automatic result, reserved from its policy's budget)
  # before it is made.
  class TraceGrader < EvaluationRunnerService
    JUDGE_OPTIONS = { instrumentation: false, max_retries: 0, timeout: TraceGrading::JUDGE_TIMEOUT }.freeze
    # What the judge is told, word for word what a sampling run tells it,
    # so a trace and a generation with the same answer are judged alike.
    SCORE_INSTRUCTIONS = "You are an impartial evaluation judge. Respond ONLY with JSON: {\"score\": <float between 0.0 and 1.0>}"
    # How much of the judge's reply a criterion keeps as evidence.
    REPLY_LIMIT = 500
    # How long a stored model or provider name may be.
    MODEL_LIMIT = 255
    PROVIDER_LIMIT = 64
    TYPE_LIMIT = 32

    # The three things #score_sample and #judge_prompt read of a generation.
    Sample = Struct.new(:content, :duration_seconds, :output_tokens)

    # Why an answer that was not captured is missing, by Inputs' cause.
    ABSENT_CAUSES = {
      "capture_off" => "the trace's reporter did not capture message content",
      "not_stored_by_dashboard_runs" => "a run started from the dashboard keeps its answer in the run, not on a span",
      "generation_failed" => "the generation did not finish successfully, so no answer was written"
    }.freeze

    # Grades +result+ and returns it as stored afterwards. An error while
    # grading gives the result back (pending, with no lease, its attempt
    # kept) and is raised again.
    def self.call(result)
      new(Evaluation.find(result.evaluation_id)).grade(result)
    end

    # Whether +evaluation+'s criteria need the judge, and whether it could be
    # asked now: which provider and model it would run on, whether that
    # model has a price, and whose credentials it would use. Never raises
    # and calls no provider.
    #
    # @return [Hash] needed:, ready:, provider:, model:, model_source:,
    #   priced:, credentials:, reason:
    def self.judge_status(evaluation)
      new(evaluation).judge_status
    end

    def judge_status
      reason = judge_ready
      provider = quietly { judge_provider }
      model = provider && quietly { judge_requested_model }

      {
        needed: @evaluation.llm_criteria.any?,
        ready: reason.nil?,
        provider: provider&.to_s,
        model: model,
        model_source: provider && quietly { judge_model_source },
        priced: provider.present? && model.present? &&
          quietly { ModelPricing.rate_detail(model, provider: provider)[:source] != "default" } == true,
        credentials: provider && quietly { credentials_source(provider) },
        reason: reason
      }
    end

    # The grading of +result+: claim it, read its trace, decide each
    # criterion that has no row yet, and complete it.
    #
    # @return [TraceEvaluationResult] reloaded
    def grade(result)
      @result = result
      catch(:stop) do
        throw :stop unless claim!

        decide_all
        finish!
      end
      result.reload
    rescue StandardError
      release!
      raise
    end

    private

    # --- The judge -----------------------------------------------------------

    def judge_class
      @judge_class ||= super.tap { |klass| klass.prompt_options = (klass.prompt_options || {}).merge(JUDGE_OPTIONS) }
    end

    # Why the judge cannot be asked about a trace, or nil when it can.
    def judge_ready
      supported = begin
        TraceGrading.untraced_judge_supported?
      rescue StandardError, LoadError => e
        return "Whether the judge can run untraced could not be checked (#{e.class.name})"
      end
      return "The installed activeagent cannot run the judge untraced; upgrade it to grade traces with a judge" unless supported

      provider = begin
        judge_provider
      rescue StandardError => e
        return "The judge's provider could not be resolved: #{e.message}"
      end
      return "No provider has credentials for the judge (add a provider API key in Settings)" if provider.nil?
      return "A judge signed in through a local CLI does not grade saved traces" if local_judge?(provider)

      nil
    end

    # Asks the judge to score +sample+ against +criterion+.
    #
    # @return [Array(Float or nil, Object, Integer, Integer)] the score, the
    #   response, and the input and output tokens the call was metered at
    def ask_judge(criterion, sample)
      before = judge_usage_totals
      response = judge_generate(:score, message: judge_prompt(criterion, sample), instructions: SCORE_INSTRUCTIONS)
      after = judge_usage_totals

      [ parse_judge_score(response.message&.content), response, after[0] - before[0], after[1] - before[1] ]
    end

    def judge_usage_totals
      @judge_usage ? @judge_usage.values_at("input_tokens", "output_tokens").map(&:to_i) : [ 0, 0 ]
    end

    # "owner" when the evaluated agent's owner has credentials for
    # +provider+, "host" when only the host's own configuration has a token.
    def credentials_source(provider)
      return "owner" if owner_provider_options(provider).any?

      "host" if global_provider_token?(provider)
    end

    def quietly
      yield
    rescue StandardError
      nil
    end

    # --- The lease -----------------------------------------------------------

    # Takes the result: it is pending or running and no live lease holds
    # it. Losing to another delivery enqueues this result again for the
    # moment that delivery's lease runs out, unless it is complete.
    def claim!
      now = Time.current
      token = SecureRandom.uuid
      claimed = TraceEvaluationResult.where(id: @result.id, status: %w[pending running])
        .where("lease_expires_at IS NULL OR lease_expires_at <= ?", now)
        .update_all([ "status = 'running', lease_token = ?, lease_expires_at = ?, attempts = attempts + 1, updated_at = ?",
                      token, now + TraceGrading::LEASE, now ])

      if claimed.zero?
        current = TraceEvaluationResult.find_by(id: @result.id)
        if current && !current.complete?
          TraceEvaluationJob.set(wait_until: [ current.lease_expires_at, now ].compact.max).perform_later(current.id)
        end
        return false
      end

      @token = token
      @result.reload
      true
    end

    # The result, as long as this delivery still holds it.
    def held
      TraceEvaluationResult.where(id: @result.id, lease_token: @token)
    end

    # Runs a fenced write; stops the grading when it changed nothing.
    def fenced!(changed)
      throw :stop if changed.zero?

      changed
    end

    # Gives the result back after an error: pending, no lease, the attempt
    # kept. Never raises, so the error that got here is the one raised.
    def release!
      return unless @token

      held.update_all(status: "pending", lease_token: nil, lease_expires_at: nil, updated_at: Time.current)
    rescue StandardError => e
      Rails.logger.warn("[ActionAgent] trace evaluation #{@result&.id}: releasing the lease failed: #{e.class}: #{e.message}")
    end

    # Gives the result back because its policy paused: pending, no lease,
    # and the attempt the claim took returned, so pausing and resuming any
    # number of times never runs out its attempts. Its rows are kept.
    def release_for_pause!
      held.update_all([ "status = 'pending', lease_token = NULL, lease_expires_at = NULL, attempts = attempts - 1, updated_at = ?",
                        Time.current ])
      throw :stop
    end

    # --- The steps -----------------------------------------------------------

    def decide_all
      # After MAX_ATTEMPTS claims the result is completed with what can be
      # decided without the judge.
      @last_pass = @result.attempts > TraceGrading::MAX_ATTEMPTS
      criteria = snapshot_criteria
      trace = TraceGrading.trace_for(@evaluation, @result.telemetry_trace_id)

      if trace.nil?
        fill_undecided(criteria, "trace_unavailable", "The trace is gone, or is no longer one of the evaluation's agent's traces.")
      elsif TraceGrading.digest(@evaluation) != @result.evaluation_digest
        fill_undecided(criteria, "evaluation_changed", "The evaluation changed after this grade was asked for; grade the trace again for the new version.")
      else
        decide_criteria(criteria, read_inputs(trace))
      end
    end

    def snapshot_criteria
      snapshot = @result.evaluation_snapshot
      Array(snapshot.is_a?(Hash) ? snapshot["criteria"] : nil).map { |criterion| criterion.is_a?(Hash) ? criterion.stringify_keys : {} }
    end

    # Reads the trace and stores what it held. On the last pass a failure
    # here is kept for the criteria to report instead of raised.
    def read_inputs(trace)
      inputs = TraceGrading::Inputs.new(trace)
      fenced!(held.update_all(inputs: inputs.report, trace_fingerprint: inputs.fingerprint, updated_at: Time.current))
      inputs
    rescue StandardError => e
      raise unless @last_pass

      Rails.logger.warn("[ActionAgent] trace evaluation #{@result.id}: reading the trace failed: #{e.class}: #{e.message}")
      @inputs_error = e
      nil
    end

    def fill_undecided(criteria, reason, detail)
      rows = stored_rows
      criteria.each_with_index do |criterion, position|
        write_row!(position, criterion, "unscorable", nil, reason, detail, {}) unless rows.key?(position)
      end
    end

    # Each criterion in snapshot order. A criterion that already has a row
    # is skipped unless the row may be decided again: the judge failed on
    # it, or could not be asked for a reason that may have been put right.
    def decide_criteria(criteria, inputs)
      rows = stored_rows
      criteria.each_with_index do |criterion, position|
        row = rows[position]
        next if row && !redecidable?(row)

        decision = decide(criterion, inputs, redeciding: !row.nil?)
        write_row!(position, criterion, *decision) if decision
      end
    end

    def stored_rows
      TraceEvaluationCriterionResult.where(trace_evaluation_result_id: @result.id).index_by(&:position)
    end

    def redecidable?(row)
      row.state == "judge_error" || (row.state == "unscorable" && TraceGrading::RETRYABLE_REASONS.include?(row.reason))
    end

    # [state, score, reason, detail, evidence] for one criterion, or nil to
    # keep the row it has.
    def decide(criterion, inputs, redeciding:)
      return judge_criterion(criterion, inputs, redeciding) if criterion["type"] == "llm_judge"
      return attempts_exhausted(@inputs_error) if @inputs_error
      return rule_criterion(criterion, inputs) unless @last_pass

      begin
        rule_criterion(criterion, inputs)
      rescue StandardError => e
        Rails.logger.warn("[ActionAgent] trace evaluation #{@result.id}: deciding #{criterion['key']} failed: #{e.class}: #{e.message}")
        attempts_exhausted(e)
      end
    end

    def attempts_exhausted(error = nil)
      detail = "The grade was tried #{TraceGrading::MAX_ATTEMPTS} times without finishing, so this criterion was not decided"
      detail += " (#{error.class.name})" if error
      unscorable("attempts_exhausted", "#{detail}.", error ? { "error_class" => error.class.name } : {})
    end

    # Writes one criterion row, in a transaction that first touches the
    # result under this delivery's lease. If the touch changes nothing the
    # row is not written and the grading stops.
    def write_row!(position, criterion, state, score, reason, detail, evidence)
      lost = false
      TraceEvaluationResult.transaction do
        if held.update_all(updated_at: Time.current).zero?
          lost = true
          raise ActiveRecord::Rollback
        end

        row = TraceEvaluationCriterionResult.find_or_initialize_by(trace_evaluation_result_id: @result.id, position: position)
        row.update!(criterion_key: criterion["key"].to_s, criterion_type: criterion["type"].to_s.first(TYPE_LIMIT), state: state,
                    reason: reason, score: stored_score(state, score), detail: detail, evidence: evidence)
      end
      throw :stop if lost
    end

    # The score to 3 places, as stored. A failed score just under the pass
    # mark would round up to it (0.69979 to 0.700); it is kept below the
    # mark so the stored score never reads as a pass.
    def stored_score(state, score)
      return nil if score.nil?

      rounded = score.round(3)
      state == "failed" ? [ rounded, (PASS_THRESHOLD - 0.001).round(3) ].min : rounded
    end

    # Completes the result with the outcome its rows add up to and the mean
    # of the scored criteria.
    def finish!
      now = Time.current
      scores = TraceEvaluationCriterionResult.where(trace_evaluation_result_id: @result.id,
                                                    state: TraceEvaluationCriterionResult::SCORED_STATES).pluck(:score)
      score = scores.empty? ? nil : (scores.sum(&:to_d) / scores.size).round(3)

      fenced!(held.update_all(status: "complete", outcome: @result.derive_outcome, score: score, completed_at: now,
                              lease_token: nil, lease_expires_at: nil, updated_at: now))
    end

    # --- Rule criteria -------------------------------------------------------

    def rule_criterion(criterion, inputs)
      case criterion["type"]
      when "response_present" then response_present(criterion, inputs.answer)
      when "min_length" then min_length(criterion, inputs.answer)
      when "contains", "not_contains" then pattern(criterion, inputs.answer)
      when "max_latency_ms" then max_latency(criterion, inputs.duration_ms)
      when "token_budget" then token_budget(criterion, inputs.output_tokens)
      when "tool_called" then tool_called(criterion, inputs.tool_calls)
      when *Evaluation::TELEMETRY_CRITERION_TYPES
        [ "not_applicable", nil, "window_aggregate", "#{criterion['type']} is measured over many traces, not one.", {} ]
      else
        [ "not_applicable", nil, "unsupported_type", "A single trace cannot be graded on a #{criterion['type'].to_s.first(TYPE_LIMIT).inspect} criterion.", {} ]
      end
    end

    def response_present(criterion, answer)
      return unreadable(answer) if unreadable?(answer)

      score = answer.state == "truncated" ? 1.0 : score_sample(criterion, Sample.new(answer.text))
      detail = answer.state == "empty" ? "The generation finished with no answer." : "The trace holds an answer."
      scored(score, detail, "answer_state" => answer.state, "answer_chars" => answer.chars, "met" => score >= PASS_THRESHOLD)
    end

    def min_length(criterion, answer)
      return unreadable(answer) if unreadable?(answer)

      min = [ config_of(criterion).fetch("chars", 40).to_i, 1 ].max
      truncated = answer.state == "truncated"
      if truncated && answer.chars.nil?
        captured = answer.text.to_s.length
        if captured < min
          return unscorable("content_truncated", "The answer was cut at #{captured} characters with no full length recorded, " \
                                                 "short of the minimum of #{min}.",
                            "chars" => nil, "captured_chars" => captured, "min_chars" => min, "answer_truncated" => true)
        end

        return scored(1.0, "The answer was cut at #{captured} characters, already past the minimum of #{min}.",
                      "chars" => nil, "captured_chars" => captured, "min_chars" => min, "met" => true, "answer_truncated" => true)
      end

      # A marked truncation gives the full length, which the sampling
      # runner's formula is applied to: the captured text alone is shorter.
      chars = truncated ? answer.chars : answer.text.to_s.length
      score = truncated ? [ chars.to_f / min, 1.0 ].min : score_sample(criterion, Sample.new(answer.text))
      met = chars >= min
      scored(score, slope_detail("The answer is #{chars} characters long", "the minimum is #{min}", met, score),
             "chars" => chars, "min_chars" => min, "met" => met, "answer_truncated" => truncated)
    end

    def pattern(criterion, answer)
      return unreadable(answer) if unreadable?(answer)

      wanted = criterion["type"] == "contains"
      text = config_of(criterion)["pattern"]
      truncated = answer.state == "truncated"
      matched = ActiveAgent::Evals::Scorer.matches_pattern?(answer.text, text)
      evidence = { "pattern" => text, "matched" => matched, "answer_truncated" => truncated }

      if truncated && !matched
        return unscorable("content_truncated", "The answer was cut short and its captured part does not hold #{text.to_s.inspect}; " \
                                               "the rest may.", evidence)
      end

      score = score_sample(criterion, Sample.new(answer.text))
      said = matched ? "holds" : "does not hold"
      scored(score, "The answer #{said} #{text.to_s.inspect}#{wanted ? '' : ', which it must not'}.", evidence)
    end

    def max_latency(criterion, duration_ms)
      budget = [ config_of(criterion).fetch("ms", 5_000).to_f, 0.0 ].max
      if duration_ms.nil?
        return unscorable("metric_missing", "The trace recorded no duration.", "observed_ms" => nil, "budget_ms" => budget)
      end

      score = score_sample(criterion, Sample.new(nil, duration_ms / 1000.0))
      met = duration_ms <= budget
      scored(score, slope_detail("The trace took #{number(duration_ms)} ms", "the budget is #{number(budget)} ms", met, score),
             "observed_ms" => duration_ms, "budget_ms" => budget, "met" => met)
    end

    def token_budget(criterion, output_tokens)
      budget = [ config_of(criterion).fetch("output_tokens", 1_000).to_f, 0.0 ].max
      if output_tokens.nil?
        return unscorable("metric_missing", "No span of the trace reported its output tokens.", "output_tokens" => nil, "budget_tokens" => budget)
      end

      score = score_sample(criterion, Sample.new(nil, nil, output_tokens))
      met = output_tokens <= budget
      scored(score, slope_detail("The trace used #{output_tokens} output tokens", "the budget is #{number(budget)}", met, score),
             "output_tokens" => output_tokens, "budget_tokens" => budget, "met" => met)
    end

    # Passes when the matching calls number at least min_calls (1 unless
    # set) and at most max_calls when set, and, unless require_success is
    # false, none of them failed. A call matches on its full name or its
    # base name, so "lookup_order" counts every MCP server's lookup_order.
    # A bound left null or blank, as a form with an empty field sends it,
    # is not set; require_success is off only for false (or "false"). A
    # bound that is not a whole number (Evaluation.tool_call_bound), or a
    # max_calls below min_calls, leaves the criterion undecided rather than
    # guessing what it meant.
    def tool_called(criterion, calls)
      config = config_of(criterion)
      tool = config["tool"].to_s
      min_calls = Evaluation.tool_call_bound(config["min_calls"])
      max_calls = Evaluation.tool_call_bound(config["max_calls"])
      min_calls = 1 if min_calls.nil?
      require_success = config["require_success"].to_s != "false"

      matching = calls.select { |call| call[:name] == tool || call[:base_name] == tool }
      errors = matching.count { |call| call[:errored] }
      count = matching.size
      evidence = {
        "tool" => tool, "calls" => count, "matched_names" => matching.map { |call| call[:name] }.uniq, "errors" => errors,
        "error_signals" => matching.filter_map { |call| call[:error_signal] }.uniq,
        "awaiting_input" => matching.count { |call| call[:awaiting_input] }, "min_calls" => min_calls, "max_calls" => max_calls
      }
      invalid = %w[min_calls max_calls].select { |name| evidence[name] == :invalid }
      if invalid.any?
        invalid.each { |name| evidence[name] = config[name] }
        return unscorable("invalid_config", "The criterion's #{invalid.join(' and ')} " \
                                            "#{invalid.one? ? 'is not a whole number' : 'are not whole numbers'} of 0 or more, " \
                                            "so whether #{tool} was called often enough was not decided.", evidence)
      end
      if max_calls && max_calls < min_calls
        return unscorable("invalid_config", "The criterion's max_calls (#{max_calls}) is less than its min_calls (#{min_calls}), " \
                                            "so no number of calls to #{tool} could pass it.", evidence)
      end

      detail = if count < min_calls
        "#{tool} was called #{count} #{'time'.pluralize(count)}; at least #{min_calls} #{'call'.pluralize(min_calls)} #{min_calls == 1 ? 'was' : 'were'} expected."
      elsif max_calls && count > max_calls
        "#{tool} was called #{count} times; at most #{max_calls} #{'call'.pluralize(max_calls)} #{max_calls == 1 ? 'was' : 'were'} allowed."
      elsif require_success && errors.positive?
        "#{tool} was called #{count} #{'time'.pluralize(count)} and #{errors} of the calls failed."
      end
      score = detail ? 0.0 : 1.0
      scored(score, detail || "#{tool} was called #{count} #{'time'.pluralize(count)}.", evidence)
    end

    # --- The judge criterion -------------------------------------------------

    # Decides an llm_judge criterion: the answer must be readable and not
    # empty, the judge ready, the host's quota open, the result under its
    # call limit and, for an automatic result, the policy's budget open.
    # Only then is the judge asked. An automatic result's policy whose
    # judge may no longer be asked (TraceEvaluationPolicy#judge_refusal) is
    # paused before the host's quota is asked, and the result given back. A
    # row being decided again is replaced only when the judge was asked
    # (+redeciding+ answers nil otherwise).
    def judge_criterion(criterion, inputs, redeciding)
      if @last_pass
        return redeciding ? nil : attempts_exhausted(@inputs_error)
      end

      answer = inputs.answer
      return refuse(redeciding, unreadable(answer)) if unreadable?(answer)
      return refuse(redeciding, unscorable("answer_empty", "The generation finished with no answer for the judge to read.", {})) if answer.state == "empty"

      if (reason = judge_ready)
        return refuse(redeciding, unscorable("judge_unavailable", sentence(reason), {}))
      end
      pause_unaskable_policy! if @result.source == "auto"
      if (denial = host_denial)
        return refuse(redeciding, unscorable("quota_denied", "The host's quota does not allow the judge call: #{sentence(denial_text(denial))}", {}))
      end
      unless count_call!
        limit = TraceGrading::MAX_JUDGE_CALLS_PER_RESULT
        return refuse(redeciding, unscorable("per_result_limit", "This result has made its #{limit} judge calls; the judge is not asked again.", {}))
      end

      period = nil
      if @result.source == "auto"
        now = Time.current
        policy = result_policy
        period = policy && TraceGrading::Budget.period_start(policy, now)
        reservation = policy ? TraceGrading::Budget.reserve_call(policy, now) : :disabled
        unless reservation == :reserved
          take_back_call!
          release_for_pause! if reservation == :paused
          return refuse(redeciding, budget_refusal(reservation))
        end
      end

      judge(criterion, answer, period)
    end

    # Pauses the automatic result's policy when its judge may no longer be
    # asked, and gives the result back, before the host's quota is asked
    # about a call that would not be made. A policy no longer active is
    # left to the reservation.
    def pause_unaskable_policy!
      policy = result_policy
      reason = policy&.judge_refusal(judge: judge_status)
      release_for_pause! if reason && policy.pause_for!(reason)
    end

    def refuse(redeciding, decision)
      redeciding ? nil : decision
    end

    def budget_refusal(reservation)
      if reservation == :exhausted
        unscorable("budget_exhausted", "The policy's judge budget for this period is spent.", {})
      else
        unscorable("policy_inactive", "The policy was disabled before the judge was asked.", {})
      end
    end

    # The host quota, asked once per grading.
    def host_denial
      return @host_denial if defined?(@host_denial)

      @host_denial = TraceGrading.quota_denial(owner)
    end

    def denial_text(denial)
      text = denial.is_a?(Hash) ? (denial[:message] || denial["message"] || denial[:error] || denial["error"]) : denial
      text.to_s.strip.presence || "denied"
    end

    # Counts one judge call on the result before it is made, and extends
    # the lease for it. False when the result has made its last allowed
    # call; the grading stops when the lease was lost.
    def count_call!
      now = Time.current
      counted = held.where("judge_calls < ?", TraceGrading::MAX_JUDGE_CALLS_PER_RESULT)
        .update_all([ "judge_calls = judge_calls + 1, lease_expires_at = ?, updated_at = ?", now + TraceGrading::LEASE, now ])
      return true if counted == 1

      throw :stop unless held.exists?
      false
    end

    # Gives back a call counted by #count_call! that was never made.
    def take_back_call!
      fenced!(held.update_all("judge_calls = judge_calls - 1"))
    end

    def result_policy
      @result.policy_id && TraceEvaluationPolicy.find_by(id: @result.policy_id)
    end

    # Asks the judge and records the call, then decides the criterion from
    # its answer: its score, or judge_error when the call raised or the
    # reply held no usable score.
    def judge(criterion, answer, period)
      error = nil
      begin
        score, response, input_tokens, output_tokens = ask_judge(criterion, Sample.new(answer.text))
      rescue StandardError => e
        error = e
        Rails.logger.error("[ActionAgent] trace evaluation #{@result.id}: judge call failed: #{e.class}: #{e.message}")
      ensure
        ActionAgent.record_usage(owner, TraceGrading::USAGE_KIND, 1)
      end

      model = record_call!(response, input_tokens.to_i, output_tokens.to_i, period)
      if error
        return [ "judge_error", nil, "judge_call_failed", "The judge call failed (#{error.class.name}).", { "error_class" => error.class.name } ]
      end

      reply = response.message&.content.to_s
      evidence = {
        "threshold" => PASS_THRESHOLD, "model" => model, "answer_chars" => answer.chars,
        "answer_truncated" => answer.state == "truncated", "prompt_shown" => false, "reply" => reply.first(REPLY_LIMIT)
      }
      if score.nil?
        return [ "judge_error", nil, "judge_response_unusable", "The judge's reply held no usable score.", evidence ]
      end

      scored(score, "The judge scored the answer #{number(score)}; the pass mark is #{PASS_THRESHOLD}.", evidence)
    end

    # Records one judge call on the result: its tokens, its cost or one
    # unpriced call, and the provider and model. For an automatic result the
    # cost is settled on the policy's period as well. A call that raised
    # reported no usage, though the provider may have billed it (a timeout
    # after the answer was generated), so it is an unpriced call: its cost
    # is unknown, and a cost cap closes on it. The cost is summed at the
    # column's six decimal places, as Budget.settle sums the period's.
    #
    # @return [String, nil] the model the call is recorded under
    def record_call!(response, input_tokens, output_tokens, period)
      provider = quietly { judge_provider }
      answered = response.model.presence if response.respond_to?(:model)
      model = answered || @evaluation.judge_model.presence || quietly { judge_requested_model }
      sets = [ "judge_provider = ?, judge_model = ?, updated_at = ?" ]
      values = [ provider&.to_s&.first(PROVIDER_LIMIT), model&.to_s&.first(MODEL_LIMIT), Time.current ]

      cost = nil
      if response
        estimate = ModelPricing.estimate_detailed(model: model, provider: provider, input_tokens: input_tokens, output_tokens: output_tokens)
        cost = estimate && estimate[:source] != "default" ? estimate[:cost] : nil
        sets << "judge_input_tokens = judge_input_tokens + ?, judge_output_tokens = judge_output_tokens + ?"
        values.push(input_tokens, output_tokens)
      end
      if cost
        sets << "judge_cost_usd = ROUND(COALESCE(judge_cost_usd, 0) + ?, 6)"
        values << cost.to_d
      else
        sets << "judge_unpriced_calls = judge_unpriced_calls + 1"
      end
      # The money is spent whoever holds the result now, so the policy's
      # period is settled before the fenced write.
      policy = period && result_policy
      TraceGrading::Budget.settle(policy, period: period, cost: cost) if policy

      fenced!(held.update_all([ sets.join(", "), *values ]))
      model
    end

    # --- Shared --------------------------------------------------------------

    def unreadable?(answer)
      %w[absent redacted].include?(answer.state)
    end

    def unreadable(answer)
      if answer.state == "redacted"
        return unscorable("content_redacted", "The answer was redacted before it was recorded.", "answer_state" => "redacted")
      end

      cause = answer.cause
      unscorable("content_not_captured", "No answer was captured: #{ABSENT_CAUSES.fetch(cause, 'nothing on the trace holds one')}.",
                 "answer_state" => answer.state, "cause" => cause)
    end

    def scored(score, detail, evidence)
      [ score >= PASS_THRESHOLD ? "passed" : "failed", score, nil, detail, evidence ]
    end

    def unscorable(reason, detail, evidence)
      [ "unscorable", nil, reason, detail, evidence ]
    end

    # A sentence for a criterion scored on a slope, which passes inside a
    # tolerance: it says when the bar itself was missed.
    def slope_detail(observed, bar, met, score)
      return "#{observed}; #{bar}." if met

      "#{observed}; #{bar}. That misses the bar #{score >= PASS_THRESHOLD ? 'but is within the tolerance' : 'by more than the tolerance'}."
    end

    def sentence(text)
      text.end_with?(".") ? text : "#{text}."
    end

    def number(value)
      rounded = value.to_f.round(4)
      rounded == rounded.to_i ? rounded.to_i.to_s : rounded.to_s
    end

    def config_of(criterion)
      config = criterion["config"]
      config.is_a?(Hash) ? config.stringify_keys : {}
    end
  end
end
