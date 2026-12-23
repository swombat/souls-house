class PhoneCall
  # Old calls, and a deleted person's once they no longer count.
  class PurgeJob < ApplicationJob

    queue_as :default

    def perform
      PhoneCall.purge!
    end

  end
end
