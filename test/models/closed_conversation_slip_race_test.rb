require "test_helper"

# Two of a resident's runs asking for the same slip at once, on two real
# connections (non-transactional, so the row lock is contended).
class ClosedConversationSlipRaceTest < ActiveSupport::TestCase

  self.use_transactional_tests = false

  setup do
    @user = users(:existing_user)
    @account = accounts(:existing_user_account)
    @resident = @account.agents.create!(name: "Twice", system_prompt: "Test", runtime: "external")
    @closed, @here, @there = %w[Closed Here There].map { |title|
      @account.chats.create!(title: title, manual_responses: true, agents: [ @resident ])
    }
    @closed.messages.create!(role: "assistant", agent: @resident, content: "Note", api_key_id: 1)
    @closed.messages.create!(role: "user", user: @user, content: "Thank you")
    @closed.archive!(by: @user)
  end

  teardown do
    chats = [ @closed, @here, @there ]
    ClosedConversationSlip.where(chat: chats).delete_all
    AgentRuntimeInteraction.where(chat: chats).delete_all
    Message.where(chat: chats).delete_all
    chats.each(&:destroy!)
    @resident.destroy!
  end

  test "one of two simultaneous runs carries the slip" do
    claimed = Queue.new
    resume = Queue.new
    here = run_in(@here)
    there = run_in(@there)
    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ClosedConversationSlip.transaction do
          claimed << ClosedConversationSlip.claim!(interaction: here, chat: @here).size
          resume.pop
        end
      end
    end

    assert_equal 1, claimed.pop(timeout: 5)
    # Neither waits for the other nor takes the same row.
    assert_empty ClosedConversationSlip.claim!(interaction: there, chat: @there)
    resume << true
    holder.join(5)
    assert_empty ClosedConversationSlip.claim!(interaction: there, chat: @there)
    assert_equal here, ClosedConversationSlip.find_by!(chat: @closed).runtime_interaction
  ensure
    resume << true
    holder&.join(5)
  end

  private

  def run_in(chat)
    AgentRuntimeInteraction.create!(agent: @resident, chat: chat, trigger_kind: "conversation", started_at: Time.current,
      run_id: SecureRandom.uuid)
  end

end
