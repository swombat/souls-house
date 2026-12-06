class ResidentTurnCompletion

  def initialize(turn, result)
    @turn, @result = turn, result
  end

  def call
    context = @turn.completion_context
    if context["orientation_snapshot"]
      status = Agents::DailyJournalStatus.new(@turn.agent)
      if status.grown_since?(context["orientation_snapshot"]) && @turn.agent.oriented_at.blank?
        @turn.agent.update!(oriented_at: Time.current)
      end
      if context["orientation_context"] == "birth"
        if @result["status"].between?(200, 299)
          @turn.agent.update!(orientation_completed_at: Time.current)
        else
          @turn.agent.update!(orientation_last_error: "Runtime returned HTTP #{@result['status']}", orientation_last_error_at: Time.current)
        end
      end
    end
    if context["safeguard_detection_id"]
      detection = SafeguardDetection.find_by(id: context["safeguard_detection_id"])
      detection&.update!(cold_offer_outcome: @result["status"] == 200 ? "no_response" : "failed") unless detection&.reclaimed?
    end
    finish_telegram(context) if context["telegram_subscription_id"]
    SafeguardRoll.acknowledge_conversation!(context, @result)
    surface_provider_failure(context)
  end

  private

  def finish_telegram(context)
    subscription = TelegramSubscription.find_by(id: context["telegram_subscription_id"], agent: @turn.agent)
    return unless subscription

    SafeguardRoll.acknowledge_telegram!(subscription: subscription, detection_id: context["safeguard_roll_id"], result: @result)
  end

  def surface_provider_failure(context)
    interaction = @turn.agent_runtime_interaction
    body = @result["body"]
    if interaction.provider == "kimi"
      text = KimiCodeNotice.text(ModelRefusal.error_kind(body))
    elsif interaction.provider_auth_mode == "oauth_account"
      case ModelRefusal.error_kind(body)
      when "auth_expired"
        provider = JSON.parse(@turn.payload)["provider"]
        @turn.agent.mark_provider_connection_status!(provider, "expired")
        if interaction.chat
          notice = ProviderAuthExpiredNotice.post!(chat: interaction.chat, agent: @turn.agent)
          interaction.update_columns(failure_notice_message_id: notice.id) if notice
          return
        end
        text = ProviderAuthExpiredNotice.text(agent: @turn.agent)
      when "subscription_limit"
        text = AgentSubscriptionUsage.new(body["subscription_usage"]).user_message
      when "model_unavailable"
        text = ModelUnavailableNotice.text(agent: @turn.agent, model: interaction.model, link: interaction.chat.present?)
      end
    end
    return unless text
    if interaction.chat
      interaction.chat.messages.create!(role: "assistant", agent: @turn.agent, content: "_#{text}_")
    elsif context["telegram_subscription_id"]
      subscription = TelegramSubscription.find_by(id: context["telegram_subscription_id"], agent: @turn.agent)
      # The owner's provider trouble is not the group's business.
      @turn.agent.telegram_send_message(subscription.telegram_chat_id, ERB::Util.html_escape(text)) if subscription&.direct?
    end
  end

end
