# A resident's Telegram media (TelegramMediaController): the original file and
# its preview frames, found through the calling resident's own Telegram
# threads. Resident keys only (a person's key gets 403). The owner's answer is
# a redirect to the file.
module ApiV1CrossAccountSweep

  def self.sweep_telegram_photo(side)
    subscription = side.resident.telegram_subscriptions.create!(user: side.user, telegram_chat_id: rand(1_000..999_999))
    message = subscription.telegram_messages.create!(role: "user", text: "[Photo]", media_kind: "photo",
      media_status: "ready", sent_at: Time.current)
    image = Rails.root.join("test/fixtures/files/test_image.png")
    message.media.attach(io: File.open(image), filename: "sweep-photo.png", content_type: "image/png")
    message.preview_frames.attach(io: File.open(image), filename: "sweep-frame.png", content_type: "image/png")
    [ subscription, message ]
  end

  TELEGRAM_MEDIA = { keys: :resident, refused: { human: :forbidden }, own: :found }.freeze

  sweep "GET /api/v1/telegram_conversations/:conversation_id/messages/:message_id/media", **TELEGRAM_MEDIA do |side, _kind|
    subscription, message = sweep_telegram_photo(side)
    { path: "/api/v1/telegram_conversations/#{subscription.to_param}/messages/#{message.to_param}/media" }
  end

  sweep "GET /api/v1/telegram_conversations/:conversation_id/messages/:message_id/preview_frames/:id", **TELEGRAM_MEDIA do |side, _kind|
    subscription, message = sweep_telegram_photo(side)
    frame = message.preview_frames_attachments.first
    { path: "/api/v1/telegram_conversations/#{subscription.to_param}/messages/#{message.to_param}/preview_frames/#{frame.to_param}" }
  end

end
