# Knocks for one resident's handoff (MessageHandoff#dispatch!), after the
# commit that saved the message. Safe to deliver any number of times: only a
# pending request knocks, under the chat lock.
class MessageHandoffJob < ApplicationJob

  queue_as :default

  # Killed to break a deadlock, it did nothing, and nothing else asks again
  # soon: the request would wait or lapse.
  retry_on ActiveRecord::Deadlocked, wait: 1.second, attempts: 3

  def perform(handoff)
    handoff.dispatch!
  end

end
