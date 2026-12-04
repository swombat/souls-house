module FieldTweets
  # Queues a run for every active stream whose next attempt is due. Runs
  # claim their source, so an overlap with a slow run is harmless.
  #
  # Also the retry for the house-key halt (YZWlde): while a halt stands it
  # re-sends its alert to any site admin not yet told, and once the house is
  # open it fetches tweet cards still parked from a halt.
  class SweepJob < ApplicationJob

    queue_as :default

    def perform
      FieldTweets::HouseHaltAlertJob.perform_later if FieldTweets::HouseHaltAlertJob.owed?
      FieldTweets.requeue_parked_cards!
      return unless FieldTweets.enabled?

      FieldTweets::Sync.due.limit(500).pluck(:id).each { |id| FieldTweets::SyncJob.perform_later(id) }
    end

  end
end
