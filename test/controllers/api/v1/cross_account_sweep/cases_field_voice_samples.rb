# Voice samples, under a voice and on their own. A resident key may work on
# uploaded samples no person has confirmed, in its home account
# (VoiceSamplesController), so these sweep both key kinds on such a sample.
module ApiV1CrossAccountSweep

  # A mono 16-bit 16 kHz WAV of four seconds; seed varies the content.
  def self.sweep_wav(seed = 1)
    pcm = [ seed ].pack("s<") * 64_000
    "RIFF".b + [ pcm.bytesize + 36 ].pack("V") + "WAVEfmt " +
      [ 16, 1, 1, 16_000, 32_000, 2, 16 ].pack("VvvVVvv") + "data" + [ pcm.bytesize ].pack("V") + pcm
  end

  # An uploaded candidate, as a machine upload leaves it: unconfirmed and
  # not yet eligible, with its own audio.
  def self.sweep_sample(side)
    voice = sweep_voice(side)
    FieldVoiceSamples::Uploads.create!(voice:, by: nil, file: StringIO.new(sweep_wav),
      metadata: { "idempotency_key" => "sweep-#{SecureRandom.hex(4)}", "source_session" => "sweep" })
  end

  def self.sample_paths(sample)
    {
      nested: "/api/v1/field/voices/#{sample.field_voice.to_param}/samples/#{sample.to_param}",
      flat: "/api/v1/field/samples/#{sample.to_param}"
    }
  end

  sweep "GET /api/v1/field/voices/:voice_id/samples" do |side, _kind|
    sample = sweep_sample(side)
    { path: "/api/v1/field/voices/#{sample.field_voice.to_param}/samples" }
  end

  # Multipart, not JSON: the request carries the WAV.
  sweep "POST /api/v1/field/voices/:voice_id/samples", own: :created do |side, _kind|
    voice = sweep_voice(side)
    audio = Rack::Test::UploadedFile.new(StringIO.new(sweep_wav(2)), "audio/wav", true, original_filename: "sweep.wav")
    { path: "/api/v1/field/voices/#{voice.to_param}/samples", as: nil,
      params: { audio:, idempotency_key: "sweep-upload", source_session: "sweep" },
      effect: -> { voice.samples.where(removed_at: nil).exists? } }
  end

  { nested: "/api/v1/field/voices/:voice_id/samples/:id", flat: "/api/v1/field/samples/:id" }.each do |shape, template|
    sweep "GET #{template}" do |side, _kind|
      { path: sample_paths(sweep_sample(side))[shape] }
    end

    sweep "GET #{template}/audio" do |side, _kind|
      sample = sweep_sample(side)
      { path: "#{sample_paths(sample)[shape]}/audio", params: { digest: sample.source_digest } }
    end

    # Excluding an unconfirmed candidate is open to both kinds; including one
    # is listening testimony and isn't (the controller's own tests).
    %w[PATCH PUT].each do |verb|
      sweep "#{verb} #{template}" do |side, _kind|
        sample = sweep_sample(side)
        { path: sample_paths(sample)[shape], params: { included: false, digest: sample.source_digest },
          effect: -> { sample.reload.excluded? } }
      end
    end

    sweep "DELETE #{template}", own: :no_content do |side, _kind|
      sample = sweep_sample(side)
      { path: sample_paths(sample)[shape], params: { digest: sample.source_digest },
        effect: -> { sample.reload.removed_at.present? } }
    end
  end

end
