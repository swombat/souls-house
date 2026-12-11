# A resident's Telegram threads: reading one, declaring a quiet turn in one,
# sending into one, and listing its subscribers. Resident keys only: a
# person's key is 403 before anything is read or sent. Every lookup goes
# through the caller's own threads, so another resident's thread is 404 and
# nothing reaches Telegram (the harness checks WebMock saw no request). The
# subscriber list names no record, so it is swept as a self-case.
module ApiV1CrossAccountSweep

  TELEGRAM_HOST = "api.telegram.org".freeze

  def self.telegram_bot_token(side) = "#{side.account.id}:sweep-#{side.name}"

  # The side's resident with a bot, and a direct thread from its owner.
  # Telegram answers only this side's bot token. update_columns, not update!:
  # a token change would otherwise register a webhook.
  def self.telegram_thread(side)
    side.resident.update_columns(telegram_bot_token: telegram_bot_token(side), telegram_bot_username: "sweep_#{side.name}_bot")
    WebMock::API.stub_request(:post, "https://#{TELEGRAM_HOST}/bot#{telegram_bot_token(side)}/sendMessage")
      .to_return { { status: 200, body: { ok: true, result: { message_id: rand(10**6), date: Time.current.to_i } }.to_json } }
    side.resident.telegram_subscriptions.find_or_create_by!(user: side.user) { |s| s.telegram_chat_id = rand(10**9) }
  end

  # This request's own text, through this side's own bot, to this thread's
  # own chat: the stored row says which thread was recorded, the chat_id
  # which chat was actually sent to (Mira, #1333).
  def self.own_telegram_send(side, thread, text)
    WebMock::RequestPattern.new(:post, "https://#{TELEGRAM_HOST}/bot#{telegram_bot_token(side)}/sendMessage",
                                body: WebMock::API.hash_including("text" => text, "chat_id" => thread.telegram_chat_id))
  end

  sweep "GET /api/v1/telegram_conversations/:id", **RESIDENT_ONLY do |side, _kind|
    { path: "/api/v1/telegram_conversations/#{telegram_thread(side).to_param}" }
  end

  sweep "POST /api/v1/telegram_conversations/:conversation_id/quiet_reason", **RESIDENT_ONLY do |side, _kind|
    thread = telegram_thread(side)
    run = side.resident.agent_runtime_interactions.create!(
      trigger_kind: "telegram", run_id: SecureRandom.uuid, started_at: Time.current,
      conversation_obfuscated_id: thread.to_param, provider_auth_mode: "api_key"
    )
    reason = "Sweep quiet #{side.name}"
    { path: "/api/v1/telegram_conversations/#{thread.to_param}/quiet_reason",
      params: { runtime_run_id: run.run_id, reason: },
      effect: -> { run.reload.quiet_reason == reason && run.quiet_reason_at.present? } }
  end

  sweep "POST /api/v1/telegram_messages", **RESIDENT_ONLY, own: :created do |side, _kind|
    thread = telegram_thread(side)
    text = "Sweep send #{side.name} #{SecureRandom.hex(3)}"
    { path: "/api/v1/telegram_messages", params: { reply_to: thread.to_param, text: },
      # Stored in this thread and sent once through this side's own bot.
      effect: -> { thread.telegram_messages.exists?(role: "assistant", text:) &&
                   WebMock::RequestRegistry.instance.times_executed(own_telegram_send(side, thread, text)) == 1 } }
  end

  sweep_self "GET /api/v1/telegram_subscribers", key: :resident, refused: { human: :forbidden } do |side|
    thread = telegram_thread(side)
    { path: "/api/v1/telegram_subscribers", seen: [ thread.to_param ],
      read: ->(body) { body.fetch("subscribers").map { |subscriber| subscriber["thread_id"] } } }
  end

end
