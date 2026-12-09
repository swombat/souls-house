# Tells the house's site admins, by email, that a GitHub import on its own
# server is waiting for runtime trust: a step only a site operator can take
# (docs/features/github-resident-onboarding.md, "Operator trust step"), with
# a paid server held for it until the placement's birth deadline.
#
# On 7 Dec 2026 Miriam's import waited 46 minutes in needs_runtime_trust and
# its server was released. Nobody had been told the step was a site
# operator's, and the account owner was told it was his (#1279).
#
# Queued by ProvisionVmAgentJob#trusted? on every sweep that finds the import
# untrusted, until every site admin has been told about this placement
# generation. Who has been told is an audit row per recipient, written only
# after that recipient's send succeeds, so a failed send is tried again by the
# next sweep and nobody is told twice about one generation. A retry in the
# same generation is quiet; a new server is a new generation and is told
# again. The account owner is sent nothing here.
class GithubImportTrustWaitAlertJob < ApplicationJob

  queue_as :default
  # Sweeps can queue this again while an earlier run is sending.
  limits_concurrency to: 1, key: ->(placement_id, _generation) { "github-import-trust-wait-alert-#{placement_id}" }
  discard_on ActiveRecord::RecordNotFound

  ACTION = "github_import_trust_wait_noticed".freeze

  def self.recipients = StuckResidentTurnAlertJob.recipients

  def self.told_user_ids(placement, generation)
    AuditLog.where(action: ACTION, auditable: placement)
      .where("data->>'generation' = ?", generation.to_s).pluck(Arel.sql("data->>'user_id'")).map(&:to_i)
  end

  # Whether anyone is still owed this generation's notice.
  def self.owed?(placement, generation = placement.generation)
    (recipients.map(&:id) - told_user_ids(placement, generation)).any?
  end

  def perform(placement_id, generation)
    placement = AgentPlacement.find(placement_id)
    request = placement.agent&.github_resident_import
    # Trusted, released or moved on before the job ran.
    return unless placement.generation == generation && placement.kind == "github_import" &&
      request&.status == "needs_runtime_trust" && !placement.cleanup_requested?

    told = self.class.told_user_ids(placement, generation)
    self.class.recipients.each do |user|
      next if told.include?(user.id)

      ResidentHealthMailer.github_import_waiting_for_trust(placement, user).deliver_now
      AuditLog.create!(action: ACTION, account: placement.agent.account, auditable: placement,
        data: { "generation" => generation, "user_id" => user.id, "github_resident_import_id" => request.id })
    rescue StandardError => error
      Rails.logger.error("[GithubImportTrustWaitAlertJob] emailing user #{user.id} about placement " \
                         "#{placement.id} failed: #{error.class}")
    end
  end

end
