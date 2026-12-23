require "test_helper"

class ClosedConversationSlipTest < ActiveSupport::TestCase

  setup do
    @user = users(:user_1)
    @account = @user.personal_account
    @account.update!(use_system_ai_credentials: false, openrouter_api_key: "test-only-router")
    @lume = @account.agents.create!(name: "Lume", system_prompt: "Test", runtime: "external")
    @mira = @account.agents.create!(name: "Mira", system_prompt: "Test", runtime: "external")
    @done = @account.visual_tags.create!(label: "done", icon: "Wrench", colour: "blue", hides_from_list: true)
    @old = room("Field notes")
    post("This morning's note", @old, @lume)
    @new = room("Something else")
  end

  test "closing words reach the resident's next run in another conversation, once" do
    say "Thank you <3"
    close
    first = run_in(@new)
    text = section(first, @new)
    assert_includes text, "Closed since you last woke"
    assert_includes text, "\"Field notes\" (#{@old.to_param})"
    assert_match(/^> .+: Thank you <3$/, text)
    # The same run asked again (its paid fallback) says the same.
    assert_includes section(first, @new), "Thank you <3"

    finish(first)
    assert_nil section(run_in(@new), @new)
  end

  test "a second wake at the same time doesn't carry it; a run that failed gives it back" do
    say "Thank you"
    close
    first = run_in(@new)
    assert section(first, @new)
    other = room("Third")
    assert_nil section(run_in(other), other)

    first.update!(transport_status: 502, runtime_status: "error", finished_at: Time.current)
    assert_includes section(run_in(other), other), "Thank you"
  end

  test "closed without a word gives the title; a resident's own tidying gives nothing" do
    @old.update!(title: "Dad & me")
    close
    assert_match(/Closed with nothing new said: "Dad & me"/, section(run_in(@new), @new))

    tidied = room("Tidied")
    post("Done here", tidied, @mira)
    close(tidied, by: @lume)
    assert_nil section(run_in(@new, @mira), @new)
  end

  test "a resident's tidying still carries a person's unread words" do
    say "Lovely, thanks"
    close(by: @mira)
    assert_includes section(run_in(@new), @new), "Lovely, thanks"
  end

  test "words the resident was already shown are not repeated" do
    seen = say("Shown to a run")
    run_in(@old).update!(transport_status: 200, runtime_status: "ok", finished_at: Time.current, last_included_message_id: seen.id)
    close
    text = section(run_in(@new), @new)
    assert_includes text, "nothing new said"
    assert_not_includes text, "Shown to a run"
  end

  test "only residents who wrote there have a slip, and archiving a done conversation is not a second closing" do
    close
    assert_equal [ @lume.id ], ClosedConversationSlip.where(chat: @old).pluck(:agent_id)
    finish(run_in(@new).tap { |run| section(run, @new) })
    @old.archive!(by: @user)
    assert_nil section(run_in(@new), @new)
  end

  test "archiving closes it, and closing it again after a reopening tells again" do
    say "First thanks"
    @old.archive!(by: @user)
    finish(run_in(@new).tap { |run| assert_includes section(run, @new), "First thanks" })
    @old.unarchive!
    post("One more thing", @old, @lume)
    say "Second thanks"
    close
    text = section(run_in(@new), @new)
    assert_includes text, "Second thanks"
    assert_not_includes text, "First thanks"
  end

  test "closing again without a new word doesn't repeat what a slip already told" do
    say "First thanks"
    close
    finish(run_in(@new).tap { |run| assert_includes section(run, @new), "First thanks" })
    reopen
    close
    text = section(run_in(@new), @new)
    assert_includes text, "nothing new said"
    assert_not_includes text, "First thanks"

    # Told, then closed again with a new word that a failed run carried.
    reopen
    say "Second thanks"
    close
    failed = run_in(@new)
    assert_not_includes section(failed, @new), "First thanks"
    failed.update!(runtime_status: "error", finished_at: Time.current)
    reopen
    close
    text = section(run_in(@new), @new)
    assert_includes text, "Second thanks"
    assert_not_includes text, "First thanks"
  end

  test "a line the house writes in the resident's name is not the resident having read" do
    say "Thank you"
    @old.messages.create!(role: "assistant", agent: @lume, content: "_Lume is currently unreachable on its external runtime._")
    silent = room("Never there")
    silent.messages.create!(role: "assistant", agent: @mira, content: "_Mira is currently unreachable on its external runtime._")
    close
    close(silent)
    assert_includes section(run_in(@new), @new), "Thank you"
    assert_empty ClosedConversationSlip.where(agent: @mira)
  end

  test "a run whose end was reported before its HTTP result still has the slip" do
    say "Thank you"
    close
    first = run_in(@new)
    assert section(first, @new)
    first.update!(runtime_status: "ok", finished_at: Time.current)
    assert_nil section(run_in(@new), @new)
  end

  test "asking again for the same run lets go of what it no longer carries" do
    8.times do |i|
      chat = room("Room #{i}")
      post("Note", chat)
      say("Thanks #{i}", chat)
      close(chat)
    end
    run = run_in(@new)
    assert_includes section(run, @new), "Thanks 0"
    say "Closed in between"
    close
    again = section(run, @new)
    assert_includes again, "Closed in between"
    assert_not_includes again, "Thanks 0"
    finish(run)
    assert_includes section(run_in(@new), @new), "Thanks 0"
  end

  test "bulk tagging closes too" do
    say "Thanks all"
    ConversationBulk.set_tag!(chats: @account.chats.where(id: @old.id), tag: @done, by: @user)
    assert_includes section(run_in(@new), @new), "Thanks all"
  end

  test "reopened, deleted, or no longer seated: no slip" do
    say "Thanks"
    close
    @old.update!(visual_tag: nil)
    assert_nil section(run_in(@new), @new)
    @old.update!(visual_tag: @done)
    @old.discard!
    assert_nil section(run_in(@new), @new)
    @old.undiscard!
    @old.chat_agents.find_by!(agent: @lume).destroy!
    assert_nil section(run_in(@new), @new)
  end

  test "a run in the closed conversation itself reads it there, not as a slip" do
    say "Thanks"
    close
    run = run_in(@old)
    assert_nil section(run, @old)
    finish(run)
    assert_nil section(run_in(@new), @new)
  end

  test "a slip stays in its own account" do
    say "Thanks"
    close
    elsewhere = accounts(:team_account)
    GuestMembership.create!(account: elsewhere, agent: @lume, added_by: @user)
    guest_room = room("Guest room", account: elsewhere, agents: [ @lume ])
    assert_nil section(run_in(guest_room), guest_room)
    assert_includes section(run_in(@new), @new), "Thanks"
  end

  test "a private conversation is told only where everyone was in it" do
    say "Between us"
    @old.update!(private: true)
    ChatParticipant.record!(chat: @old, user: @user, source: "creator")
    close
    assert_nil section(run_in(@new), @new)

    stranger = @account.agents.create!(name: "Reed", system_prompt: "Test", runtime: "external")
    wider = room("Private, wider", agents: [ @lume, stranger ], private: true)
    assert_nil section(run_in(wider), wider)

    other_person = room("Private, someone else", private: true)
    ChatParticipant.record!(chat: other_person, user: users(:confirmed_user), source: "writer")
    assert_nil section(run_in(other_person), other_person)

    same = room("Private, same people", agents: [ @lume ], private: true)
    ChatParticipant.record!(chat: same, user: @user, source: "creator")
    assert_includes section(run_in(same), same), "Between us"
  end

  test "long words keep their end; past eight conversations the earliest closed wait for the next run" do
    9.times do |i|
      chat = room("Room #{i}")
      post("Note", chat, @lume)
      say("Thanks #{i}", chat)
      close(chat)
    end
    say "start #{"x" * 700} end"
    close
    run = run_in(@new)
    text = section(run, @new)
    assert_match(/: …x+ end$/, text)
    assert_not_includes text, "start"
    assert_includes text, "Thanks 2"
    assert_not_includes text, "Thanks 1"
    finish(run)
    assert_match(/Thanks 1.*Thanks 0/m, section(run_in(@new), @new))
  end

  test "titles beyond the limit are counted and not brought up again" do
    14.times do |i|
      chat = room("Quiet #{i}")
      post("Note", chat, @lume)
      close(chat)
    end
    run = run_in(@new)
    assert_includes section(run, @new), "and 2 more"
    finish(run)
    assert_nil section(run_in(@new), @new)
  end

  test "both forms of the request carry the slip" do
    say "Thank you"
    close
    request = ExternalAgentResponseRequest.new(agent: @lume, chat: @new, interaction: run_in(@new))
    request.define_singleton_method(:prior_cursor_message_id) { 0 }
    @lume.stub(:persistent_session?, true) do
      assert_includes request.send(:request_text), "> "
      assert_includes request.send(:request_text), "Closed since you last woke"
      assert_includes request.send(:request_delta_text), "Closed since you last woke"
    end
  end

  private

  def room(title, account: @account, agents: [ @lume, @mira ], private: false)
    account.chats.create!(title: title, manual_responses: true, agents: agents).tap { |chat| chat.update!(private: true) if private }
  end

  # As the resident's own API post records it (ApiKey#message_attribution).
  def post(text, chat = @old, agent = @lume)
    chat.messages.create!(role: "assistant", agent: agent, content: text, api_key_id: 1)
  end

  def say(text, chat = @old)
    chat.messages.create!(role: "user", user: @user, content: text)
  end

  def close(chat = @old, by: @user)
    chat.with_lock do
      previous = chat.visual_tag
      chat.update!(visual_tag: @done)
      ConversationTagEvent.changed!(chat: chat, from: previous, to: @done, by: by)
    end
  end

  def reopen(chat = @old)
    chat.update!(visual_tag: nil)
    ConversationTagEvent.changed!(chat: chat, from: @done, to: nil, by: @user)
  end

  def run_in(chat, agent = @lume)
    AgentRuntimeInteraction.create!(agent: agent, chat: chat, trigger_kind: "conversation", started_at: Time.current,
      run_id: SecureRandom.uuid)
  end

  def finish(run)
    run.update!(transport_status: 200, runtime_status: "ok", finished_at: Time.current)
  end

  def section(run, chat)
    ClosedConversationSlipRenderer.section_for(interaction: run, chat: chat, zone: "UTC")
  end

end
