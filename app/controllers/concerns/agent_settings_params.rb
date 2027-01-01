# The resident settings a person may submit, shared by the web resident pages
# and the human-key API so both permit, strip and audit exactly the same way.
# Expects `params` and, for updates, `@agent`.
module AgentSettingsParams

  extend ActiveSupport::Concern

  private

  def agent_params
    permitted = params.require(:agent).permit(
      :name, :system_prompt,
      :model_id, :active, :paused, :colour, :icon,
      :thinking_enabled, :thinking_budget, :reasoning_effort,
      :telegram_bot_token, :telegram_bot_username,
      :voice_id, :persistent_session, :persistent_wake_session, :scheduled_wakes_enabled,
      :heartbeat_wakes_per_day, :session_idle_timeout_minutes, :session_max_age_minutes,
      :session_context_budget_tokens, :turn_timeout_minutes, :subagents_enabled, :plan_offer_enabled,
      :resident_may_switch_model, :allowance_brake_threshold_percent, :scheduled_wakes_essential,
      :account_admin,
      subagent_models: [], switchable_model_ids: [], model_efforts: {}
    )

    permitted.delete(:telegram_bot_token) if permitted[:telegram_bot_token].blank?
    api_request = respond_to?(:current_api_user, true)
    actor = api_request ? current_api_user : Current.user
    # Resident admin is an owner's call, made on the web: never over the API
    # (so no key, a resident's or a person's, can grant it), never by an admin.
    permitted.delete(:account_admin) if api_request || !(@agent && @agent.account.owned_by?(actor)) || @agent.account.personal?
    unless @agent && Agents::AllowanceBrake.manageable_by?(@agent.account, actor)
      permitted.delete(:allowance_brake_threshold_percent)
      permitted.delete(:scheduled_wakes_essential)
    end
    permitted[:allowance_brake_threshold_percent] = nil if permitted.key?(:allowance_brake_threshold_percent) && permitted[:allowance_brake_threshold_percent].blank?
    strip_externally_managed_params!(permitted) if @agent&.identity_owned_by_agent?
    permitted
  end

  def birth_params
    params.require(:agent).permit(
      :name, :system_prompt, :model_id, :colour, :icon,
      :scheduled_wakes_enabled, :open_beginning
    )
  end

  def strip_externally_managed_params!(permitted)
    Agent::EXTERNALLY_MANAGED_ATTRIBUTES.each do |attribute|
      permitted.delete(attribute)
    end
  end

  def agent_audit_data(attrs)
    attrs.except(:telegram_bot_token).to_h
  end

end
