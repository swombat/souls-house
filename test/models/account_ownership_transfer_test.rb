require "test_helper"

class AccountOwnershipTransferTest < ActiveSupport::TestCase

  include ActiveJob::TestHelper

  setup do
    @sender = users(:user_1)
    @recipient = users(:existing_user)
    @personal = accounts(:personal_account)
    @team = accounts(:team_account)
  end

  test "1-seat personal account handover swaps owner atomically, sweeps sender access, and preserves resident and account-managed connections" do
    @personal.update!(name: "#{@sender.email_address}'s Account")
    @sender.update_column(:default_account_id, @personal.id)

    human_key = ApiKey.generate_for(@sender, name: "Sender CLI", account: @personal)
    resident = @personal.agents.create!(
      name: "Handover Resident",
      model_id: "openrouter/auto",
      runtime: "external",
      active: true
    )
    resident_key = ApiKey.generate_for(@sender, name: "Resident Outbound", agent: resident, account: @personal)
    resident.update_column(:outbound_api_key_id, resident_key.id)

    personal_conn = @personal.service_connections.create!(
      provider: "github",
      management_scope: "personal",
      credential_kind: "token",
      status: "connected",
      connected_by_user: @sender,
      credential_payload_hash: { "token" => "github_pat_personal_test" }
    )
    account_conn = @personal.service_connections.create!(
      provider: "dropbox",
      management_scope: "account_managed",
      credential_kind: "token",
      status: "connected",
      connected_by_user: @sender,
      credential_payload_hash: { "token" => "dropbox_shared_test" }
    )

    transfer = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )

    # Pending offer grants no access and uses no seat.
    assert_not @personal.accessible_by?(@recipient)
    assert_equal 1, @personal.memberships.count

    assert_enqueued_with(job: Services::RevokeConnectionJob, args: [ personal_conn.id ]) do
      transfer.accept!(recipient: @recipient, token: transfer.raw_token)
    end

    assert_equal "accepted", transfer.reload.status
    assert_equal @recipient.id, transfer.accepted_by_user_id
    assert @personal.reload.owned_by?(@recipient)
    assert_not @personal.accessible_by?(@sender)
    assert_equal 1, @personal.memberships.count
    assert_equal "#{@recipient.email_address}'s Account", @personal.read_attribute(:name)
    assert_equal "#{@recipient.full_name}'s Account", @personal.name
    assert_nil @sender.reload.default_account_id

    # Sender's human key has its account access revoked permanently.
    assert human_key.reload.account_access_revoked?

    # Resident outbound key and account-managed connection stay intact.
    assert_equal resident_key, ApiKey.authenticate(resident_key.raw_token)
    assert_equal "connected", account_conn.reload.status
    assert_equal "revoked", personal_conn.reload.status
  end

  test "personal account custom name is preserved on ownership transfer" do
    @personal.update!(name: "Custom Grove Name")
    transfer = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )

    transfer.accept!(recipient: @recipient, token: transfer.raw_token)
    assert_equal "Custom Grove Name", @personal.reload.name
  end

  test "1-seat Companions team account can transfer ownership without upgrading to Partners" do
    companions_account = Account.create!(name: "Solo Companions", account_type: :team, granted_plan: "companions")
    companions_account.add_user!(@sender, role: "owner", skip_confirmation: true)

    transfer = AccountOwnershipTransfer.issue!(
      account: companions_account,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )

    transfer.accept!(recipient: @recipient, token: transfer.raw_token)
    assert companions_account.reload.owned_by?(@recipient)
    assert_not companions_account.accessible_by?(@sender)
    assert_equal 1, companions_account.memberships.count
  end

  test "existing confirmed team member is promoted in place without duplicate memberships" do
    transfer = AccountOwnershipTransfer.issue!(
      account: @team,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )

    assert_difference -> { @team.memberships.count }, -1 do
      transfer.accept!(recipient: @recipient, token: transfer.raw_token)
    end

    assert @team.reload.owned_by?(@recipient)
    assert_not @team.accessible_by?(@sender)
    assert_equal 1, @team.memberships.where(user_id: @recipient.id).count
  end

  test "rejects self-transfer, unconfirmed recipient, wrong email, expired, cancelled, and superseded links" do
    assert_raises(AccountOwnershipTransfer::Error) do
      AccountOwnershipTransfer.issue!(account: @personal, initiated_by: @sender, recipient_email: @sender.email_address)
    end

    first = AccountOwnershipTransfer.issue!(account: @personal, initiated_by: @sender, recipient_email: @recipient.email_address)
    first_token = first.raw_token

    # Resending invalidates the old link.
    first.resend!(by: @sender)
    assert_nil AccountOwnershipTransfer.find_by_token(first_token)
    assert_equal first, AccountOwnershipTransfer.find_by_token(first.raw_token)
    assert_raises(AccountOwnershipTransfer::Error) do
      first.accept!(recipient: @recipient, token: first_token)
    end

    # Wrong email rejected.
    other_user = users(:regular_user)
    assert_raises(AccountOwnershipTransfer::Error) { first.accept!(recipient: other_user, token: first.raw_token) }

    # Unconfirmed recipient rejected.
    unconfirmed = users(:unconfirmed_user)
    second = AccountOwnershipTransfer.issue!(account: @personal, initiated_by: @sender, recipient_email: unconfirmed.email_address)
    assert_equal "cancelled", first.reload.status
    assert_raises(AccountOwnershipTransfer::Error) { second.accept!(recipient: unconfirmed, token: second.raw_token) }

    # Expired transfer rejected.
    third = AccountOwnershipTransfer.issue!(account: @personal, initiated_by: @sender, recipient_email: @recipient.email_address)
    third.update_column(:expires_at, 1.minute.ago)
    assert_raises(AccountOwnershipTransfer::Error) { third.accept!(recipient: @recipient, token: third.raw_token) }

    # Cancelled transfer rejected.
    fourth = AccountOwnershipTransfer.issue!(account: @personal, initiated_by: @sender, recipient_email: @recipient.email_address)
    fourth.cancel!(by: @sender)
    assert_raises(AccountOwnershipTransfer::Error) { fourth.accept!(recipient: @recipient, token: fourth.raw_token) }
  end

  test "transfer is refused if sender is no longer a confirmed owner at acceptance time" do
    other_owner = users(:regular_user)
    @team.add_user!(other_owner, role: "owner", skip_confirmation: true)

    transfer = AccountOwnershipTransfer.issue!(
      account: @team,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )

    # Sender is demoted to member before recipient accepts.
    memberships(:team_account_owner).change_role!("member", by: other_owner)

    assert_raises(AccountOwnershipTransfer::Error) do
      transfer.accept!(recipient: @recipient, token: transfer.raw_token)
    end
    assert_equal "cancelled", transfer.reload.status
  end

  test "resending preserves original sender and refuses if original sender is no longer an owner" do
    second_owner = users(:regular_user)
    @team.add_user!(second_owner, role: "owner", skip_confirmation: true)

    transfer = AccountOwnershipTransfer.issue!(
      account: @team,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )

    transfer.resend!(by: second_owner)
    assert_equal @sender.id, transfer.reload.initiated_by_user_id

    memberships(:team_account_owner).change_role!("member", by: second_owner)
    assert_raises(AccountOwnershipTransfer::Error) do
      transfer.resend!(by: second_owner)
    end
    assert_equal "cancelled", transfer.reload.status
  end

  test "setup_recipient! enforces locked offer validity, sender ownership, and existing-login guard without accepting" do
    new_email = "locked-setup-recipient@example.com"
    transfer = AccountOwnershipTransfer.issue!(
      account: @team,
      initiated_by: @sender,
      recipient_email: new_email
    )
    stale_token = transfer.token_for_url

    # Superseded token after resend is rejected under lock.
    transfer.resend!(by: @sender)
    assert_no_difference -> { User.count } do
      assert_raises(AccountOwnershipTransfer::Error) do
        transfer.setup_recipient!(
          token: stale_token,
          first_name: "New",
          last_name: "Owner",
          password: "password123",
          password_confirmation: "password123"
        )
      end
    end

    # Cancelled offer is rejected under lock.
    current_token = transfer.token_for_url
    transfer.cancel!(by: @sender)
    assert_no_difference -> { User.count } do
      assert_raises(AccountOwnershipTransfer::Error) do
        transfer.setup_recipient!(
          token: current_token,
          first_name: "New",
          last_name: "Owner",
          password: "password123",
          password_confirmation: "password123"
        )
      end
    end

    # Sender losing ownership before setup cancels the offer and refuses setup.
    second_owner = users(:regular_user)
    @team.add_user!(second_owner, role: "owner", skip_confirmation: true)
    transfer2 = AccountOwnershipTransfer.issue!(
      account: @team,
      initiated_by: @sender,
      recipient_email: new_email
    )
    token2 = transfer2.token_for_url
    memberships(:team_account_owner).change_role!("member", by: second_owner)

    assert_no_difference -> { User.count } do
      assert_raises(AccountOwnershipTransfer::Error) do
        transfer2.setup_recipient!(
          token: token2,
          first_name: "New",
          last_name: "Owner",
          password: "password123",
          password_confirmation: "password123"
        )
      end
    end
    assert_equal "cancelled", transfer2.reload.status

    # Existing user with a password is never overwritten.
    existing_transfer = AccountOwnershipTransfer.issue!(
      account: @personal,
      initiated_by: @sender,
      recipient_email: @recipient.email_address
    )
    old_digest = @recipient.password_digest
    result = existing_transfer.setup_recipient!(
      token: existing_transfer.token_for_url,
      password: "differentpassword123",
      password_confirmation: "differentpassword123"
    )
    assert_equal :existing_login, result[:status]
    assert_equal old_digest, @recipient.reload.password_digest
    assert_equal "pending", existing_transfer.reload.status
  end

  test "Membership#remove_by! rechecks actor management authority under the lock" do
    outsider = users(:regular_user)
    member = memberships(:team_member)

    assert_not member.remove_by!(outsider)
    assert_includes member.errors.full_messages.to_sentence, "permission"
    assert Membership.exists?(member.id)
  end

  test "revoked human API key stays revoked for account access when user rejoins account" do
    member = memberships(:team_member)
    key = ApiKey.generate_for(@recipient, name: "Member Key", account: @team)
    assert_not key.account_access_revoked?

    assert member.leave!(by: @recipient)
    assert key.reload.account_access_revoked?

    @team.add_user!(@recipient, role: "member", skip_confirmation: true)
    assert key.reload.account_access_revoked?
  end

  test "leaving an account disconnects web ActionCable connections for the departing user" do
    member = memberships(:team_member)
    disconnected = []
    fake_remote = Object.new
    fake_remote.define_singleton_method(:where) do |**kwargs|
      disconnected << kwargs
      self
    end
    fake_remote.define_singleton_method(:disconnect) { |**_| true }

    ActionCable.server.stub(:remote_connections, fake_remote) do
      assert member.leave!(by: @recipient)
    end

    assert_includes disconnected, { current_user: @recipient, current_app_session: nil, current_companion_device: nil }
  end

end
