# One quiet wake for one sitting. A second job for the same sitting waits for
# the first and then finds the wake already made (QuietWake.due?).
class QuietWakeJob < ApplicationJob

  queue_as :default
  limits_concurrency to: 1, key: ->(interaction_id) { interaction_id }, duration: 1.hour

  discard_on ActiveRecord::RecordNotFound

  def perform(interaction_id)
    QuietWake.deliver(AgentRuntimeInteraction.find(interaction_id))
  rescue Agent::RuntimeAvailability::Unavailable, Chat::AlreadyResponding => error
    Rails.logger.info "[QuietWakeJob] #{interaction_id} not sent: #{error.class}"
  end

end
