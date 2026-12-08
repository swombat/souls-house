# The room's platform line when a resident's run fails again. It says what
# the people there need: that the resident didn't respond (or failed after a
# reply that stands), the run's safe category, and how long the streak is.
# It never carries run output or error text; "Why?" links to the run log for
# people who can open it.
class RunFailureNotice

  NO_REPLY_CAUSES = {
    "needs_setup" => "it has no usable credential or allowance for its model",
    "house_allowance_exhausted" => "its house allowance is used up for this month",
    "house_allowance_none" => "its plan includes no house-model allowance",
    "house_provider_refused" => "the house's model provider refused a request it made",
    "subscription_limit" => "the run's output looked like its subscription's usage limit",
    "fallback_off" => "its paid fallback was switched off while the run was on it",
    "fallback_cap_reached" => "its paid fallback reached the cap its owner set for this period",
    "fallback_payer_key_missing" => "its paid fallback is on but the account has no OpenRouter key of its own",
    "fallback_model_unavailable" => "its paid fallback model is no longer one it can use",
    "fallback_provider_refused" => "its paid fallback's provider refused a request it made",
    "paid_selection_unavailable" => "the paid model selected for that conversation couldn't be used for this turn",
    "runtime_unavailable" => "its runtime couldn't be reached",
    "container_paused" => "its container is paused, and what paused it isn't confirmed",
    "session_stuck" => "an earlier turn was cut off and the house can't confirm it stopped; it can't take new turns until a site admin clears that",
    "model_not_on_list" => "the model selected for that conversation is no longer on its list of models for conversations",
    "model_selection_refused" => "the house couldn't use the model selected for that conversation",
    "model_unavailable" => "its model isn't available on its subscription",
    "provider_challenge" => "its model provider's edge answered with HTTP 403, a Cloudflare challenge page",
    "provider_transient" => "its model provider answered with a server error or an overload",
    "provider_credit_exhausted" => "the account's API key is out of credit; the account owner tops it up at the provider",
    "runtime_error" => "the run ended in an error",
    "timed_out" => "the run timed out",
    "authentication_error" => "the run's output looked like an authentication error",
    "unknown" => "the run failed and the cause isn't identified"
  }.freeze

  def self.cause_for(category, provider: nil)
    if category == ProviderCreditRefusal::KIND && (label = Agents::SubagentCatalog::PROVIDER_LABELS[provider.to_s])
      return "the account's #{label} API key is out of credit; the account owner tops it up at the provider"
    end

    NO_REPLY_CAUSES.fetch(category, NO_REPLY_CAUSES.fetch("unknown"))
  end

  def self.post!(run, streak)
    new(run, streak).post!
  end

  def initialize(run, streak)
    @run = run
    @streak = streak
    @agent = run.agent
    @chat = run.chat
  end

  def post!
    @chat.messages.create!(role: "system", content: content, notice_link: link)
  end

  def content
    tally = if @streak.truncated
      # The scan stopped before the streak's start: a lower bound, no start time.
      "#{@streak.count} or more failed runs in a row"
    else
      "#{@streak.count.ordinalize} failed run in a row since #{since_label}"
    end
    if replied?
      ended = @run.failure_category == "timed_out" ? "timed out" : "ended with an error"
      # A provider-edge or BYO out-of-credit failure names itself even after a
      # reply: the people here can see the cause was upstream (eOyrdJ, #736).
      cause = (": #{self.class.cause_for(@run.failure_category, provider: @run.provider)}" if
        @run.failure_category.in?(AgentRuntimeInteraction::FailureReport::PROVIDER_EDGE_CATEGORIES) ||
          @run.failure_category == ProviderCreditRefusal::KIND)
      "#{@agent.name}'s run #{ended} after replying#{cause} (#{tally})."
    else
      "#{@agent.name} couldn't respond here: #{self.class.cause_for(@run.failure_category, provider: @run.provider)} (#{tally})."
    end
  end

  private

  # A reply that reached the room is never erased by the wording. Only a
  # visible reply this run posted in this room counts: not another run's
  # reply, a rhythm opening, a progress or streaming row, a discarded or
  # empty post, or unreclaimed safeguard-labelled house speech.
  def replied?
    replies = @run.linked_messages.kept
      .where(role: "assistant", agent_id: @agent.id, chat_id: @chat.id, progress_message: false, streaming: false)
      .without_safeguard_label
      .where.missing(:rhythm_occurrence)
    with_attachments = ActiveStorage::Attachment.where(record_type: "Message", name: "attachments").select(:record_id)
    replies.where("messages.content ~ '[^[:space:]]'").or(replies.where(id: with_attachments)).exists?
  end

  # The resident's Runs tab, which the people of its home account can open.
  # A guest resident's room gets no link they couldn't follow.
  def link
    return unless @chat.account_id == @agent.account_id

    { label: "Why?", path: Rails.application.routes.url_helpers.edit_account_agent_path(@agent.account, @agent, tab: "interactions") }
  end

  def since_label
    zone = ActiveSupport::TimeZone[@chat.account.owner&.timezone.to_s] || ActiveSupport::TimeZone["UTC"]
    since = @streak.since.in_time_zone(zone)
    format = since.to_date == @run.finished_at.in_time_zone(zone).to_date ? "%H:%M %Z" : "%-d %b %H:%M %Z"
    since.strftime(format)
  end

end
