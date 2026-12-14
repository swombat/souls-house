require "test_helper"
require "support/fake_stripe"

class UserDeletionTest < ActiveSupport::TestCase

  include FakeStripe::Helpers
  include ActionMailer::TestHelper
  include ActiveJob::TestHelper

  setup do
    @user = users(:user_1)
    @personal = accounts(:personal_account)
    @team = accounts(:team_account)
    @agent = agents(:research_assistant)
    @stripe = FakeStripe.new
  end

  test "the last owner of an account other people use is asked to hand it over first" do
    deletion = UserDeletion.new(@user)
    assert_equal [ @team ], deletion.blocking_accounts

    error = assert_raises(UserDeletion::Refused) { deletion.call!(password: "password123", confirmation: "DELETE") }
    assert_match(/last owner of Test Team Account/, error.message)
    assert_not @user.reload.deleted?
    assert_nil @personal.reload.owner_deleted_at
  end

  test "a wrong password or a missing DELETE changes nothing" do
    hand_over_team!
    assert_raises(UserDeletion::Refused) { UserDeletion.new(@user).call!(password: "nope", confirmation: "DELETE") }
    assert_raises(UserDeletion::Refused) { UserDeletion.new(@user).call!(password: "password123", confirmation: "delete me") }
    assert_not @user.reload.deleted?
    assert_equal "test@example.com", @user.email_address
  end

  test "deleting leaves a tombstone and removes what was theirs alone" do
    hand_over_team!
    @user.profile.update!(first_name: "Tess", last_name: "Ter")
    ApiKey.generate_for(@user, name: "Laptop", account: @personal)
    session = @user.sessions.create!(user_agent: "test", ip_address: "127.0.0.1")

    result = UserDeletion.new(@user).call!(password: "password123", confirmation: " DELETE ")

    @user.reload
    assert @user.deleted?
    assert_equal "deleted-user-#{@user.id}@deleted.invalid", @user.email_address
    assert_nil @user.password_digest
    assert_not @user.can_login?
    assert_equal User::DELETED_NAME, @user.full_name
    assert_nil @user.profile.first_name
    assert_empty @user.memberships
    assert_empty @user.api_keys
    assert_not Session.exists?(session.id)
    assert_equal "Tess Ter", result.name
    assert_equal "test@example.com", result.email_address
    assert_includes result.left_account_ids, @team.id
    # The account they left goes on, with its other owner.
    assert_nil @team.reload.owner_deleted_at
    assert @team.memberships.confirmed.owners.exists?
  end

  test "an account left with no one in it keeps its residents, asleep, and is marked for the operator" do
    hand_over_team!
    assert_equal [ @personal, accounts(:team_single_user) ], UserDeletion.new(@user).orphaned_accounts.sort_by(&:id)

    assert_enqueued_with(job: UserDeletion::StopBillingJob, args: [ @personal.id ]) do
      UserDeletion.new(@user).call!(password: "password123", confirmation: "DELETE")
    end

    assert @personal.reload.owner_deleted_at
    assert_not @personal.disabled?, "disabling an account deletes its servers"
    assert Agent.exists?(@agent.id)
    assert @agent.reload.paused?
    assert @agent.active?
  end

  test "every site admin is told, every time" do
    hand_over_team!
    assert_enqueued_emails User.site_admins.size do
      UserDeletion.new(@user).call!(password: "password123", confirmation: "DELETE")
    end
    assert User.site_admins.any?
  end

  test "the operator's email names the orphaned account and its paused residents" do
    hand_over_team!
    result = UserDeletion.new(@user).call!(password: "password123", confirmation: "DELETE")

    mail = OperatorMailer.user_deleted(users(:site_admin_user), result.to_h)
    assert_equal [ "admin@example.com" ], mail.to
    assert_equal "test@example.com deleted their account", mail.subject
    assert_includes mail.text_part.body.to_s, @personal.name
    assert_match(/Research Assistant.*paused, not deleted/, mail.text_part.body.to_s)
  end

  test "billing stops: each live subscription on the orphaned account is cancelled and followed" do
    BillingCustomer.create!(account: @personal, stripe_customer_id: "cus_1")
    @stripe.put_subscription(id: "sub_1", agent: @agent, customer: "cus_1", price: CONVERSATION_PRICE, status: "active")
    Billing::BillSync.new("sub_1", client: @stripe).call
    assert ResidentSubscription.live.where(account: @personal).exists?

    @personal.update_columns(owner_deleted_at: Time.current)
    UserDeletion::StopBillingJob.perform_now(@personal.id, client: @stripe)

    assert_equal [ "sub_1" ], @stripe.cancelled_subscriptions
    assert_not ResidentSubscription.live.where(account: @personal).exists?
    assert_not_equal "active", ResidentEntitlement.find_by!(agent: @agent).state
  end

  test "billing is left alone on an account whose owner did not delete themselves" do
    BillingCustomer.create!(account: @personal, stripe_customer_id: "cus_1")
    @stripe.put_subscription(id: "sub_1", agent: @agent, customer: "cus_1", price: CONVERSATION_PRICE, status: "active")
    Billing::BillSync.new("sub_1", client: @stripe).call

    UserDeletion::StopBillingJob.perform_now(@personal.id, client: @stripe)

    assert_empty @stripe.cancelled_subscriptions
  end

  test "a pending owner invitation is dropped without touching the inviter's account" do
    hand_over_team!
    inviter_account = accounts(:site_admin_account)
    invitation = Membership.new(account: inviter_account, user: @user, role: "owner", confirmed_at: nil)
    invitation.save!(validate: false)

    UserDeletion.new(@user).call!(password: "password123", confirmation: "DELETE")

    refute Membership.exists?(invitation.id)
    assert_nil inviter_account.reload.owner_deleted_at
    assert inviter_account.memberships.owners.confirmed.exists?(user: users(:site_admin_user))
  end

  test "a resident's outbound key survives its owner's deletion" do
    hand_over_team!
    key = ApiKey.generate_for(@user, agent: @agent, name: "Chaos Agent")
    @agent.update!(outbound_api_key: key)
    personal_key = ApiKey.generate_for(@user, name: "Laptop")

    UserDeletion.new(@user).call!(password: "password123", confirmation: "DELETE")

    assert ApiKey.exists?(key.id)
    assert_equal key.id, @agent.reload.outbound_api_key_id
    refute ApiKey.exists?(personal_key.id)
  end

  test "of two co-owners deleting one after the other, the second orphans the account" do
    hand_over_team!
    co_owner = users(:existing_user)
    co_owner.update!(password: "password123", password_confirmation: "password123")
    Membership.where(account: @team).where.not(user: [ @user, co_owner ]).delete_all

    UserDeletion.new(@user).call!(password: "password123", confirmation: "DELETE")
    assert_nil @team.reload.owner_deleted_at

    result = UserDeletion.new(co_owner.reload).call!(password: "password123", confirmation: "DELETE")
    assert_includes result.orphaned_account_ids, @team.id
    assert @team.reload.owner_deleted_at
  end

  test "billing also stops for a paid birth the house never linked, and sweeps again after Checkout's window" do
    BillingCustomer.create!(account: @personal, stripe_customer_id: "cus_1")
    @stripe.put_subscription(id: "sub_2", agent: @agent, customer: "cus_1", price: CONVERSATION_PRICE, status: "active")
    ResidentBirthOrder.create!(account: @personal, creator: @user, tier: "conversation", state: "born",
      agent: @agent, stripe_subscription_id: "sub_2")
    assert_equal [ "sub_2" ], Billing::FirstBill.unlinked(@personal).pluck(:stripe_subscription_id)

    @personal.update_columns(owner_deleted_at: Time.current)
    assert_enqueued_with(job: UserDeletion::StopBillingJob, args: [ @personal.id, { follow_up: false } ]) do
      UserDeletion::StopBillingJob.perform_now(@personal.id, client: @stripe)
    end

    assert_equal [ "sub_2" ], @stripe.cancelled_subscriptions
  end

  test "their direct Telegram threads are blocked and their username cleared" do
    hand_over_team!
    subscription = @agent.telegram_subscriptions.create!(user: @user, telegram_chat_id: 456, telegram_username: "daniel_t", blocked: false)

    UserDeletion.new(@user).call!(password: "password123", confirmation: "DELETE")

    assert subscription.reload.blocked
    assert_nil subscription.telegram_username
    refute TelegramSubscription.active.exists?(subscription.id)
  end

  test "billing also stops for an order paid but failed at birth" do
    BillingCustomer.create!(account: @personal, stripe_customer_id: "cus_1")
    @stripe.put_subscription(id: "sub_3", agent: @agent, customer: "cus_1", price: CONVERSATION_PRICE, status: "active")
    ResidentBirthOrder.create!(account: @personal, creator: @user, tier: "conversation", state: "failed",
      stripe_subscription_id: "sub_3")

    @personal.update_columns(owner_deleted_at: Time.current)
    UserDeletion::StopBillingJob.perform_now(@personal.id, client: @stripe, follow_up: false)

    assert_includes @stripe.cancelled_subscriptions, "sub_3"
  end

  test "a subscription that settles live on an orphaned account later sets the stop job going" do
    BillingCustomer.create!(account: @personal, stripe_customer_id: "cus_1")
    @stripe.put_subscription(id: "sub_4", agent: @agent, customer: "cus_1", price: CONVERSATION_PRICE, status: "active")
    @personal.update_columns(owner_deleted_at: Time.current)

    assert_enqueued_with(job: UserDeletion::StopBillingJob, args: [ @personal.id, { follow_up: false, subscription_id: "sub_4" } ]) do
      Billing::BillSync.new("sub_4", client: @stripe).call
    end
  end

  test "the late-settlement job cancels a live bill that has no local row at all" do
    BillingCustomer.create!(account: @personal, stripe_customer_id: "cus_1")
    @stripe.put_subscription(id: "sub_5", agent: @agent, customer: "cus_1", price: CONVERSATION_PRICE, status: "active")
    @personal.update_columns(owner_deleted_at: Time.current)
    assert_not ResidentSubscription.exists?(stripe_subscription_id: "sub_5")
    assert_not ResidentBirthOrder.exists?(stripe_subscription_id: "sub_5")

    UserDeletion::StopBillingJob.perform_now(@personal.id, client: @stripe, follow_up: false, subscription_id: "sub_5")

    assert_includes @stripe.cancelled_subscriptions, "sub_5"
  end

  test "the job never cancels a bill another account pays" do
    BillingCustomer.create!(account: @team, stripe_customer_id: "cus_team")
    @stripe.put_subscription(id: "sub_6", agent: @agent, customer: "cus_team", price: CONVERSATION_PRICE, status: "active")
    @personal.update_columns(owner_deleted_at: Time.current)

    UserDeletion::StopBillingJob.perform_now(@personal.id, client: @stripe, follow_up: false, subscription_id: "sub_6")

    assert_not_includes @stripe.cancelled_subscriptions, "sub_6"
  end

  private

  # Someone else owns the team account too, so it isn't left to this person.
  def hand_over_team!
    memberships(:team_member).update_columns(role: "owner")
  end

end
