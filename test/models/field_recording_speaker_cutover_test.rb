require "test_helper"
require "support/field_recording_helpers"

# The writer cutover (spec 2026-10-19 §11): `field:mark_unproven_namings_unknown`
# turns namings an old writer may have recorded as "human" into "unknown". It
# is run again after any rollback to old writers, so it stays live code.
class FieldRecordingSpeakerCutoverTest < ActiveSupport::TestCase

  include FieldRecordingHelpers

  setup do
    @account = accounts(:personal_account)
    @recording = long_ready_recording(account: @account, user: users(:user_1))
    @voice = @account.field_voices.create!(name: "Tomás")
  end

  def speaker(source, named_at: 1.day.ago)
    speaker = @recording.speakers.create!(label: "speaker_x#{@recording.speakers.count}", position: @recording.speakers.count)
    speaker.update_columns(field_voice_id: @voice.id, naming_source: source, named_at:)
    speaker
  end

  test "marks only human namings from before old writers stopped" do
    old_writer = speaker("human")
    stopped = Time.current
    new_writer = speaker("human", named_at: stopped + 1.minute)
    machine = speaker("machine")
    undated = speaker("human", named_at: nil)

    assert_equal 2, FieldRecordingSpeaker.mark_unproven_namings_unknown!(before: stopped)

    assert_equal "unknown", old_writer.reload.naming_source
    assert_equal "unknown", undated.reload.naming_source, "a human naming with no time can't be proven new"
    assert_equal "human", new_writer.reload.naming_source
    assert_equal "machine", machine.reload.naming_source
  end

end
