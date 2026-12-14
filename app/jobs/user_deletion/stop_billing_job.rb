class UserDeletion
  # Stops billing for an account whose last owner deleted themselves: each
  # live Stripe subscription on it is cancelled now, then brought into the
  # house the usual way (Billing::BillSync), so its rows end and each paid
  # resident's entitlement is held and the resident sleeps (Billing::SleepJob
  # stops its container; home, memory and backups stay).
  #
  # Runs after the deletion commits, so Stripe being down never blocks or
  # half-applies a deletion. Transient Stripe errors are retried; anything
  # else is reported, and the operator's email already names the account.
  class StopBillingJob < ApplicationJob

    queue_as :default

    retry_on Stripe::APIConnectionError, Stripe::RateLimitError, wait: :polynomially_longer, attempts: 10

    def perform(account_id, client: nil)
      account = Account.find_by(id: account_id)
      return unless account&.owner_deleted_at

      ids = (ResidentSubscription.live.where(account: account).pluck(:stripe_subscription_id) +
        AccountSubscription.live.where(account: account).pluck(:stripe_subscription_id)).uniq
      return if ids.empty?

      client ||= Billing.client
      ids.each do |id|
        remote = client.v1.subscriptions.retrieve(id)
        client.v1.subscriptions.cancel(id) unless remote.status.in?(ResidentSubscription::ENDED_STATUSES)
        Billing::BillSync.new(id, client: client).call
      end
    rescue Billing::NotConfigured => error
      Rails.error.report(error, handled: true, context: { subsystem: "user_deletion", account_id: account_id })
    end

  end
end
