require "timeout"

# Two transactions that really overlap, for tests of a lock that has to keep
# them apart. Two threads released together mostly don't: the first is often
# done before the second reads, and the test then passes with the lock deleted.
#
# Needs self.use_transactional_tests = false.
module OverlappingTransactions

  # Runs first, and holds its transaction open until second, on another
  # connection, is waiting on a database lock. Without the lock second runs to
  # its end and can't see first's uncommitted work, which is the race itself.
  # Both are callables that turn their own refusals into values.
  # => [ first's value, second's value ]
  def overlapping(first, second)
    value = worker = nil
    ActiveRecord::Base.transaction do
      value = first.call
      ready = Queue.new
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          ready << connection.select_value("SELECT pg_backend_pid()")
          second.call
        end
      end
      wait_until_blocked_or_done(worker, Timeout.timeout(10) { ready.pop })
    end
    [ value, worker.value ]
  ensure
    worker&.join
  end

  private

  def wait_until_blocked_or_done(worker, pid)
    ActiveRecord::Base.uncached do
      Timeout.timeout(10) do
        while worker.alive?
          break if ActiveRecord::Base.connection.select_value("SELECT cardinality(pg_blocking_pids(#{Integer(pid)})) > 0")
          Thread.pass
        end
      end
    end
  end

end
