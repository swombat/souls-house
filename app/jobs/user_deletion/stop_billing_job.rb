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

    # A Checkout opened before the deletion can still settle afterwards (a
    # Stripe session lives up to 24 hours), so the first run books one more
    # sweep after that window to cancel anything born late.
    FOLLOW_UP = 25.hours

    # subscription_id: the live bill BillSync just saw (late settlement);
    # it may have no local row at all, so it is carried here explicitly.
    def perform(account_id, client: nil, follow_up: true, subscription_id: nil)
      account = Account.find_by(id: account_id)
      return unless account&.owner_deleted_at

      self.class.set(wait: FOLLOW_UP).perform_later(account_id, follow_up: false) if follow_up

      ids = (ResidentSubscription.live.where(account: account).pluck(:stripe_subscription_id) +
        AccountSubscription.live.where(account: account).pluck(:stripe_subscription_id) +
        Billing::FirstBill.unlinked(account).pluck(:stripe_subscription_id) +
        # Paid but not (yet) born: pending, or failed after payment.
        ResidentBirthOrder.where(account: account, state: %w[pending failed]).where.not(kind: "item")
          .where.not(stripe_subscription_id: nil).pluck(:stripe_subscription_id) +
        [ subscription_id ]).compact.uniq
      return if ids.empty?

      client ||= Billing.client
      ids.each do |id|
        remote = client.v1.subscriptions.retrieve(id)
        # Only a bill this account still pays: the customer decides the account.
        payer = BillingCustomer.find_by(stripe_customer_id: Billing::Items.id(remote.customer))
        next Rails.error.report(StandardError.new("subscription #{id} is not paid by account #{account.id}"), handled: true,
          context: { subsystem: "user_deletion", account_id: account.id }) unless payer&.account_id == account.id

        client.v1.subscriptions.cancel(id) unless remote.status.in?(ResidentSubscription::ENDED_STATUSES)
        Billing::BillSync.new(id, client: client).call
      end
    rescue Billing::NotConfigured => error
      Rails.error.report(error, handled: true, context: { subsystem: "user_deletion", account_id: account_id })
    end

  end
end
