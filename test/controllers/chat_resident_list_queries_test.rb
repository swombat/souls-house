require "test_helper"
require "support/query_shape"

# Opening a conversation costs the same number of queries however many
# residents the page lists. The page carries three lists: the residents in
# the conversation, the ones this account could start a conversation with,
# and the ones that could be added to this one. chat_message_list_queries_test
# grows messages and people and holds the residents at two; this grows the
# residents and holds the conversation still: the same conversation is opened
# before and after residents arrive, and before and after some sit down.
#
# Every resident has an avatar and a paid-models policy, and half are guests
# from another house, because each of those reads from a table of its own.
# Every list has at least two residents and both kinds in it at every
# reading: Rails preloads one row with `id = ?` and several with `id IN
# (...)`, and a list with nobody in it skips its preloads altogether.
#
# What comes back is checked against the seats and the accounts, not against
# the code that built it: who is in which list, who is a guest, who can be
# removed, who is asleep.
#
# Not covered: a resident imported from GitHub (its approval check reloads a
# connection for each one), a resident on a model the house pays for (its
# setup message reads its entitlement or grant and this month's spend, one
# resident at a time, and is left alone because that has to be read live),
# a seat that has selected a model of its own, a
# viewer who cannot manage the account (no such person can open this page;
# the rule itself is in chat/participant_removal_test), and the new-chat
# and index pages, which build the second list the same way and have no
# shape test.
class ChatResidentListQueriesTest < ActionDispatch::IntegrationTest

  include QueryShape

  setup do
    @user = users(:user_1)
    @account = Account.create!(name: "Resident list shape #{SecureRandom.hex(4)}", account_type: "team")
    @account.memberships.create!(user: @user, role: "owner", confirmed_at: Time.current)
    @elsewhere = Account.create!(name: "Elsewhere #{SecureRandom.hex(4)}", account_type: "team")
    @elsewhere.memberships.create!(user: @user, role: "owner", confirmed_at: Time.current)
    Setting.instance.update!(paid_fallback_enabled: true)

    @asleep = resident("asleep")
    ResidentEntitlement.create!(agent: @asleep, account: @account, source: "stripe", state: "held", tier: "work")
    @chat = @account.chats.create!(model_id: "anthropic/claude-opus-5.5", manual_responses: true,
      agents: [ @asleep, resident("seated"), guest("seated"), guest("also seated") ])
    2.times { |n| arrive("first-#{n}") }
    post login_path, params: { email_address: @user.email_address, password: "password123" }
  end

  test "a full open, as residents arrive who are not in the conversation" do
    few = query_shapes { get account_chat_path(@account, @chat) }
    assert_lists
    4.times { |n| arrive("later-#{n}") }
    many = query_shapes { get account_chat_path(@account, @chat) }
    assert_lists

    assert_same_query_shapes few, many
  end

  test "a full open, as residents sit down in the conversation" do
    6.times { |n| arrive("later-#{n}") }
    few = query_shapes { get account_chat_path(@account, @chat) }
    assert_lists
    Agent.where("name LIKE ?", "%later-%").where(account: [ @account, @elsewhere ]).find_each { |agent| @chat.chat_agents.create!(agent: agent) }
    many = query_shapes { get account_chat_path(@account, @chat) }
    assert_lists

    assert_same_query_shapes few, many
  end

  # The page asks for one list by name after a change. Each list has to say
  # who can be removed without another list having been built first.
  %w[agents available_agents addable_agents].each do |list|
    test "a reload of #{list} alone" do
      few = query_shapes { get account_chat_path(@account, @chat), headers: only(list) }
      assert_lists list
      4.times { |n| arrive("later-#{n}") }
      @chat.chat_agents.create!(agent: resident("sits"))
      @chat.chat_agents.create!(agent: guest("sits"))
      many = query_shapes { get account_chat_path(@account, @chat), headers: only(list) }
      assert_lists list

      assert_same_query_shapes few, many
    end
  end

  private

  def only(list)
    {
      "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest,
      "X-Inertia-Partial-Component" => "chats/show", "X-Inertia-Partial-Data" => list
    }
  end

  def arrive(key)
    resident(key)
    guest(key)
  end

  def resident(key, account: @account)
    account.agents.create!(name: "Resident #{key}", runtime: "external", model_id: "anthropic/claude-opus-5.5").tap do |agent|
      agent.avatar.attach(io: file_fixture("test_avatar.png").open, filename: "resident-#{key}.png", content_type: "image/png")
      ResidentFallbackPolicy.create!(agent: agent, cap_usd: 5, paid_selection_enabled: true,
        paid_selection_enabled_by_user: @user, paid_selection_enabled_at: Time.current)
    end
  end

  def guest(key)
    resident("guest #{key}", account: @elsewhere).tap { |agent| @account.guest_memberships.create!(agent: agent, added_by: @user) }
  end

  def assert_lists(*names)
    assert_response :success
    names = %w[agents available_agents addable_agents] if names.empty?
    everyone = Agent.where(account: [ @account, @elsewhere ]).index_by(&:to_param)
    seated = @chat.chat_agents.reload.map { |seat| seat.agent.to_param }.to_set
    # Asleep residents are offered for nothing new; one already seated stays listed.
    expected = {
      "agents" => seated,
      "available_agents" => everyone.keys.to_set - [ @asleep.to_param ],
      "addable_agents" => everyone.keys.to_set - seated
    }

    names.each do |name|
      rows = inertia_props.dig("props", name)
      assert_equal expected.fetch(name), rows.map { |row| row["id"] }.to_set, name
      assert_operator rows.size, :>=, 2, "#{name} needs two residents for its preloads to show"
      assert_equal [ false, true ], rows.map { |row| row["guest"] }.uniq.sort_by(&:to_s), "#{name} needs a guest and a resident of this house"
      rows.each { |row| assert_row row, everyone.fetch(row["id"]), seated.include?(row["id"]) }
    end
  end

  # The viewer owns this account, so every seated resident can be removed and
  # nobody else can.
  def assert_row(row, agent, seated)
    assert_equal agent.name, row["name"]
    assert row["avatar_url"].present?, "#{agent.name}'s avatar is on the page"
    assert_equal agent.account_id != @account.id, row["guest"], agent.name
    assert_equal seated, row["can_remove_from_chat"], "#{agent.name} removable"
    if agent == @asleep
      assert_equal "billing_hold", row["unavailability_reason"]
    else
      assert_nil row["unavailability_reason"], agent.name
    end
    assert_equal agent.model_id, row.dig("model_selection", "model_id")
    assert_nil row.dig("model_selection", "seat_model_id")
  end

end
