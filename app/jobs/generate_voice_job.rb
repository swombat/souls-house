# Listen's stored audio, made by ElevenLabs on the key SpeechEngine resolves
# now (the account's own, or the house's where a site admin allows it), only
# while SpeechEngine still says this resident speaks through ElevenLabs (the
# account may have switched to Phonon, or lost the house key, since the
# request). A pocket device waiting on this reply hears that it is ready
# (CompanionDevice::Pocket#announce_pocket_audio).
class GenerateVoiceJob < ApplicationJob

  queue_as :default

  retry_on ElevenLabsTts::Error, wait: 5.seconds, attempts: 3
  retry_on AudioGain::Failed, wait: 5.seconds, attempts: 2
  discard_on ActiveRecord::RecordNotFound
  # Two Listen presses on one message make one render (eOyXXJ).
  limits_concurrency to: 1, key: ->(message) { "generate-voice-#{message.id}" }, duration: 5.minutes

  # The voice and delivery are read once, here, and the audio is marked with
  # that snapshot's digest, so a change made while ElevenLabs works never
  # labels the older sound as current.
  # surface "pocket": the automatic render for a stone's reply, under
  # SpeechEngine.for_pocket rather than the account's browser engine.
  def perform(message, surface: "listen")
    return unless message.voice_available

    agent = message.agent
    voice_id = agent.voice_id
    delivery = agent.speech_delivery
    digest = delivery.digest(voice_id)
    return CompanionDevice.announce_pocket_audio(message) if message.voice_audio_made_with?(digest)

    account = message.chat.account
    engine = surface == "pocket" ? SpeechEngine.for_pocket(account, agent) : SpeechEngine.for(account, agent)
    return unless engine.elevenlabs? && engine.available

    key = SpeechEngine.eleven_labs_key(account) or return

    text = message.content_for_speech
    return if text.blank?

    audio_data = ElevenLabsTts.synthesize(text, voice_id:, api_key: key.value, house: key.house?, delivery:)
    # Counted once the provider has made the audio, before anything local
    # that could still fail after it has billed (Carl, #1076).
    SpeechCharge.record!(key:, account:, agent:, message:, surface:, text:)
    audio_data = AudioGain.apply(audio_data, delivery.gain_db, tempo: delivery.tempo)

    message.voice_audio.attach(
      io: StringIO.new(audio_data),
      filename: "voice-#{message.to_param}.mp3",
      content_type: "audio/mpeg",
      metadata: { "voice_digest" => digest }
    )
    CompanionDevice.announce_pocket_audio(message)
  end

end
