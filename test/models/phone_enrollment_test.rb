require "test_helper"

class PhoneEnrollmentTest < ActiveSupport::TestCase

  setup do
    @account = accounts(:personal_account)
    @owner = users(:user_1)
    @secret = new_secret
    @digest = PhoneEnrollment.digest(@secret)
  end

  test "the page's grant enrols one phone with no residents and nothing on, and only the secret redeems it" do
    _grant, token = open!
    assert_nil PhoneEnrollment.redeem!(token, new_secret, "req-1"), "the digest alone is not the secret"
    assert_nil PhoneEnrollment.redeem!(token, @secret, "another-request")

    response = PhoneEnrollment.redeem!(token, @secret, "req-1")
    device = CompanionDevice.authenticate(response.fetch("device_credential"))
    assert_equal "phone", device.kind
    assert_equal @account, device.account
    assert_equal @owner.id, device.owner_user_id
    assert_equal({ "residents" => [] }, device.policy)
    assert_not device.camera_enabled
    assert_not device.mic_enabled
    assert_equal %w[camera], device.offered_capabilities
    assert_raises(CompanionOperation::Refused) do
      CompanionOperation.start!(device: device, agent: agents(:research_assistant), kind: "drives", arguments: {})
    end

    # The ordinary computer enrolment route won't take a phone's grant.
    assert_nil CompanionEnrollmentGrant.enroll!(token, "req-1")
  end

  test "a lost response is given again only while it is still the device's credential" do
    _grant, token = open!
    first = PhoneEnrollment.redeem!(token, @secret, "req-1")
    assert_equal first, PhoneEnrollment.redeem!(token, @secret, "req-1")

    _again, second_token = open!(request_id: "req-2")
    PhoneEnrollment.redeem!(second_token, @secret, "req-2")
    assert_nil PhoneEnrollment.redeem!(token, @secret, "req-1"), "a rotated credential is not handed out again"
  end

  test "enrolling again from the same installation rotates the same device instead of making another" do
    _grant, token = open!
    first = PhoneEnrollment.redeem!(token, @secret, "req-1")
    _grant, token = open!(request_id: "req-2")
    second = PhoneEnrollment.redeem!(token, @secret, "req-2")

    assert_equal first["device_id"], second["device_id"]
    assert_equal 1, CompanionDevice.where(kind: "phone", installation_digest: @digest).count
    assert_nil CompanionDevice.authenticate(first["device_credential"])
    assert CompanionDevice.authenticate(second["device_credential"])
  end

  test "two live phone devices for one installation in one house can't exist" do
    _grant, token = open!
    device = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))
    grant, = open!(request_id: "req-2")
    assert_raises(ActiveRecord::RecordNotUnique) do
      CompanionDevice.create!(account: @account, companion_enrollment_grant: grant, name: "Duplicate",
        policy: { "residents" => [] }, credential_digest: CompanionDevice.digest(CompanionDevice.generate_credential),
        kind: "phone", installation_digest: device.installation_digest)
    end
  end

  test "another person enrolling the same phone revokes the previous person's devices on it" do
    @account = accounts(:team_account)
    other = users(:existing_user)
    _grant, token = open!
    mine = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))

    _grant, token = open!(user: other, request_id: "req-2")
    theirs = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-2").fetch("device_credential"))

    assert_not_equal mine.id, theirs.id
    assert_equal other.id, theirs.owner_user_id
    assert mine.reload.revoked_at
    assert_equal "superseded", mine.revoke_reason

    # Superseded is not removed: the first person signing back in takes it back.
    _grant, token = open!(request_id: "req-3")
    assert PhoneEnrollment.redeem!(token, @secret, "req-3")
    assert_equal "superseded", theirs.reload.revoke_reason
  end

  test "a device credential acts only for its own house and person" do
    _grant, token = open!
    device = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))
    assert_equal @account.id, device.account_id
    assert_not_includes CompanionDevice.where(account: accounts(:team_account)), device

    # When its person leaves the house, the phone stops acting there, and
    # its credential stops authenticating.
    @account = accounts(:team_account)
    member = users(:existing_user)
    _grant, token = open!(user: member, request_id: "req-2")
    credential = PhoneEnrollment.redeem!(token, @secret, "req-2").fetch("device_credential")
    theirs = CompanionDevice.authenticate(credential)
    assert theirs
    member.confirmed_memberships.find_by(account: @account).destroy!
    assert_not theirs.reload.active?
    assert_nil CompanionDevice.authenticate(credential)
  end

  test "only a confirmed member of the house can open a phone's enrolment" do
    error = assert_raises(PhoneEnrollment::Refused) { open!(user: users(:existing_user)) }
    assert_equal "not_member", error.code
  end

  test "a phone removed on the Devices page stays removed until its person adds it again" do
    _grant, token = open!
    device = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))
    device.apply_control!("revoke")

    error = assert_raises(PhoneEnrollment::Refused) { open!(request_id: "req-2") }
    assert_equal "removed", error.code

    _grant, token = open!(request_id: "req-3", readd: true)
    again = PhoneEnrollment.redeem!(token, @secret, "req-3")
    assert_not_equal device.obfuscated_id, again["device_id"]
  end

  test "removing a phone invalidates already-open grants, including an earlier readd grant" do
    _grant, token = open!
    device = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))
    _pending, pending_token = open!(request_id: "req-2")
    _pending_readd, pending_readd_token = open!(request_id: "req-3", readd: true)

    device.apply_control!("revoke")

    assert_nil PhoneEnrollment.redeem!(pending_token, @secret, "req-2")
    assert_nil PhoneEnrollment.redeem!(pending_readd_token, @secret, "req-3")
    assert_equal 0, CompanionDevice.where(kind: "phone", installation_digest: @digest, revoked_at: nil).count

    # A fresh explicit readd after the removal succeeds.
    fresh_grant, fresh_token = open!(request_id: "req-4", readd: true)
    assert fresh_grant.readd?
    assert PhoneEnrollment.redeem!(fresh_token, @secret, "req-4")
  end

  test "a person's removal persists even after another person binds the same installation in the house" do
    @account = accounts(:team_account)
    other = users(:existing_user)

    _grant, token = open!
    mine = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))
    mine.apply_control!("revoke")

    _other_grant, other_token = open!(user: other, request_id: "req-2")
    theirs = CompanionDevice.authenticate(PhoneEnrollment.redeem!(other_token, @secret, "req-2").fetch("device_credential"))
    assert theirs.active?

    assert PhoneEnrollment.removed_for?(@account, @owner, @digest)
    error = assert_raises(PhoneEnrollment::Refused) { open!(request_id: "req-3") }
    assert_equal "removed", error.code

    # Even a non-readd grant already persisted cannot bypass the removal check at redemption.
    forged_token = "#{CompanionEnrollmentGrant::TOKEN_PREFIX}#{SecureRandom.urlsafe_base64(32)}"
    CompanionEnrollmentGrant.create!(account: @account, created_by_user: @owner, kind: "phone",
      name: "Daniel's iPhone", device_request_id: "req-4", policy: { "residents" => [] },
      expires_at: PhoneEnrollment::LIFETIME.from_now, installation_digest: @digest, readd: false,
      offered_capabilities: PhoneEnrollment::CAPABILITIES, token_digest: Digest::SHA256.hexdigest(forged_token))
    assert_nil PhoneEnrollment.redeem!(forged_token, @secret, "req-4")
    assert theirs.reload.active?

    # Explicit readd succeeds and supersedes the other person's binding.
    _readd_grant, readd_token = open!(request_id: "req-5", readd: true)
    assert PhoneEnrollment.redeem!(readd_token, @secret, "req-5")
    assert_equal "superseded", theirs.reload.revoke_reason
  end

  test "sign-out and supersede end outstanding enrolment grants for that person on the installation" do
    @account = accounts(:team_account)
    other = users(:existing_user)

    _grant, token = open!
    device = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))
    _stale_same_house, stale_same_token = open!(request_id: "req-2")
    _stale_other_house, stale_other_token = PhoneEnrollment.open!(account: accounts(:personal_account), user: @owner,
      installation_digest: @digest, name: "Daniel's iPhone", request_id: "req-3")

    device.revoke!(reason: "signed_out")

    assert_nil PhoneEnrollment.redeem!(stale_same_token, @secret, "req-2")
    assert_nil PhoneEnrollment.redeem!(stale_other_token, @secret, "req-3")

    # Fresh enrolment after sign-out succeeds, then supersede invalidates any new pending grant.
    _fresh, fresh_token = open!(request_id: "req-4")
    assert PhoneEnrollment.redeem!(fresh_token, @secret, "req-4")
    _before_supersede, before_supersede_token = open!(request_id: "req-5")

    _other_grant, other_token = open!(user: other, request_id: "req-6")
    assert PhoneEnrollment.redeem!(other_token, @secret, "req-6")

    assert_nil PhoneEnrollment.redeem!(before_supersede_token, @secret, "req-5")
  end

  test "signing out in the app is not a removal" do
    _grant, token = open!
    device = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))
    device.revoke!(reason: "signed_out")
    _grant, token = open!(request_id: "req-2")
    assert PhoneEnrollment.redeem!(token, @secret, "req-2")
  end

  test "a phone that was renamed keeps its name when its person signs in again" do
    _grant, token = open!
    device = CompanionDevice.authenticate(PhoneEnrollment.redeem!(token, @secret, "req-1").fetch("device_credential"))
    device.rename!("Kitchen phone", actor: @owner)
    device.revoke!(reason: "signed_out")
    _grant, token = open!(request_id: "req-2")
    assert_equal "Kitchen phone", PhoneEnrollment.redeem!(token, @secret, "req-2").fetch("name")
  end

  test "an expired grant, a disabled house and a malformed digest are refused" do
    _grant, token = open!
    travel PhoneEnrollment::LIFETIME + 1.second
    assert_nil PhoneEnrollment.redeem!(token, @secret, "req-1")
    travel_back

    assert_equal "invalid", assert_raises(PhoneEnrollment::Refused) { open!(digest: "nope") }.code
    _grant, token = open!(request_id: "req-2")
    @account.update_columns(disabled_at: Time.current)
    assert_nil PhoneEnrollment.redeem!(token, @secret, "req-2")
  end

  private

  def open!(user: @owner, request_id: "req-1", digest: @digest, readd: false)
    PhoneEnrollment.open!(account: @account, user: user, installation_digest: digest, name: "Daniel's iPhone",
      request_id: request_id, readd: readd)
  end

  def new_secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"

end
