# frozen_string_literal: true

module ActionAgent
  # Used to check an evaluation's judge against the people who rated its
  # agent's traces (ActiveAgent::Evals::Calibration), and to keep the result
  # on the evaluation under config[CONFIG_KEY].
  #
  # A trace is an example when it holds a human label and its prompt and
  # answer were captured. The label is the reviewers' majority when any
  # dashboard user reviewed the trace, the end users' majority otherwise; a
  # tie is no label. Implicit signals are not labels: they say something went
  # wrong, not that the answer was bad.
  #
  # The judge is asked as the evaluation's own runs ask it. A scenario suite
  # passes a replay on its mean criterion score, at the suite's threshold. An
  # evaluation of sampled generations shows the judge the answer alone and
  # passes a sample only when every criterion does; its rule criteria are not
  # part of the check. A provider error fails the check, so a report never
  # rests on the answers the judge happened to reach. Judge calls made here
  # record no message bodies in telemetry: the rated content stays on its
  # trace and leaves with it.
  #
  # The stored result is ActiveAgent::Evals::Calibration#call's report without
  # the people's comments, which stay on the feedback so they leave with the
  # trace, plus:
  #
  #   "status"           "pending", "running", "complete" or "failed"
  #   "requested_at"     when the check was asked for
  #   "completed_at"     when it finished or failed
  #   "error"            why it failed
  #   "window_days"      how far back it read
  #   "limit"            the most examples it would judge
  #   "labelled"         traces in the window holding a label
  #   "without_content"  labelled traces read and left out for having no
  #                      captured prompt or answer
  #   "ratings"          the examples judged, by the people's rating
  #   "judge_usage"      what the judge spent (EvaluationRunnerService#judge_usage)
  #
  # Each disagreement's "id" is the trace's record id, beside its "trace_id".
  class JudgeCalibration < EvaluationRunnerService
    CONFIG_KEY = "calibration"
    DEFAULT_LIMIT = 20
    MAX_LIMIT = 50
    DEFAULT_WINDOW_DAYS = 30
    MAX_WINDOW_DAYS = 90
    LABEL_SOURCES = %w[reviewer end_user].freeze
    # Feedback rows read per check, newest first.
    CANDIDATE_LIMIT = 1_000
    BATCH_SIZE = 25
    # A check still pending or running after this long lost its worker, and
    # may be started again.
    STALE_AFTER = 30.minutes

    # Raised by .start! for a check that cannot begin, and by .apply! for a
    # suggestion that cannot be applied.
    class Refused < StandardError; end

    # Marks a check pending and queues it. Returns the stored state.
    #
    # @raise [Refused] when a check is already under way, or the evaluation's
    #   owner has no credentials for its judge
    def self.start!(evaluation, limit: DEFAULT_LIMIT, days: DEFAULT_WINDOW_DAYS)
      check_supported!(evaluation)
      begin
        available = new(evaluation).judge_provider.present?
      rescue ArgumentError => e
        raise Refused, e.message
      end
      raise Refused, "Checking the judge needs provider credentials (add a provider API key in Settings)" unless available

      token = SecureRandom.hex(8)
      state = nil
      evaluation.with_lock do
        current = evaluation.config[CONFIG_KEY].to_h
        raise Refused, "A check of this evaluation's judge is already under way" if under_way?(current)

        state = { "status" => "pending", "token" => token, "requested_at" => Time.current.iso8601,
                  "limit" => limit.to_i.clamp(1, MAX_LIMIT), "window_days" => days.to_i.clamp(1, MAX_WINDOW_DAYS) }
        evaluation.update!(config: evaluation.config.merge(CONFIG_KEY => state))
      end
      JudgeCalibrationJob.perform_later(evaluation.id, token)
      state
    end

    # Check again when the job starts. The web process and worker can have
    # different framework versions or host adapter settings during a deploy.
    def self.check_supported!(evaluation)
      unless ActiveAgent::Evals.const_defined?(:Calibration, false)
        raise Refused, "Upgrade the activeagent gem to 1.10.0 or later to check the judge"
      end
      if evaluation.scenario_suite? && ActionAgent.scenario_evaluation_adapter_resolver&.call(evaluation)
        raise Refused, "This suite uses a host adapter. Run calibration with the judge supplied by the host application."
      end
    end

    def self.under_way?(state)
      return false unless %w[pending running].include?(state["status"])

      requested = Time.zone.parse(state["requested_at"].to_s)
      requested.present? && requested > STALE_AFTER.ago
    rescue ArgumentError
      false
    end

    # Runs the check +token+ names, unless another worker took it or a newer
    # check replaced it.
    def self.call(evaluation, token)
      new(evaluation).call(token)
    end

    # Writes the suggestion for the criterion +key+ into the evaluation's
    # criteria: a reworded prompt for an existing criterion, or a new
    # llm_judge criterion. The criterion records what it replaced under
    # "revised". Returns the changed criterion.
    #
    # @raise [Refused] when the stored check holds no unapplied suggestion for +key+
    def self.apply!(evaluation, key)
      criterion = nil
      evaluation.with_lock do
        state = evaluation.config[CONFIG_KEY].to_h.deep_dup
        suggestion = Array(state["suggestions"]).find { |row| row["key"] == key.to_s && row["applied_at"].blank? }
        raise Refused, "No suggestion for #{key.to_s.truncate(64)} is waiting to be applied" unless suggestion

        now = Time.current.iso8601
        criteria = evaluation.criteria.deep_dup
        criterion = criteria.find { |row| row["key"] == suggestion["key"] }
        if criterion.nil?
          criterion = { "key" => suggestion["key"], "type" => "llm_judge", "config" => {} }
          criteria << criterion
        end
        criterion["revised"] = { "from" => criterion.dig("config", "prompt"), "at" => now, "source" => CONFIG_KEY }
        criterion["config"] = criterion["config"].to_h.merge("prompt" => suggestion["prompt"])
        suggestion["applied_at"] = now
        evaluation.update!(criteria: criteria, config: evaluation.config.merge(CONFIG_KEY => state))
      end
      criterion
    end

    # The stored check as a caller reads it, `{ "status" => "none" }` before
    # the first one. Each disagreement whose trace is still among +traces+,
    # the traces the caller may see, gains the person's "comment" and the
    # trace's "preview" (`input` and `output`, one line each); any other is
    # marked "trace_missing".
    def self.report(evaluation, traces)
      state = evaluation.config[CONFIG_KEY].to_h.except("token")
      return { "status" => "none" } if state.empty?

      if %w[pending running].include?(state["status"])
        state["retryable"] = !under_way?(state)
      end

      ids = Array(state["disagreements"]).map { |row| row["id"].to_i }
      records = traces.where(id: ids).index_by(&:id)
      comments = labels(records.keys)
      state.merge(
        "disagreements" => Array(state["disagreements"]).map do |row|
          trace = records[row["id"].to_i]
          next row.merge("trace_missing" => true) unless trace

          prompt, answer = exchange(trace)
          row.merge("comment" => comments.dig(trace.id, :comment),
                    "preview" => { "input" => InteractionPreview.line(prompt), "output" => InteractionPreview.line(answer) })
        end
      )
    end

    # The human label of each of +trace_ids+ that holds one:
    #
    #   { trace record id => { rating:, source:, comment:, at: } }
    #
    # `comment` is the newest comment left with the winning rating.
    def self.labels(trace_ids, limit: nil)
      rows = InteractionFeedback.where(telemetry_trace_id: trace_ids, source: LABEL_SOURCES)
                                .order(created_at: :desc, id: :desc)
      rows = rows.limit(limit) if limit
      rows.group_by(&:telemetry_trace_id).filter_map do |trace_id, feedback|
        label = label_from(feedback)
        [ trace_id, label ] if label
      end.to_h
    end

    def self.label_from(feedback)
      LABEL_SOURCES.each do |source|
        votes = feedback.select { |row| row.source == source }
        next if votes.empty?

        positive = votes.count { |row| row.rating == "positive" }
        negative = votes.size - positive
        return nil if positive == negative

        rating = positive > negative ? "positive" : "negative"
        winning = votes.select { |row| row.rating == rating }
        return { rating: rating, source: source, comment: winning.filter_map { |row| row.comment.presence }.first,
                 at: winning.first.created_at }
      end
      nil
    end
    private_class_method :label_from

    def self.exchange(trace)
      TraceInteractionSerializer.new(trace).captured_exchange
    end

    def call(token)
      return unless claim!(token)

      self.class.check_supported!(@evaluation)
      examples = collect_examples
      report = if examples.empty?
        { "examples" => 0, "scored" => 0, "agreement" => nil, "disagreements" => [], "suggestions" => [] }
      else
        without_telemetry_bodies do
          ActiveAgent::Evals::Calibration.new(judge: run_judge, criteria: @evaluation.criteria, examples: examples.values, **pass_rule).call
        end
      end
      finish!(token, stored(report, examples).merge("status" => "complete"))
    rescue StandardError => e
      finish!(token, "status" => "failed", "error" => e.message.to_s.truncate(500))
      raise
    end

    private

    def claim!(token)
      @evaluation.with_lock do
        state = @evaluation.config[CONFIG_KEY].to_h
        next false unless state["status"] == "pending" && state["token"] == token

        @window_days = state["window_days"].to_i.clamp(1, MAX_WINDOW_DAYS)
        @limit = state["limit"].to_i.clamp(1, MAX_LIMIT)
        @evaluation.update!(config: @evaluation.config.merge(CONFIG_KEY => state.merge("status" => "running")))
        true
      end
    end

    # Merges +result+ into the stored state, unless a newer check replaced
    # this one meanwhile.
    def finish!(token, result)
      @evaluation.with_lock do
        state = @evaluation.config[CONFIG_KEY].to_h
        next unless state["token"] == token

        state = state.merge(result).merge("completed_at" => Time.current.iso8601)
        @evaluation.update!(config: @evaluation.config.merge(CONFIG_KEY => state))
      end
    end

    # trace record id => the example it makes, up to the limit: half from the
    # newest traces rated negative and half from the newest rated positive,
    # then the newest of whichever remain.
    def collect_examples
      traces = @evaluation.agent
        .telemetry_traces(ActionAgent.trace_model.for_account(ActionAgent.tenant_for(owner)))
        .where(timestamp: @window_days.days.ago..)
      labels = self.class.labels(traces.select(:id), limit: CANDIDATE_LIMIT).sort_by { |_id, label| label[:at] }.reverse
      @labelled = labels.size
      @without_content = 0

      quota = (@limit / 2.0).ceil
      by_rating = labels.group_by { |_id, label| label[:rating] }
      examples = {}
      remaining = %w[negative positive].flat_map do |rating|
        candidates = by_rating.fetch(rating, [])
        candidates.drop(take_examples!(examples, traces, candidates, [ quota, @limit - examples.size ].min))
      end
      take_examples!(examples, traces, remaining.sort_by { |_id, label| label[:at] }.reverse, @limit - examples.size)
      examples
    end

    # Adds up to +count+ of +candidates+ to +examples+, skipping the traces
    # with no captured exchange. Returns how many candidates it read.
    def take_examples!(examples, traces, candidates, count)
      read = 0
      target = examples.size + count
      candidates.each_slice(BATCH_SIZE) do |slice|
        break if examples.size >= target

        records = traces.where(id: slice.map(&:first)).index_by(&:id)
        slice.each do |id, label|
          break if examples.size >= target

          read += 1
          trace = records[id]
          exchange = trace && self.class.exchange(trace)
          next @without_content += 1 unless exchange

          examples[id] = { id: id.to_s, prompt: exchange.first, answer: exchange.last, rating: label[:rating], comment: label[:comment] }
        end
      end
      read
    end

    def stored(report, examples)
      trace_ids = ActionAgent.trace_model.where(id: examples.keys).pluck(:id, :trace_id).to_h
      report.merge(
        "disagreements" => report["disagreements"].map do |row|
          row.except("comment").merge("trace_id" => trace_ids[row["id"].to_i])
        end,
        "labelled" => @labelled,
        "without_content" => @without_content,
        "ratings" => examples.values.map { |example| example[:rating] }.tally,
        "judge" => (judge_display_label if examples.any?),
        "judge_usage" => judge_usage
      ).compact
    end

    # The pass rule and threshold of this evaluation's runs. Empty on a
    # framework older than the rule, which then checks by the mean at 0.7.
    def pass_rule
      parameters = ActiveAgent::Evals::Calibration.instance_method(:initialize).parameters
      return {} unless parameters.include?([ :key, :pass_rule ])
      return { pass_rule: :every, pass_threshold: PASS_THRESHOLD } unless @evaluation.scenario_suite?

      { pass_rule: :mean, pass_threshold: ScenarioEvaluationRunner.new(@evaluation).pass_threshold }
    end

    def without_telemetry_bodies(&block)
      ActiveAgent::Telemetry.respond_to?(:without_bodies) ? ActiveAgent::Telemetry.without_bodies(&block) : yield
    end

    def run_judge
      @evaluation.scenario_suite? ? evals_judge : SampleJudge.new(evals_judge, method(:sample_score))
    end

    # A failed scoring call raises, which fails the check. A failed revision
    # only costs its suggestion.
    def evals_judge
      @evals_judge ||= ActiveAgent::Evals::Judge.new(label: judge_display_label, strict: true) do |instructions:, prompt:, kind:|
        judge_generate(kind, message: prompt, instructions: instructions).message&.content
      rescue StandardError => e
        raise unless kind == :revise

        Rails.logger.warn("[JudgeCalibration] Revision failed: #{e.class} - #{e.message}")
        nil
      end
    end

    # What EvaluationRunnerService#llm_judge_score asks of a sampled
    # generation, without its rescue.
    def sample_score(criterion, answer)
      response = judge_generate(:score, message: judge_prompt(criterion, Sample.new(answer)), instructions: SAMPLE_SCORE_INSTRUCTIONS)
      parse_judge_score(response.message&.content)
    end

    Sample = Struct.new(:content)

    # The evals judge, scoring a criterion the way a sample run does.
    class SampleJudge < SimpleDelegator
      def initialize(judge, score)
        super(judge)
        @score = score
      end

      def score_criterion(criterion:, answer:, **)
        @score.call(criterion, answer) if answer.present?
      end
    end
  end
end
