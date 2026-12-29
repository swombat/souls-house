# Counts what a block asks the database, by the shape of each query, so a test
# can say "this costs the same however many rows there are" and not "this
# costs fewer than N". A ceiling passes while a query per row is still there,
# as long as the test's rows are few (docs/code-health.md).
#
# Shapes: bound values and literal numbers are dropped, and an IN list of any
# length is one shape, because a preload for forty rows is still one query.
# For that to work, whatever should not cost a query per row has to grow
# between the two runs, and the small run needs at least two of it: Rails
# preloads one row with `id = ?` and several with `id IN (...)`, and those are
# different shapes. More messages from one person does not grow the set of
# people; a query per speaker only shows when the speakers differ.
#
# The block runs with Rails' query cache off, so every query is counted and a
# second measurement cannot be answered from what the first one loaded.
module QueryShape

  IGNORED = %w[SCHEMA TRANSACTION].freeze

  def query_shapes
    shapes = Hash.new(0)
    counter = lambda do |*, payload|
      next if IGNORED.include?(payload[:name])

      shapes[QueryShape.shape_of(payload[:sql])] += 1
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { ActiveRecord::Base.uncached { yield } }
    shapes
  end

  # The two blocks do the same work over a small and a large set of rows.
  # Each must run the same queries the same number of times.
  def assert_same_query_shapes(small, large, message = nil)
    grew = large.filter_map do |shape, count|
      "#{small[shape]} -> #{count}: #{shape}" if count != small[shape]
    end
    grew += (small.keys - large.keys).map { |shape| "#{small[shape]} -> 0: #{shape}" }

    assert_empty grew, [ message, "Queries whose count changed with the number of rows:" ].compact.join("\n")
  end

  def self.shape_of(sql)
    sql.gsub(/\$\d+/, "?").gsub(/\b\d+\b/, "?").gsub(/'(?:[^']|'')*'/, "?")
       .gsub(/IN \((?:\?(?:, )?)+\)/, "IN (?)").squish
  end

end
