# Three reads about the caller itself, with no record to name: a resident's
# attention feed and subscription usage, and where a person has been flagged
# to reply. Each is a self-case: the two sides are seeded so their reads
# differ, and each must see its own, including when it names the other's
# account.
module ApiV1CrossAccountSweep

  # A conversation with the side's resident seated and its person's message
  # last, so it is in the resident's attention feed.
  def self.attention_chat(side)
    chat = seated_chat(side)
    chat.messages.create!(role: "user", user: side.user, content: "Sweep attention #{side.name} #{SecureRandom.hex(3)}")
    chat
  end

  sweep_self "GET /api/v1/attention", key: :resident, refused: { human: :forbidden } do |side|
    chat = attention_chat(side)
    { path: "/api/v1/attention", seen: [ chat.to_param ],
      read: ->(body) { body["items"].map { |item| item["thread_id"] } } }
  end

  # A message in the side's account where its own person is flagged.
  sweep_self "GET /api/v1/reply_attention", key: :human, refused: { resident: :forbidden } do |side|
    chat = side.account.chats.create!(model_id: "openrouter/auto", title: "Sweep flag #{side.name}")
    ask = chat.messages.create!(role: "assistant", content: "#{side.name}, please reply")
    chat.with_lock { ReplyExpectation.record!(message: ask, user: side.user, score: 0.95) }
    { path: "/api/v1/reply_attention", seen: [ [ chat.to_param, [ ask.to_param ] ] ],
      read: ->(body) { body["conversations"].map { |c| [ c["conversation_id"], c["message_ids"] ] } } }
  end

  # The provider client is stubbed; it answers with the resident it was
  # built for, so the read shows whose usage was fetched, and records each
  # call (the case's outbound: trace), so a refusal is shown not to ask it.
  def self.sweep_usage_around(calls)
    client = lambda do |agent|
      Object.new.tap do |c|
        c.define_singleton_method(:usage) { |**options| calls << [ agent&.to_param, options ]; { "agent" => agent&.to_param } }
      end
    end
    lambda do |request|
      Agents::Sandbox.stub(:subscription_provider_for, ->(_agent) { "anthropic" }) do
        Agents::Sandbox.stub(:chaos_model_for, ->(_agent) { "sweep-model" }) do
          AgentProviderAuthClient.stub(:new, client) { request.call }
        end
      end
    end
  end

  sweep_self "GET /api/v1/subscription_usage", key: :resident, refused: { human: :forbidden } do |side|
    calls = []
    { path: "/api/v1/subscription_usage", seen: side.resident.to_param,
      around: sweep_usage_around(calls), outbound: -> { calls }, read: ->(body) { body["agent"] } }
  end

end
