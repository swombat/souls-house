require "test_helper"

class PhoneEnrollmentConcurrencyTest < ActiveSupport::TestCase

  self.use_transactional_tests = false

  test "concurrent cross-house redemptions for different owners with no live row leave one binding" do
    secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    digest = PhoneEnrollment.digest(secret)

    _grant_a, token_a = PhoneEnrollment.open!(account: accounts(:personal_account), user: users(:user_1),
      installation_digest: digest, name: "Phone A", request_id: "race-a")
    _grant_b, token_b = PhoneEnrollment.open!(account: accounts(:existing_user_account), user: users(:existing_user),
      installation_digest: digest, name: "Phone B", request_id: "race-b")

    results = race([ [ token_a, "race-a" ], [ token_b, "race-b" ] ]) do |token, request_id|
      PhoneEnrollment.redeem!(token, secret, request_id)
    end

    assert_equal 2, results.compact.size
    devices = CompanionDevice.where(kind: "phone", installation_digest: digest).order(:id).to_a
    assert_equal 2, devices.size
    live = devices.select { |d| d.revoked_at.nil? }
    revoked = devices.select { |d| d.revoked_at.present? }
    assert_equal 1, live.size
    assert_equal 1, revoked.size
    assert_equal "superseded", revoked.first.revoke_reason
  ensure
    if digest
      device_ids = CompanionDevice.where(installation_digest: digest).pluck(:id)
      grant_ids = CompanionEnrollmentGrant.where(installation_digest: digest).pluck(:id)
      AuditLog.where(auditable_type: "CompanionDevice", auditable_id: device_ids).delete_all if device_ids.any?
      AuditLog.where(auditable_type: "CompanionEnrollmentGrant", auditable_id: grant_ids).delete_all if grant_ids.any?
      CompanionDevice.where(id: device_ids).delete_all if device_ids.any?
      CompanionEnrollmentGrant.where(id: grant_ids).delete_all if grant_ids.any?
    end
  end

  private

  def race(items)
    ready, start = Queue.new, Queue.new
    workers = items.map do |item|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          yield item
        end
      end
    end
    items.size.times { ready.pop }
    items.size.times { start << true }
    workers.map(&:value)
  ensure
    workers&.each(&:join)
  end

end
