# Completes provider-side revocation after a personal ServiceConnection has
# already been disabled at commit (for example when its owner leaves or is
# removed from an account). Retries transient provider errors without holding
# database locks, and always clears the stored credential payload before
# finishing or discarding.
class Services::RevokeConnectionJob < ApplicationJob

  MAX_ATTEMPTS = 5

  queue_as :default

  retry_on StandardError, wait: :polynomially_longer, attempts: MAX_ATTEMPTS do |job, error|
    connection = ServiceConnection.find_by(id: job.arguments.first)
    next unless connection&.status == "revoked"

    Rails.logger.warn(
      "Provider revocation exhausted retries for service connection #{connection.id} (#{connection.provider}): #{error.class}"
    )
    job.send(:finalize_revocation!, connection)
  end

  def perform(service_connection_id)
    connection = ServiceConnection.find_by(id: service_connection_id)
    return unless connection&.status == "revoked"

    connection.remove_watched_repositories!(reason: "Owner left account", delete_hook: true)

    adapter = connection.definition.adapter
    if adapter.respond_to?(:revoke!)
      adapter.revoke!(connection)
    else
      adapter.revoke(connection)
    end

    finalize_revocation!(connection)
  end

  private

  def finalize_revocation!(connection)
    connection.update_columns(credential_payload: nil, updated_at: Time.current)
    connection.destroy! unless connection.retained_after_disconnect?
  end

end
