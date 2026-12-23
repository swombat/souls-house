require "test_helper"
require "support/field_ocr_helpers"
require "support/overlapping_transactions"

# Two workers reserving at once must not both take the last of the house's
# daily allowance (FieldOcr.reserve! holds one lock over the ledger).
class FieldOcrConcurrencyTest < ActiveSupport::TestCase

  include FieldOcrHelpers
  include OverlappingTransactions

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
    assert_equal [ "FieldOcrCall", "LimitReached" ], overlapping(-> { reserve(3) }, -> { reserve(4) })
    assert_equal 1, FieldOcrCall.where(account: @account).count
  end

  test "two workers on the same page: one call, the other sees it in flight" do
    Setting.instance.update!(field_ocr_daily_usd_ceiling: 1)

    assert_equal [ "FieldOcrCall", :in_flight ], overlapping(-> { reserve(3) }, -> { reserve(3) })
    assert_equal 1, FieldOcrCall.where(account: @account).count
  end

  private

  def reserve(page)
    result = FieldOcr.reserve!(FieldFile.find(@file.id), page)
    result.is_a?(FieldOcrCall) ? "FieldOcrCall" : result
  rescue FieldOcr::LimitReached
    "LimitReached"
  end

end
