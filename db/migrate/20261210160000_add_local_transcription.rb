# Local transcription of split-channel call recordings (jMAQOj): which engine
# made each attempt and each transcript, the overlap the local engine reports,
# and the Site Admin switch (on by default; nothing goes local until the
# accessory's URL and token are configured).
class AddLocalTranscription < ActiveRecord::Migration[8.1]

  def change
    add_column :field_recording_dispatches, :engine, :string, limit: 32, default: "scribe", null: false
    add_column :field_recordings, :transcript_engine, :string, limit: 32
    add_column :field_recordings, :overlap_spans, :jsonb
    add_column :settings, :local_transcription_enabled, :boolean, default: true, null: false
  end

end
