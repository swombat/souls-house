# Tells an account's owner when a resident's scheduled runs open a failing
# streak, and once more when they complete again (#754). The navbar's black
# count says the same thing to an owner who is signed in; this is for the
# owner who isn't. Five residents had open streaks on 5 Nov 2026 and none of
# their owners had been back since the count appeared.
#
# One email per streak: sent only from ScheduledRunFailureNotice#failing!,
# right after the streak's audit row is written, and the row is the latch.
# The recovery email goes only where a failing email went (the row's
# `emailed`), so nobody is told a thing has stopped that they were never
# told had started.
#
# When the cause is on the house's side, the email says so and asks nothing
# of the owner (Mira's amendment in eKnXDY): a step for the owner is offered
# only when the owner can actually take it. When the record doesn't say
# whose side it is (runtime_error, timed_out, unknown), it says the cause
# isn't identified yet and that investigating is ours.
class ResidentHealthMailer < ApplicationMailer

  # StaleRhythmPinNotice: a rhythm's pin left the resident's list and no
  # successor is on it, so its occurrences are refused. Once per seat and model.
  def rhythm_model_pin_stale(row)
    seat = row.auditable
    agent = seat.agent
    rhythm = seat.rhythm
    model = Agent.label_for_model(row.data["model_id"])
    mail(to: rhythm.account.owner.email_address, subject: "#{agent.name}'s rhythm \"#{rhythm.title}\" can't run on #{model}",
      body: "The rhythm \"#{rhythm.title}\" runs #{agent.name} on #{model}, which is no longer on #{agent.name}'s list of " \
        "models for conversations, and no newer model of that line is on the list. Its occurrences are refused until " \
        "the rhythm's model for #{agent.name} is changed, or #{model} is added back to the list.\n\n" \
        "Change the rhythm: #{account_rhythm_url(rhythm.account, rhythm)}\n" \
        "Or #{agent.name}'s list of models: #{edit_account_agent_url(rhythm.account, agent, tab: "settings")}\n\n" \
        "This is sent once for this rhythm and model.",
      content_type: "text/plain")
  end

  def allowance_braked(notice)
    agent = notice.agent
    mail(to: agent.account.owner.email_address, subject: "#{agent.name}'s scheduled work is allowance-braked",
      body: "Scheduled non-essential work for #{agent.name} is below the remaining subscription allowance threshold. " \
        "Human requests and essential work are unaffected. Change or disable the brake in the resident's Settings. " \
        "The house will check again without waking a model. Unknown allowance normally fails open; a known low reading " \
        "continues braking until its provider reset. This notice is sent once per known allowance window.",
      content_type: "text/plain")
  end

  # What the owner can do, per owner-side category: one sentence and where
  # to do it. Every other category is the house's to fix.
  OWNER_STEPS = {
    "needs_setup" => [ "Give %{name} a working key or connect a subscription in their Settings tab.", :settings ],
    "house_allowance_exhausted" => [ "Add to %{name}'s allowance from the account's Billing tab, or wait for next month's.", :billing ],
    "house_allowance_none" => [ "Choose a plan that includes a house-model allowance in the Billing tab, or give %{name} their own key in Settings.", :billing ],
    "authentication_error" => [ "Check the key, or reconnect the subscription, in %{name}'s Settings tab.", :settings ],
    "subscription_limit" => [ "Runs should complete again when the subscription's limit resets. To use a different subscription or a key, open %{name}'s Settings tab.", :settings ],
    "provider_credit_exhausted" => [ "Top up the account's API key at the provider, or switch %{name} to another key or subscription in their Settings tab.", :settings ],
    "model_unavailable" => [ "Choose a model their subscription includes in %{name}'s Settings tab.", :settings ],
    "model_not_on_list" => [ "Add the model back to %{name}'s list of models for conversations in their Settings tab, or choose another from %{name}'s button in that conversation.", :settings ],
    "model_selection_refused" => [ "Choose another model from %{name}'s button in that conversation, or change %{name}'s default model or list of models in their Settings tab.", :settings ],
    "fallback_cap_reached" => [ "Raise the paid fallback's cap in %{name}'s Settings tab, or wait for the next period.", :settings ],
    "fallback_payer_key_missing" => [ "Add the account's own OpenRouter key, or turn the paid fallback off, in %{name}'s Settings tab.", :settings ],
    "fallback_model_unavailable" => [ "Choose another paid fallback model in %{name}'s Settings tab.", :settings ],
    "paid_selection_unavailable" => [ "Check paid models for conversations in %{name}'s Settings tab, or choose another model from %{name}'s button in that conversation.", :settings ]
  }.freeze

  # Failures whose recorded fields don't say whose side they are on: the
  # email says the cause isn't identified yet and that looking is ours,
  # without claiming a house fault (Mira, #799 review).
  UNDIAGNOSED = %w[runtime_error timed_out unknown].freeze

  def self.owner_side?(category) = OWNER_STEPS.key?(category)

  def scheduled_runs_failing(streak)
    load(streak)
    data = streak.data || {}
    @category = data["category"].presence || "unknown"
    @cause = RunFailureNotice.cause_for(@category, provider: data["provider"])
    @since = format_time(data["since"])
    @count = data["count"].to_i
    @undiagnosed = !OWNER_STEPS.key?(@category) && (UNDIAGNOSED.include?(@category) || !RunFailureNotice::NO_REPLY_CAUSES.key?(@category))
    if (step = OWNER_STEPS[@category])
      @step = step.first % { name: @agent.name }
      @step_url = step.last == :billing ? account_billing_url(@account) : edit_account_agent_url(@account, @agent, tab: "settings")
    end
    mail(to: @owner.email_address, subject: "#{@agent.name}'s scheduled runs are failing")
  end

  def scheduled_runs_completing(streak, recovery)
    load(streak)
    @since = format_time(streak.data&.dig("since"))
    @at = format_time(recovery.data&.dig("at"))
    mail(to: @owner.email_address, subject: "#{@agent.name}'s scheduled runs are completing again")
  end

  # HookWarningNotice (YXQWOe): a resident's runs have carried a Chaos hook
  # warning for a day or more. Quotes the newest warning, which names events
  # and hook ids only, never a command or its output.
  def hook_warning_open(notice)
    load(notice)
    data = notice.data || {}
    @since = format_time(data["since"])
    @count = data["count"].to_i
    @warning = data["warning"].to_s.delete_prefix("Chaos hooks: ").delete_suffix(".")
    @settings_url = edit_account_agent_url(@account, @agent, tab: "settings")
    mail(to: @owner.email_address, subject: "#{@agent.name}'s Chaos hooks have shown a warning for a day")
  end

  # Sent only when a checked run came back with no warning after an emailed
  # notice; switching the events off ends the notice without this email. It
  # says what was seen, not that hooks fired: a run can report its hooks
  # without saying whether each one ran (Mira, #1420).
  def hook_warning_cleared(notice, cleared)
    load(notice)
    @since = format_time(notice.data&.dig("since"))
    @at = format_time(cleared.data&.dig("at"))
    mail(to: @owner.email_address, subject: "#{@agent.name}'s Chaos hooks no longer show a warning")
  end

  # A resident's provider subscription sign-in was marked expired (#844).
  # Sent the moment the house first sees it, to each confirmed owner and
  # admin of the resident's account (whoever runs the account reconnects
  # it, jZxLnY), one email each. Until 9 Nov 2026 the first anyone heard
  # was the run-failure streak email, from the second failed scheduled run
  # and to the account owner only: Daniel runs his father's resident as an
  # admin and found it lapsed mid-call.
  def provider_sign_in_expired(agent, provider, recipient)
    @agent = agent
    @account = agent.account
    @owner = recipient
    @provider_name = Agents::ProviderSubscriptionPresentation::PROVIDER_NAMES.fetch(provider.to_s, provider.to_s.titleize)
    @settings_url = edit_account_agent_url(@account, @agent, tab: "settings")
    @runs_url = edit_account_agent_url(@account, @agent, tab: "interactions")
    mail(to: recipient.email_address, subject: "#{@agent.name}'s #{@provider_name} sign-in needs reconnecting")
  end

  # A resident's container has been seen paused for half an hour or more
  # (Backup::PausedResidentWatchJob). On 21 Nov 2026 Mira sat frozen from
  # 04:08 to 06:50Z: the watch fired at 04:40, into the error tracker only,
  # and nobody acted until a resident noticed her failed runs. Daniel: "we
  # send an email to the owner of the account". It goes to the account's
  # owner and to the house's site admins, who are the ones able to act.
  #
  # Who may receive it is decided again here, when the email is sent, not
  # when it was queued (Mira, #1094): a recipient who is no longer the
  # owner or a site admin gets nothing, and the operator copy goes only to
  # someone who is a site admin now. The owner copy says what was observed
  # and asks nothing of them; the operator copy points to the recovery
  # runbook rather than a command, because freeing a resident safely means
  # first establishing that no backup still holds it.
  def resident_frozen(agent, since, recipient)
    @agent = agent
    @account = agent.account
    @owner = recipient
    @operator = recipient.site_admin
    return unless @operator || @account.memberships.confirmed.owners.exists?(user: recipient)

    @since = format_time(since)
    @runs_url = edit_account_agent_url(@account, @agent, tab: "interactions")
    mail(to: recipient.email_address, subject: "#{agent.name} is frozen")
  end

  # A resident turn entered state unknown (StuckResidentTurnAlertJob,
  # #1263). Operators only: resolving it needs proof that the old process
  # stopped, which only a site admin can establish. Who may receive it is
  # decided again here, at send time.
  def turn_outcome_unknown(turn, recipient)
    return unless recipient.site_admin

    @owner = recipient
    @turn = turn
    @agent = turn.agent
    @since = format_time((turn.unknown_since || turn.checked_at || Time.current).iso8601)
    @admitted = turn.admitted_at && format_time(turn.admitted_at.iso8601)
    @diagnostic = turn.completion_context["dispatch_diagnostic"].presence
    @admin_url = admin_resident_turns_url
    mail(to: recipient.email_address, subject: "#{@agent.name}'s turn is stuck: its outcome is unknown")
  end

  # GithubImportTrustWaitAlertJob (#1279): a GitHub import on its own server
  # waits for a site operator to grant runtime trust there. Site admins only.
  def github_import_waiting_for_trust(placement, recipient)
    return unless recipient.site_admin

    @owner = recipient
    @agent = placement.agent
    @account = @agent.account
    @import = @agent.github_resident_import
    @server_id = placement.provider_server_id
    @release_at = placement.birth_deadline_at && format_time(placement.birth_deadline_at.iso8601)
    @import_url = account_github_resident_import_url(@account, @import)
    mail(to: recipient.email_address, subject: "#{@agent.name} is waiting for a site operator to grant runtime trust")
  end

  private

  def load(streak)
    @agent = streak.auditable
    @account = @agent.account
    @owner = @account.owner
    @runs_url = edit_account_agent_url(@account, @agent, tab: "interactions")
  end

  def format_time(value)
    return if value.blank?

    zone = ActiveSupport::TimeZone[@owner&.timezone.to_s] || ActiveSupport::TimeZone["UTC"]
    Time.iso8601(value).in_time_zone(zone).strftime("%-d %B %Y, %H:%M %Z")
  end

end
