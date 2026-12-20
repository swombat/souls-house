require "test_helper"

class MembershipTest < ActiveSupport::TestCase

  include ActionMailer::TestHelper

  # === Core confirm_by_token! Class Method Tests ===

  test "confirm_by_token! finds and confirms Membership with valid token" do
    membership = memberships(:pending_invitation)
    token = membership.confirmation_token_for_url

    confirmed = Membership.confirm_by_token!(token)

    assert_equal membership, confirmed
    assert confirmed.confirmed?
    assert_nil confirmed.confirmation_token
  end

  test "confirm_by_token! raises error for invalid token" do
    assert_raises(ActiveSupport::MessageVerifier::InvalidSignature) do
      Membership.confirm_by_token!("invalid-token")
    end
  end

  test "confirm_by_token! raises error for nil token" do
    assert_raises(ActiveSupport::MessageVerifier::InvalidSignature) do
      Membership.confirm_by_token!(nil)
    end
  end

  # === Role Validation Tests ===

  test "validates role inclusion" do
    account = accounts(:team_account)

    # Valid roles should work - use different users for each
    %w[owner admin member].each_with_index do |role, index|
      user = User.create!(email_address: "test#{index}@example.com")
      membership = Membership.new(account: account, user: user, role: role)
      membership.skip_confirmation = true
      assert membership.valid?, "#{role} should be valid"
    end

    # Invalid role should fail
    user = User.create!(email_address: "invalid@example.com")
    membership = Membership.new(account: account, user: user, role: "invalid")
    membership.skip_confirmation = true
    assert_not membership.valid?
    assert membership.errors[:role].present?
  end

  test "enforces personal account role restrictions" do
    account = accounts(:personal_account)
    user = User.create!(email_address: "roletest@example.com")

    # Member role should fail for personal account
    membership = Membership.new(account: account, user: user, role: "member")
    membership.skip_confirmation = true
    assert_not membership.valid?
    assert membership.errors[:role].include?("must be owner for personal accounts")

    # Owner role should work
    membership.role = "owner"
    # But will still fail due to single user limit - that's expected
    assert_not membership.valid?
    assert membership.errors[:base].include?("Personal accounts can only have one user")
  end

  # === Uniqueness Validation Tests ===

  test "prevents duplicate user per account" do
    account = accounts(:team_account)
    user = users(:confirmed_user)

    # First membership should work
    membership1 = Membership.create!(
      account: account,
      user: user,
      role: "owner",
      skip_confirmation: true
    )
    assert membership1.persisted?

    # Second membership should fail
    membership2 = Membership.new(account: account, user: user, role: "member")
    membership2.skip_confirmation = true
    assert_not membership2.valid?
    assert membership2.errors[:user_id].include?("is already a member of this account")
  end

  test "allows same user across different accounts" do
    user = User.create!(email_address: "multi-account@example.com")
    account1 = accounts(:team_account)
    account2 = accounts(:another_team)

    assert_nothing_raised do
      Membership.create!(account: account1, user: user, role: "admin", skip_confirmation: true)
      Membership.create!(account: account2, user: user, role: "member", skip_confirmation: true)
    end

    assert_equal 3, user.memberships.count # personal account + 2 team accounts
  end

  # === Scopes Tests ===

  test "confirmation scopes work correctly" do
    account = accounts(:team_account)
    user1 = User.create!(email_address: "scope_test_confirmed@example.com")
    user2 = User.create!(email_address: "scope_test_unconfirmed@example.com")

    # Confirmed user
    confirmed = Membership.create!(
      account: account,
      user: user1,
      role: "owner",
      confirmed_at: Time.current,
      skip_confirmation: true
    )

    # Unconfirmed user - don't skip confirmation to keep it unconfirmed
    unconfirmed = Membership.new(
      account: account,
      user: user2,
      role: "member"
    )
    unconfirmed.save!(validate: false) # Save without triggering confirmation email
    unconfirmed.update_column(:confirmed_at, nil) # Ensure it's unconfirmed

    assert_includes Membership.confirmed, confirmed
    assert_not_includes Membership.confirmed, unconfirmed

    assert_includes Membership.unconfirmed, unconfirmed
    assert_not_includes Membership.unconfirmed, confirmed
  end

  # === Confirmation Token Handling Tests ===

  test "confirmation token is generated on create when needed" do
    account = accounts(:team_account)
    user = User.create!(email_address: "tokentest@example.com")

    membership = Membership.create!(
      account: account,
      user: user,
      role: "member"
      # skip_confirmation not set, so token should be generated
    )

    assert membership.confirmation_token_for_url.present?
    assert_nil membership.confirmation_token
    assert membership.confirmation_sent_at.present?
    assert_not membership.confirmed?
  end

  test "confirmation token is not generated when skip_confirmation is true" do
    account = accounts(:team_account)
    user = User.create!(email_address: "skiptoken@example.com")

    membership = Membership.create!(
      account: account,
      user: user,
      role: "member",
      skip_confirmation: true
    )

    assert_nil membership.confirmation_token
    assert_nil membership.confirmation_token_for_url
    assert_nil membership.confirmation_sent_at
    assert membership.confirmed?
  end

  # === Business Logic Integration Tests ===

  test "confirmation workflow end-to-end" do
    # Create unconfirmed Membership
    account = accounts(:team_account)
    user = User.create!(email_address: "workflow@example.com")

    membership = Membership.create!(
      account: account,
      user: user,
      role: "member",
      invited_by: users(:user_1)
    )

    # Should be unconfirmed with a signed confirmation token
    assert_not membership.confirmed?
    assert membership.confirmation_token_for_url.present?

    # Confirm by token
    token = membership.confirmation_token_for_url
    confirmed = Membership.confirm_by_token!(token)

    assert_equal membership, confirmed
    assert confirmed.confirmed?
    assert_nil confirmed.confirmation_token
  end

  # === Association Validation Edge Cases ===

  test "destroys cleanly when account is destroyed" do
    account = Account.create!(name: "Temp Account", account_type: :team)
    user = User.create!(email_address: "tempdestroytest@example.com")
    membership = account.add_user!(user, role: "owner", skip_confirmation: true)
    membership_id = membership.id

    account.destroy

    assert_not Membership.exists?(membership_id)
  end

  test "destroys cleanly when user is destroyed" do
    user = User.create!(email_address: "temp-user@example.com")
    membership_id = user.memberships.first.id

    user.destroy

    assert_not Membership.exists?(membership_id)
  end

  # === Role Method Comprehensive Tests ===

  test "role helper methods handle all valid roles" do
    account = accounts(:team_account)

    Membership::ROLES.each_with_index do |role, index|
      user = User.create!(email_address: "#{role}-#{Time.current.to_i}-#{index}@example.com")
      membership = Membership.create!(
        account: account,
        user: user,
        role: role,
        skip_confirmation: true
      )

      case role
      when "owner"
        assert membership.owner?
        assert membership.admin?
        assert membership.can_manage?
      when "admin"
        assert_not membership.owner?
        assert membership.admin?
        assert membership.can_manage?
      when "member"
        assert_not membership.owner?
        assert_not membership.admin?
        assert_not membership.can_manage?
      end
    end
  end

  # === Confirmation Email Behavior Tests ===

  test "sends confirmation email after create unless skip_confirmation" do
    account = accounts(:team_account)
    user = User.create!(email_address: "email-test@example.com")

    # This should trigger email sending
    assert_enqueued_with(job: ActionMailer::MailDeliveryJob) do
      Membership.create!(
        account: account,
        user: user,
        role: "member"
      )
    end
  end

  test "does not send confirmation email when skip_confirmation is true" do
    account = accounts(:team_account)
    user = User.create!(email_address: "noemail-test@example.com")

    # This should NOT trigger email sending
    assert_no_enqueued_jobs do
      Membership.create!(
        account: account,
        user: user,
        role: "member",
        skip_confirmation: true
      )
    end
  end

  # === Invitation System Tests ===

  test "prevents removing last owner" do
    # Create account with single owner
    account = Account.create!(name: "Test Account", account_type: :team)
    user = User.create!(email_address: "lastowner@example.com")
    owner_membership = Membership.create!(
      account: account,
      user: user,
      role: "owner",
      skip_confirmation: true
    )

    assert_not owner_membership.destroy
    assert_includes owner_membership.errors[:base], "Cannot remove the last owner"
  end

  test "sends invitation email on create with invited_by" do
    account = accounts(:team)
    admin = users(:admin)

    # Use existing user to avoid creating personal account
    existing_user = users(:regular_user)

    assert_enqueued_emails 1 do
      Membership.create!(
        account: account,
        user: existing_user,
        role: "member",
        invited_by: admin
      )
    end
  end

  test "removable_by? logic" do
    account = accounts(:team)
    admin = users(:admin)
    member = users(:member)

    # Member already has a membership through fixtures (team_member_user)
    member_membership = memberships(:team_member_user)

    # Admin can remove member
    assert member_membership.removable_by?(admin)

    # Member cannot remove themselves
    assert_not member_membership.removable_by?(member)

    # Other confirmed members can remove
    other_member = User.create!(email_address: "remover-#{SecureRandom.hex(4)}@example.com")
    account.add_user!(other_member, role: "member", skip_confirmation: true)
    assert member_membership.removable_by?(other_member)
  end

  test "as_json includes can_remove when current_user provided" do
    account = accounts(:team)
    member = users(:member)
    admin = users(:admin)

    # Member already has a membership through fixtures (team_member_user)
    member_membership = memberships(:team_member_user)

    json = member_membership.as_json(current_user: admin)

    assert json.key?(:can_remove)
    assert json[:can_remove]
  end

  test "resend_invitation! updates token and timestamp" do
    invitation = Membership.create!(
      account: accounts(:team),
      user: User.find_or_invite("pending@example.com"),
      role: "member",
      invited_by: users(:admin)
    )

    old_token = invitation.confirmation_token_for_url
    old_time = invitation.invited_at

    travel 1.hour do
      assert invitation.resend_invitation!
      assert_not_equal old_token, invitation.reload.confirmation_token_for_url
      assert_not_equal old_time, invitation.invited_at
    end
  end

  test "invitation_pending? checks both invitation and confirmation" do
    invitation = memberships(:pending_team_invitation)

    assert invitation.invitation_pending?

    # After confirmation, should not be pending
    invitation.confirm!
    assert_not invitation.invitation_pending?
  end

  test "accepted_invitations scope works" do
    # Create and confirm an invitation
    invitation = Membership.create!(
      account: accounts(:team),
      user: User.find_or_invite("accepted@example.com"),
      role: "member",
      invited_by: users(:admin)
    )
    invitation.confirm!

    accepted = Membership.accepted_invitations
    assert_includes accepted, invitation

    accepted.each do |au|
      assert au.invitation?
      assert au.confirmed?
    end
  end


  # === Changing a member's role ===

  test "an owner may set any role, and the change is saved" do
    member = memberships(:team_member_user)
    owner = users(:owner)

    assert_equal %w[owner admin member], member.role_options_for(owner)
    assert member.change_role_by!(owner, "admin")
    assert_equal "admin", member.reload.role
    assert member.change_role_by!(owner, "owner")
    assert_equal "owner", member.reload.role
  end

  test "an admin moves people between member and admin, never to or from owner" do
    admin = users(:admin)
    member = memberships(:team_member_user)

    assert_equal %w[admin member], member.role_options_for(admin)
    assert member.change_role_by!(admin, "admin")
    assert_equal "admin", member.reload.role

    assert_not member.change_role_by!(admin, "owner")
    assert_equal "Only an owner can make someone an owner", member.errors.full_messages.to_sentence
    assert_equal "admin", member.reload.role

    owner = memberships(:team_owner)
    assert_equal [], owner.role_options_for(admin)
    assert_not owner.change_role_by!(admin, "member")
    assert_equal "owner", owner.reload.role
  end

  test "a role it already has is still refused to someone who may not set it" do
    owner = memberships(:team_owner)
    assert_not owner.change_role_by!(users(:member), "owner")
    assert_match(/permission/, owner.errors.full_messages.to_sentence)

    assert_not memberships(:pending_team_invitation).change_role_by!(users(:owner), "member")
    assert memberships(:team_member_user).change_role_by!(users(:owner), "member"), "an allowed no-op is fine"
  end

  test "a plain member can't change roles" do
    target = memberships(:team_admin_member)

    assert_equal [], target.role_options_for(users(:member))
    assert_not target.change_role_by!(users(:member), "member")
    assert_match(/permission/, target.errors.full_messages.to_sentence)
    assert_equal "admin", target.reload.role
  end

  test "nobody changes their own role, and pending invitations keep theirs" do
    own = memberships(:team_admin_member)
    assert_not own.change_role_by!(users(:admin), "member")
    assert_equal "You can't change your own role", own.errors.full_messages.to_sentence

    pending = memberships(:pending_team_invitation)
    assert_not pending.change_role_by!(users(:owner), "admin")
    assert_equal "member", pending.reload.role
  end

  test "the last owner can't be demoted, even by a site admin or a direct save" do
    owner = memberships(:team_owner)
    site_admin = users(:site_admin_user)

    assert_not owner.change_role_by!(site_admin, "admin")
    assert_equal "Cannot demote the last owner", owner.errors.full_messages.to_sentence
    assert_equal "owner", owner.reload.role

    owner.role = "member"
    assert_not owner.save
    assert_equal "owner", owner.reload.role

    memberships(:team_member_user).change_role_by!(users(:owner), "owner")
    assert owner.change_role_by!(site_admin, "admin"), "a second confirmed owner lets the first step down"
    assert_equal "admin", owner.reload.role
  end

  test "a save naming who changed the role is held to the same rule" do
    member = memberships(:team_member_user)
    member.role = "owner"
    member.role_changed_by = users(:admin)

    assert_not member.save
    assert_equal "Only an owner can make someone an owner", member.errors.full_messages.to_sentence
  end

  test "only an owner or admin may invite someone as admin" do
    account = accounts(:team)

    refused = account.send_invitation(email: "would-be-admin@example.com", role: "admin", invited_by: users(:member))
    assert_not refused.persisted?
    assert_equal "Only an owner or admin can invite someone as admin", refused.errors.full_messages.to_sentence

    invited = account.send_invitation(email: "new-admin@example.com", role: "admin", invited_by: users(:admin))
    assert invited.persisted?
  end

end
