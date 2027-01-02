# What the browser needs to read a resident message aloud with Phonon
# (jEDyze): the engine SpeechEngine decides for this resident, the text from
# the shared speech formatter, with numbers written out, and the resident's
# Phonon voice. `for=voice_mode` gives voice mode's capped text (VoiceMode);
# `for=read_aloud` (the header's speaker) and Listen get the whole message.
#
# Under ElevenLabs this answers with the engine and no text: the browser then
# uses the streamed speech (voice mode) or the stored audio (Listen), so a
# person never gets Phonon in an ElevenLabs account by accident, nor the
# reverse. An unavailable engine comes with the reason to show.
class Messages::SpeechTextsController < Messages::BaseController

  def show
    offered_only = params[:for].in?(%w[voice_mode read_aloud])
    return head(:forbidden) if offered_only && !VoiceMode.status_for(@chat.account).offered
    return head(:unprocessable_entity) unless @message.voice_available

    engine = SpeechEngine.for(@chat.account, @message.agent)
    body = engine.as_json
    if engine.phonon?
      body.merge!("text" => SpeechNumbers.spell(spoken_text), "voice" => SpeechEngine.phonon_voice_for(@message.agent))
    end
    response.headers["Cache-Control"] = "no-store"
    render json: body
  end

  private

  def spoken_text
    return VoiceMode.speech_text(@message) if params[:for] == "voice_mode"

    @message.content_for_speech(limit: Message::SpeechText::PHONON_MAX_LENGTH)
  end

end
