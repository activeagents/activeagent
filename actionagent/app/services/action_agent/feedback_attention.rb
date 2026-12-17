# frozen_string_literal: true

module ActionAgent
  # Used to rank the traces in a window that most need a person to look at
  # them, and the end users and sessions those traces belong to.
  #
  # A trace earns points for each negative InteractionFeedback on it, weighted
  # by source (WEIGHTS), and for having failed (ERROR_WEIGHT). A trace a
  # reviewer marked positive is dismissed: it has been looked at and judged
  # fine, so it leaves the ranking whatever else it carries.
  #
  # The end user and session of a trace come from its root span's `user.id`
  # and `session.id` attributes, the OpenTelemetry names. Feedback's own
  # `user_reference` names the user when the trace does not.
  class FeedbackAttention
    WEIGHTS = { "end_user" => 3, "reviewer" => 3, "implicit" => 2 }.freeze
    ERROR_WEIGHT = 2
    # Negative feedback rows and failed traces read per report, newest first.
    CANDIDATE_LIMIT = 1_000
    DEFAULT_LIMIT = 50
    MAX_LIMIT = 200
    GROUP_LIMIT = 20
    SOURCES_ORDER = %w[end_user implicit reviewer].freeze
    REASON_LABELS = { "end_user" => "thumbs down", "implicit" => "implicit signal", "reviewer" => "marked bad" }.freeze
    USER_ATTRIBUTE = "user.id"
    SESSION_ATTRIBUTE = "session.id"

    # traces  the relation of traces the caller may see
    def initialize(traces, from:, to:, limit: DEFAULT_LIMIT)
      @traces = traces.where(timestamp: from...to)
      @from = from
      @to = to
      @limit = limit.to_i.clamp(1, MAX_LIMIT)
    end

    def as_json(*)
      entries = ranked_entries
      shown = entries.first(@limit)
      {
        from: @from.iso8601, to: @to.iso8601,
        traces: shown.map { |entry| entry[:payload] },
        users: grouped(entries, :user_reference),
        sessions: grouped(entries, :session_id),
        total: entries.size,
        truncated: entries.size > shown.size || @candidates_truncated
      }
    end

    private

    # Every candidate trace still standing after dismissals, highest score
    # first and newest first within a score.
    def ranked_entries
      tallies = tally_candidates
      candidates = @traces.where(id: tallies.keys).reorder(nil)
      entries = candidates.find_each(batch_size: 100).map { |trace| entry_for(trace, tallies.fetch(trace.id)) }
      entries.sort_by { |entry| [ -entry[:score], -entry[:timestamp].to_f ] }
    end

    # trace id => what was observed about it, for the traces that have
    # negative feedback or failed. The display limit applies after grouping and ranking.
    def tally_candidates
      tallies = Hash.new { |hash, id| hash[id] = { score: 0, negative: Hash.new(0), signals: [], users: [], comment: nil, error: false } }

      negative = feedback_scope.negative.order(created_at: :desc, id: :desc).limit(CANDIDATE_LIMIT + 1).to_a
      failed = @traces.with_errors.recent.limit(CANDIDATE_LIMIT + 1).pluck(:id)
      @candidates_truncated = negative.size > CANDIDATE_LIMIT || failed.size > CANDIDATE_LIMIT

      negative.first(CANDIDATE_LIMIT).each do |row|
        tally = tallies[row.telemetry_trace_id]
        tally[:score] += WEIGHTS.fetch(row.source, 0)
        tally[:negative][row.source] += 1
        tally[:signals] << row.signal if row.signal.present?
        tally[:users] << row.user_reference if row.user_reference.present? && row.source != "reviewer"
        tally[:comment] ||= row.comment.presence
      end
      failed.first(CANDIDATE_LIMIT).each do |id|
        tallies[id][:score] += ERROR_WEIGHT
        tallies[id][:error] = true
      end

      return tallies unless InteractionFeedback.sources?

      dismissed = feedback_scope.from_source("reviewer").where(rating: "positive", telemetry_trace_id: tallies.keys).pluck(:telemetry_trace_id)
      tallies.except(*dismissed)
    end

    def feedback_scope
      InteractionFeedback.where(telemetry_trace_id: @traces.select(:id))
    end

    def entry_for(trace, tally)
      attributes = root_attributes(trace)
      user = tally[:users].first || attributes[USER_ATTRIBUTE].presence
      session = attributes[SESSION_ATTRIBUTE].presence
      attention = {
        score: tally[:score],
        reasons: reasons_for(tally),
        negative: SOURCES_ORDER.index_with { |source| tally[:negative][source] },
        signals: tally[:signals].uniq,
        error: tally[:error],
        reviewed: tally[:negative]["reviewer"].positive?,
        comment: tally[:comment],
        user_reference: user&.to_s,
        session_id: session&.to_s
      }
      {
        score: tally[:score], timestamp: trace.timestamp, user_reference: attention[:user_reference],
        session_id: attention[:session_id], negative: tally[:negative].values.sum,
        payload: TelemetryTraceSerializer.row(trace).merge(attention: attention)
      }
    end

    def reasons_for(tally)
      reasons = SOURCES_ORDER.filter_map do |source|
        count = tally[:negative][source]
        next if count.zero?

        count == 1 || source == "reviewer" ? REASON_LABELS[source] : "#{count} × #{REASON_LABELS[source]}"
      end
      reasons << "failed" if tally[:error]
      reasons
    end

    def root_attributes(trace)
      spans = Array(trace.spans)
      root = spans.find { |span| span["parent_span_id"].nil? } || spans.first || {}
      root["attributes"].is_a?(Hash) ? root["attributes"] : {}
    end

    # The +key+ values the entries share, worst first: how many flagged
    # traces each has, their summed score and when the latest one ran.
    def grouped(entries, key)
      entries.select { |entry| entry[key].present? }.group_by { |entry| entry[key] }.map do |value, group|
        {
          key => value,
          traces: group.size,
          score: group.sum { |entry| entry[:score] },
          negative: group.sum { |entry| entry[:negative] },
          last_seen: group.map { |entry| entry[:timestamp] }.compact.max&.iso8601
        }
      end.sort_by { |row| [ -row[:score], row[key].to_s ] }.first(GROUP_LIMIT)
    end
  end
end
