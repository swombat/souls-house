require "test_helper"
require "support/overlapping_transactions"

# Two failed scheduled runs finishing together each queue a look at the same
# streak. The owner is told once (ScheduledRunFailureNotice#observe! holds the
# resident's row).
class ScheduledRunFailureNoticeConcurrencyTest < ActiveSupport::TestCase

  include ActionMailer::TestHelper
  include OverlappingTransactions

  self.use_transactional_tests = false

  test "two looks at once record the streak and email the owner once" do
    agent = agents(:research_assistant)
    runs = [ 2.hours.ago, 1.hour.ago ].map do |at|
      AgentRuntimeInteraction.create!(agent: agent, trigger_kind: "wake", session_id: "s", run_id: SecureRandom.uuid,
        started_at: at - 2.minutes, finished_at: at, transport_status: 500)
    end
    looks = runs.map { |run| -> { ScheduledRunFailureNotice.new(AgentRuntimeInteraction.find(run.id)).observe! } }

    assert_enqueued_emails(1) { overlapping(*looks) }
    assert_equal 1, AuditLog.where(action: ScheduledRunFailureNotice::FAILING, auditable: agent).count
  ensure
    AuditLog.where(action: ScheduledRunFailureNotice::FAILING, auditable: agent).delete_all
    runs&.each(&:destroy!)
  end

end
