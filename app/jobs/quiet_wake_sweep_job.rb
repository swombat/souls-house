# Every minute: one job per sitting that has just become due for its quiet
# wake (QuietWake.due). Database work only.
class QuietWakeSweepJob < ApplicationJob

  queue_as :default

  def perform
    QuietWake.due.pluck(:id).each { |id| QuietWakeJob.perform_later(id) }
  end

end
