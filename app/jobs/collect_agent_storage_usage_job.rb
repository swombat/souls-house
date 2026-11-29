# Daily, before HouseStorageSampleJob keeps its history (04:40). Residents are
# spaced out so the house never walks every home's volumes at once.
#
# A resident on its own VM is not the house host's to walk (#1135): its
# volumes are on the VM, so the host walk could only fail ("ownership", every
# night, for Alanis and Janis). Its runner walks them instead, through
# AgentHomeStorageJob, which runs one walk at a time house-wide and skips a
# resident whose card already asked for one within the hour.
class CollectAgentStorageUsageJob < ApplicationJob

  queue_as :default

  SPACING = 20.seconds

  def perform
    on_host = 0
    Agent.hosted.where.not(uuid: nil).order(:id).each do |agent|
      if Agents::RemoteRuntime.remote?(agent)
        AgentHomeStorageJob.request_refresh(agent, remote: true)
      else
        AgentStorageUsageJob.set(wait: on_host * SPACING).perform_later(agent.id)
        on_host += 1
      end
    end
  end

end
