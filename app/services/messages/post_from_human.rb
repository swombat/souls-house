# The one way a human's message enters a chat (#94 B, step 3). The web
# controller calls it today and the app API will, so a message from the phone
# wakes exactly the residents a message from the browser does. Request
# concerns (auth, audit, response shape) stay with the caller.
class Messages::PostFromHuman

  Result = Struct.new(:status, :message, :sole_resident, :draft_consumed, keyword_init: true) do
    def created? = status == :created
    def duplicate? = status == :duplicate
    def invalid? = status == :invalid
    def dispatch_unavailable? = status == :dispatch_unavailable
    def attachment_claimed? = status == :attachment_claimed
    def voice_mode_unavailable? = status == :voice_mode_unavailable
    def draft_consumed? = !!draft_consumed
  end

  # What a retry is compared against (ADR 0004): written at create and never
  # changed by edit, discard or restore. A text-only send keeps its v1 digest;
  # a send with attachments (step 4c) is v2 and also covers each file's
  # checksum, size and name in order, so a retry that re-uploaded the same
  # file still matches and a different file is a conflict. Not its content
  # type: ActiveStorage re-identifies that from the bytes when the file is
  # attached, so it can change between a send and its retry while the file
  # stays the same, and the checksum already pins the bytes. A blob that
  # can't be resolved (nil) digests as an empty slot, so it never matches.
  def self.submission_digest(content:, blobs: [])
    return "v1:" + Digest::SHA256.hexdigest({ content: content.to_s }.to_json) if blobs.empty?

    files = blobs.map { |b| b && [ b.checksum, b.byte_size, b.filename.to_s ] }
    "v2:" + Digest::SHA256.hexdigest({ content: content.to_s, attachments: files }.to_json)
  end

  # draft: the author's ConversationDraft and the revision the client sent.
  # The web and general API can send one; a native send never clears a web draft.
  # voice_mode: the text was spoken in the conversation's voice mode and the
  # reply will be read aloud. Refused before anything is written when the mode
  # is not available to the account (VoiceMode), so the switch is enforced here
  # and not only by the composer hiding its button.
  def initialize(chat:, user:, content:, files: nil, audio_signed_id: nil, client_message_id: nil, draft: nil, draft_revision: nil, stone_revisions: [], voice_mode: false, companion_device: nil, consume_own_duplicate: false)
    @chat = chat
    @draft = draft
    @draft_revision = draft_revision
    @user = user
    @content = content
    @files = files
    @audio_signed_id = audio_signed_id
    @client_message_id = client_message_id
    @stone_revisions = stone_revisions
    @voice_mode = voice_mode
    @companion_device = companion_device
    @consume_own_duplicate = consume_own_duplicate
  end

  # Acceptance is one primary transaction: the message, the caller's audit
  # (on_persisted) and, when residents are mentioned, the durable intent to
  # wake them (MessageDispatch, #94 B step 4b-ii). If any of it raises before
  # commit, none of it exists and the error propagates. Anything that fails
  # after commit (a model's after_commit callback, or the wake's enqueue)
  # leaves the send accepted: it is logged, and the wake lapses to expired
  # rather than being recovered (the person asks again).
  #
  # An app upload (a blob) belongs to one message only. Its claim is part of
  # the same transaction: the blobs are locked, and a send that finds one
  # already attached is refused with nothing written (attachment_claimed).
  #
  # A send that needs a wake is refused before anything is written while live
  # activity is off, since there is then no durable run to reserve.
  def call(on_persisted: nil)
    message = @chat.messages.build(content: @content, user: @user, role: "user")
    message.stone_revisions = @stone_revisions
    message.companion_device = @companion_device if @companion_device
    if @voice_mode
      unless VoiceMode.available_for?(@chat.account)
        return Result.new(status: :voice_mode_unavailable, message: message, sole_resident: @chat.sole_resident.present?)
      end
      message.voice_mode = true
      # Spoken. Since #761 the panel sends each turn's recording with its
      # ElevenLabs text, and it is attached below exactly as a voice note's is
      # (#770). A turn sent without one (the rough live-transcript fallback
      # when the recording wasn't kept) is still spoken.
      message.audio_source = true
    end
    if @client_message_id
      message.client_message_id = @client_message_id
      message.submission_digest = self.class.submission_digest(content: @content, blobs: app_blobs)
    end
    if @files.present?
      message.attachments.attach(@files)
      # A file with no caption is a message, as in Chat#create_with_message.
      message.skip_content_validation = @content.blank?
    end

    # A room with one resident wakes it automatically (Message writes that
    # dispatch), so a mention there would be a second wake.
    sole_resident = @chat.sole_resident.present?
    target_ids = sole_resident ? [] : @chat.mentioned_agent_ids(@content.to_s)
    busy_mentioned = sole_resident ? [] : @chat.busy_mentioned_agents(@content.to_s)
    # A spoken turn carries no tag; VoiceMode.addressee says who it is for. A
    # mention of a busy resident is still an explicit recipient: no fallback.
    voice_busy = []
    if @voice_mode && !sole_resident && target_ids.empty? && busy_mentioned.empty? && (addressee = VoiceMode.addressee(@chat, @content))
      @chat.agent_must_wait?(addressee) ? voice_busy << addressee : target_ids = [ addressee.id ]
    end
    if target_ids.any? && !AgentRuntimeInteraction.live_activity_enabled?
      return Result.new(status: :dispatch_unavailable, message: message, sole_resident: sole_resident)
    end

    dispatch = nil
    saved_id = nil
    claimed = true
    own_duplicate = nil
    draft_consumed = false
    saved = begin
      Message.transaction do
        next claimed = false unless claim_uploads

        audio_blob = @audio_signed_id.present? ? attach_audio(message) : nil

        persist = lambda do
          next true if message.save

          if @consume_own_duplicate && message.errors.added?(:base, :duplicate_message)
            own_duplicate = find_own_duplicate_of_last_message(message, audio_blob: audio_blob)
            next true if own_duplicate
          end
          false
        end

        accepted = @draft ? @draft.accept_send!(message, revision: @draft_revision, &persist) : persist.call
        next false unless accepted

        if own_duplicate
          draft_consumed = @draft.present?
          next false
        end

        draft_consumed = @draft.present?

        on_persisted&.call(message)
        dispatch = MessageDispatch.accept!(message: message, target_agent_ids: target_ids) if target_ids.any?
        # A mention of a resident already responding here, or being backed up,
        # waits for that to end.
        unless sole_resident
          @chat.queue_wakes_for_busy!(busy_mentioned, requested_by: "a mention from #{message.author_name}", message: message)
          @chat.queue_wakes_for_busy!(voice_busy, requested_by: "a spoken turn from #{message.author_name}", message: message)
        end
        saved_id = message.id
        true
      end
    rescue StandardError => e
      # Commit callbacks run, and can raise, after the commit. Whether this
      # send was accepted is whether its row exists, not whether we raised.
      raise unless saved_id && Message.exists?(saved_id)

      Rails.logger.warn "[PostFromHuman] message #{saved_id} accepted; an after-commit step failed: #{e.class}: #{e.message}"
      true
    end

    if !claimed
      Result.new(status: :attachment_claimed, message: message, sole_resident: sole_resident)
    elsif saved
      enqueue(dispatch) if dispatch
      Result.new(status: :created, message: message, sole_resident: sole_resident, draft_consumed: draft_consumed)
    elsif own_duplicate
      Result.new(status: :duplicate, message: own_duplicate, sole_resident: sole_resident, draft_consumed: draft_consumed)
    elsif message.errors.added?(:base, :duplicate_message)
      Result.new(status: :duplicate, message: message, sole_resident: sole_resident, draft_consumed: false)
    else
      Result.new(status: :invalid, message: message, sole_resident: sole_resident)
    end
  end

  private

  # When a web send retries a message that already landed as this user's last
  # message (with no new files attached, and matching the exact audio blob for
  # audio-bearing retries), treat the draft as consumed so the composer clears
  # instead of stranding the already-sent text.
  def find_own_duplicate_of_last_message(message, audio_blob:)
    return nil if @files.present? || message.content.blank?

    last_message = @chat.messages.kept.where.not(id: nil).reorder(created_at: :desc).first
    return nil unless last_message && last_message.user_id == @user.id
    return nil unless last_message.content == message.content && last_message.rich_ui == message.rich_ui

    if @audio_signed_id.present?
      return nil unless audio_blob && last_message.audio_recording.attached?
      return nil unless last_message.audio_recording.blob_id == audio_blob.id
    end

    last_message
  end

  # The digest is only written for app sends, whose files are blobs.
  def app_blobs
    Array(@files).grep(ActiveStorage::Blob)
  end

  # Locks this send's app uploads and refuses if any is already part of a
  # message; a concurrent send of the same upload waits here for this one's
  # commit and then sees its attachment. Records each file's place in the
  # submission, since the attachment rows don't keep order (#94 B, 4c).
  def claim_uploads
    blobs = app_blobs
    return true if blobs.empty?

    ids = blobs.map(&:id).uniq.sort
    locked = ActiveStorage::Blob.where(id: ids).order(:id).lock.to_a
    # A cleanup may have removed a blob after the controller resolved its
    # signed ID. A stale object is not a claim on a row that no longer exists.
    return false unless locked.map(&:id) == ids
    return false if ActiveStorage::Attachment.where(blob_id: ids).exists?

    locked_by_id = locked.index_by(&:id)
    blobs.each_with_index do |blob, position|
      metadata = locked_by_id.fetch(blob.id).metadata.merge("position" => position)
      blob.update_column(:metadata, metadata)
    end
    true
  end

  def enqueue(dispatch)
    MessageDispatchJob.perform_later(dispatch)
  rescue StandardError => e
    Rails.logger.warn "[PostFromHuman] dispatch #{dispatch.id} enqueue failed, wake will lapse: #{e.class}: #{e.message}"
  end

  # Inside the send's transaction: the recording stays locked until commit, so
  # a discard or sweep either finished first (the message keeps its text and
  # goes without audio) or waits and then finds it attached.
  def attach_audio(message)
    blob = VoiceNote.lock_for_send(@audio_signed_id)
    unless blob
      Rails.logger.warn "Invalid or removed audio_signed_id for message in chat #{@chat.id}"
      return nil
    end

    message.audio_recording.attach(blob)
    message.audio_source = true
    blob
  end

end
