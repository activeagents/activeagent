# frozen_string_literal: true

module ActionAgent
  # Aggregate runs and traces against the same local midnights used to label
  # the charts. A local day can span 23 or 25 hours at a DST transition.
  class DailyUsage
    def initialize(start_date)
      @days = (start_date.to_date..Date.current).index_with { |day| { date: day.iso8601, count: 0, tokens: 0 } }
    end

    def rows
      @days.values
    end

    def add(scope, timestamp:, tokens:)
      column = scope.klass.arel_table[timestamp]
      # Bound the size of the SQL CASE for long windows. Each query reads
      # only its time range and returns at most one aggregate per day.
      @days.each_key.each_slice(31) do |days|
        midnights = days.map(&:in_time_zone)
        midnights << days.last.tomorrow.in_time_zone
        bucket = Arel::Nodes::Case.new
        days.size.times { |i| bucket.when(column.lt(midnights[i + 1])).then(i) }

        scope.where(timestamp => midnights.first...midnights.last).group(bucket)
          .pluck(bucket, Arel.star.count, tokens.sum).each do |index, count, token_sum|
            row = @days.fetch(days.fetch(index))
            row[:count] += count
            row[:tokens] += token_sum.to_i
          end
      end
    end
  end
end
