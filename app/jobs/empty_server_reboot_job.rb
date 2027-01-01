# Reboots every server that has nobody on it, once a week, so it runs the
# kernel it installed (#1556).
#
# Debian installs security updates on these servers by itself but never
# reboots. KernelReboot does that for a resident's server, through its
# runner; a spare has no runner, and on 31 Dec four empty servers were up to
# 45 days behind with public sshd. The house can't ask an empty server
# whether it needs a reboot, and doesn't have to: with nobody on it, a reboot
# interrupts nothing.
#
# The one thing to protect is a move that takes the server meanwhile
# (Agents::ServerMove writes a resident's disk onto a spare). A move locks
# the purchase's row before it takes the server and again before it switches
# the records, so the same lock is held here from the last look until Hetzner
# has accepted the reboot. A move that started first is seen and the server
# is left alone; one that starts after waits those few seconds, and then
# shuts down and snapshots the old server before it writes to this one.
#
# A server that is off stays off. One that fails is tried again next week.
class EmptyServerRebootJob < ApplicationJob

  queue_as :default

  def perform
    CloudProcurementOperation.with_empty_server.find_each { |operation| reboot(operation) }
  end

  private

  def reboot(operation)
    operation.with_lock do
      next unless CloudProcurementOperation.uncached { CloudProcurementOperation.with_empty_server.exists?(operation.id) }
      next unless client.find_server(operation.provider_server_id)&.status == "running"

      action = client.reboot_server(operation.provider_server_id)
      AuditLog.create!(action: "empty_server_reboot_asked", auditable: operation,
        data: { "server_id" => operation.provider_server_id, "purpose" => operation.purpose, "action_id" => action.id })
    end
  rescue HetznerCloudClient::Error => e
    Rails.logger.warn("[empty_server_reboot] #{operation.public_id}: #{e.class} #{e.code}")
  end

  def client = @client ||= HetznerCloudClient.from_credentials

end
