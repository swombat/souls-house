require "test_helper"
require "support/field_ocr_helpers"
require "timeout"

# Two workers reserving at once must not both take the last of the house's
# daily allowance (FieldOcr.reserve! holds one lock over the ledger).
class FieldOcrConcurrencyTest < ActiveSupport::TestCase

  include FieldOcrHelpers

  self.use_transactional_tests = false

  setup do
    @setting_was = Setting.instance.attributes.slice("field_ocr_enabled", "field_ocr_enabled_at", "field_ocr_daily_usd_ceiling")
    @account = Account.create!(name: "OCR race #{SecureRandom.hex(4)}", account_type: "team")
    enable_field_ocr(ceiling: BigDecimal("0.004"))
    @file = field_pdf(@account, "mixed.pdf")
  end

  teardown do
    disable_field_ocr
    FieldOcrCall.where(account: @account).delete_all
    FieldFilePage.where(field_file: @file).delete_all
    @file.file.purge
    FieldFile.where(id: @file.id).delete_all
    @account.destroy!
    Setting.instance.update_columns(@setting_was)
  end

  test "only one of two simultaneous reservations fits the ceiling" do
    assert_equal "LimitReached", while_reserving_page(3) { FieldOcr.reserve!(FieldFile.find(@file.id), 4) }
    assert_equal 1, FieldOcrCall.where(account: @account).count
  end

  test "two workers on the same page: one call, the other sees it in flight" do
    Setting.instance.update!(field_ocr_daily_usd_ceiling: 1)

    assert_equal :in_flight, while_reserving_page(3) { FieldOcr.reserve!(FieldFile.find(@file.id), 3) }
    assert_equal 1, FieldOcrCall.where(account: @account).count
  end

  private

  # Reserves the page in a transaction left open until the block, on another
  # connection, is waiting for the ledger's lock; without that lock the block
  # runs straight through and can't see the uncommitted reservation. Starting
  # two threads together isn't enough: they rarely overlap, and the test
  # passed with the lock removed. => what the block came to
  def while_reserving_page(number, &second)
    worker = nil
    FieldOcrCall.transaction do
      assert_instance_of FieldOcrCall, FieldOcr.reserve!(FieldFile.find(@file.id), number)
      worker, pid = on_connection(&second)
      wait_until_blocked_or_done(worker, pid)
    end
    worker.value
  ensure
    worker&.join
  end

  def on_connection
    ready = Queue.new
    worker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        ready << connection.select_value("SELECT pg_backend_pid()")
        yield
      rescue FieldOcr::LimitReached
        "LimitReached"
      end
    end
    [ worker, Timeout.timeout(10) { ready.pop } ]
  end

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
