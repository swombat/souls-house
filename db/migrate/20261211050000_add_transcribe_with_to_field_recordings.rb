# "Re-transcribe with Scribe" (jMAQOj): a copy of a recording the house
# transcribed itself, sent straight to Scribe so the two transcripts can be
# compared. nil routes as usual; "scribe" means the local engine is skipped.
class AddTranscribeWithToFieldRecordings < ActiveRecord::Migration[8.1]

  def change
    add_column :field_recordings, :transcribe_with, :string, limit: 32
  end

end
