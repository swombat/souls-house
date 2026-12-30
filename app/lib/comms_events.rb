# Applies one signed connector event to a comms ServiceConnection. Same rule
# as RunnerEnrollment: every check under the connection's row lock first,
# then the nonce, then the change, all in one transaction. A refusal leaves
# the nonce table and the comms tables untouched.
#
# Telegram (proposal 2026-10-11) adds:
# - message identity per chat (typed peers), edits ordered by the provider's
#   edit time, and deletions as tombstones that nothing can undo;
# - per-chat sync state and checkpoints;
# - login events bound to the connection's login generation, so an event
#   from an older or cancelled attempt is refused;
# - the pool's availability for the connection;
# - an optional event sequence number: Rails records the highest one it has
#   committed and returns it, which is the connector's acknowledgement (§5a).
#
# WhatsApp binds every event to its pairing attempt instead of a login
# generation: the connector stamps "attempt" (the callback secret version its
# start_pairing carried) and anything from another attempt is refused,
# checked here under the row lock, so nothing can slip in between a restart
# and its start_pairing.
module CommsEvents

  MAX_BATCH = 200
  NONCE_RETENTION = (CommsSignature::MAX_SKEW * 2 + 60).seconds
  MAX_QR_LIFETIME = 5.minutes
  # WhatsApp's phone pairing code: 8 characters from its linking alphabet,
  # sent as XXXX-XXXX and stored without the dash.
  PHONE_CODE = /\A[A-Z0-9]{4}-?[A-Z0-9]{4}\z/
  # Why no phone code came, in the connector's fixed words
  # (provider.PhoneCode*). Never WhatsApp's text, which can carry the number.
  PHONE_CODE_FAILURES = %w[phone_invalid rate_limited not_ready expired failed].freeze
  MESSAGE_FIELDS = %w[provider_message_id chat sender_id sender_name sent_at body media_kind caption edited_at].freeze
  EDIT_FIELDS = %w[provider_message_id chat body caption edited_at].freeze
  CHAT_FIELDS = %w[provider_chat_id name kind last_activity_at sync_state].freeze
  LOGIN_FAILURES = %w[expired password_invalid flood_wait failed].freeze
  LOGIN_EVENTS = %w[pairing.qr pairing.phone_code pairing.phone_code_failed login.qr login.code_sent
                    login.password_required login.failed status.changed].freeze
  # Where Telegram sent a phone sign-in's code (services/telegram-connector,
  # account.CODE_DELIVERIES).
  CODE_DELIVERIES = %w[app sms call fragment email other].freeze
  # Refusals that mean "this authenticated lifecycle event is out of date"
  # (an older login attempt, a replaced or expired QR, a login that already
  # finished, an earlier pairing attempt), not "this event is wrong".
  # Sequenced, they are acknowledged as no-ops so the ordered outbox behind
  # them keeps moving; nothing about them is applied. (An earlier attempt's
  # chats and messages are refused, not acknowledged: the connector carries
  # them over to the next attempt.)
  OBSOLETE = %i[stale_generation stale_qr expired_qr connection_not_accepting stale_attempt
                stale_phone_code expired_phone_code].freeze

  # Connector status → ServiceConnection status. A phone-side logout needs the
  # owner to pair again, which the house already calls reauthorizing.
  STATUS_CHANGES = {
    "connected" => { from: %w[pairing connected], to: "connected" },
    "logged_out" => { from: %w[pairing connected], to: "reauthorizing" }
  }.freeze

  class Refused < StandardError

    attr_reader :code, :status

    def initialize(code, status)
      @code = code
      @status = status
      super(code.to_s)
    end

  end

  class SequenceGap < Refused

    attr_reader :committed_seq

    def initialize(committed_seq)
      @committed_seq = committed_seq
      super(:sequence_gap, :conflict)
    end

  end

  module_function

  # Returns nil for an unsequenced event. For a sequenced one, returns
  # { committed_seq:, skipped: } where skipped names why an obsolete
  # lifecycle event was acknowledged without being applied.
  def receive!(connection, event, nonce:, now: Time.current)
    raise Refused.new(:bad_event, :unprocessable_entity) unless event.is_a?(Hash)

    seq = sequence(event)
    connection.with_lock do
      # Sequenced events are applied in order, exactly once: one already
      # committed is acknowledged again without being reapplied, and one
      # past a gap is refused so the connector resends from the gap.
      if seq
        return { committed_seq: connection.comms_event_seq } if seq <= connection.comms_event_seq
        raise SequenceGap.new(connection.comms_event_seq) if seq > connection.comms_event_seq + 1
      end

      begin
        apply!(connection, event, nonce:, now:)
      rescue Refused => e
        raise unless seq && LOGIN_EVENTS.include?(event["type"]) && OBSOLETE.include?(e.code)

        consume_nonce!(connection, nonce, now)
        record_sequence!(connection, seq)
        return { committed_seq: seq, skipped: e.code.to_s }
      end
      record_sequence!(connection, seq) if seq
    end
    seq ? { committed_seq: connection.comms_event_seq } : nil
  end

  def apply!(connection, event, nonce:, now:)
    require_attempt!(connection, event) if connection.provider == "whatsapp"
    case event["type"]
    when "chat.upsert"
      require_status!(connection, %w[connected])
      chats = batch!(event["chats"])
      consume_nonce!(connection, nonce, now)
      chats.each { |chat| upsert_chat!(connection, chat) }
    when "message.upsert"
      require_status!(connection, %w[connected])
      messages = batch!(event["messages"])
      consume_nonce!(connection, nonce, now)
      messages.each { |message| upsert_message!(connection, message) }
    when "message.edit"
      require_status!(connection, %w[connected])
      edits = batch!(event["messages"])
      consume_nonce!(connection, nonce, now)
      edits.each { |edit| apply_edit!(connection, edit) }
    when "message.delete"
      require_status!(connection, %w[connected])
      deletions = batch!(event["deletions"])
      unresolved = event["unresolved"].to_i
      raise Refused.new(:bad_batch, :unprocessable_entity) if unresolved.negative?
      consume_nonce!(connection, nonce, now)
      deletions.each { |deletion| apply_deletion!(connection, deletion, now) }
      record_unresolved_deletions!(connection, unresolved) if unresolved.positive?
    when "sync.checkpoint"
      require_status!(connection, %w[connected])
      chats = batch!(event["chats"])
      consume_nonce!(connection, nonce, now)
      apply_checkpoints!(connection, chats)
    when "status.changed"
      change = STATUS_CHANGES[event["status"]] || raise(Refused.new(:unknown_status, :unprocessable_entity))
      require_status!(connection, change.fetch(:from))
      # Every Telegram status change (finishing a sign-in, a refresh of the
      # identity once connected, a Telegram-side logout) must name the
      # attempt it belongs to, so nothing from an older attempt can change
      # who this connection is. WhatsApp's pairing has no generations.
      if event.key?("generation") || connection.provider == "telegram"
        require_generation!(connection, event)
      end
      consume_nonce!(connection, nonce, now)
      attributes = { status: change.fetch(:to), **ServiceConnection::PAIRING_CODES_CLEARED }
      attributes[:connector_state] = connection.connector_state.to_h.except("login", "phone_pairing")
      attributes.merge!(identity_attributes(event["identity"])) if change.fetch(:to) == "connected" && event["identity"].is_a?(Hash)
      connection.update!(attributes)
    when "pairing.qr", "login.qr"
      require_status!(connection, %w[pairing])
      if event["type"] == "login.qr" || event.key?("generation") || connection.provider == "telegram"
        require_generation!(connection, event)
      end
      code, expires_at, issued_at = event["code"].to_s, time(event["expires_at"]), time(event["issued_at"])
      raise Refused.new(:bad_qr, :unprocessable_entity) if code.blank? || expires_at.nil? || issued_at.nil?
      raise Refused.new(:expired_qr, :unprocessable_entity) unless expires_at > now
      raise Refused.new(:bad_qr, :unprocessable_entity) unless expires_at <= now + MAX_QR_LIFETIME
      # The owner chose the phone number for this attempt: a QR still in
      # flight from before is out of date.
      raise Refused.new(:stale_qr, :conflict) if connection.login_state["step"] == "code"
      # A fresh nonce does not make events ordered: an older code arriving
      # after its replacement must not overwrite it.
      if connection.pairing_qr_issued_at && issued_at <= connection.pairing_qr_issued_at
        raise Refused.new(:stale_qr, :conflict)
      end
      consume_nonce!(connection, nonce, now)
      connection.update!(pairing_qr: code, pairing_qr_expires_at: expires_at, pairing_qr_issued_at: issued_at)
    when "pairing.phone_code"
      # WhatsApp only (the attempt was checked above). Shaped like a QR,
      # with the QR's ordering and expiry rules, and only for an attempt in
      # which the owner asked for a code.
      raise Refused.new(:unknown_event, :unprocessable_entity) unless connection.provider == "whatsapp"
      require_status!(connection, %w[pairing])
      code, expires_at, issued_at = event["code"].to_s, time(event["expires_at"]), time(event["issued_at"])
      raise Refused.new(:bad_phone_code, :unprocessable_entity) unless code.match?(PHONE_CODE) && expires_at && issued_at
      raise Refused.new(:expired_phone_code, :unprocessable_entity) unless expires_at > now
      raise Refused.new(:bad_phone_code, :unprocessable_entity) unless expires_at <= now + MAX_QR_LIFETIME
      raise Refused.new(:stale_phone_code, :conflict) if connection.phone_pairing_state["step"].nil?
      # Only the latest request's code: a code for a number the owner has
      # since replaced (or retried) is out of date, even if it was issued
      # later (the connector may answer requests out of order).
      raise Refused.new(:stale_phone_code, :conflict) unless current_phone_request?(connection, event)
      if connection.pairing_phone_code_issued_at && issued_at <= connection.pairing_phone_code_issued_at
        raise Refused.new(:stale_phone_code, :conflict)
      end
      consume_nonce!(connection, nonce, now)
      connection.update!(
        pairing_phone_code: code.delete("-"), pairing_phone_code_issued_at: issued_at, pairing_phone_code_expires_at: expires_at,
        connector_state: connection.connector_state.to_h.merge(
          "phone_pairing" => { "step" => "code", "request" => connection.phone_pairing_state["request"], "at" => now.utc.iso8601 }
        )
      )
    when "pairing.phone_code_failed"
      raise Refused.new(:unknown_event, :unprocessable_entity) unless connection.provider == "whatsapp"
      require_status!(connection, %w[pairing])
      reason = event["reason"].to_s
      raise Refused.new(:unknown_phone_code_failure, :unprocessable_entity) unless PHONE_CODE_FAILURES.include?(reason)
      raise Refused.new(:stale_phone_code, :conflict) if connection.phone_pairing_state["step"].nil? && connection.phone_pairing_state["error"].nil?
      # Only the latest request's failure: an old request's must not clear
      # the code a newer one got.
      raise Refused.new(:stale_phone_code, :conflict) unless current_phone_request?(connection, event)
      consume_nonce!(connection, nonce, now)
      connection.update!(
        pairing_phone_code: nil, pairing_phone_code_issued_at: nil, pairing_phone_code_expires_at: nil,
        connector_state: connection.connector_state.to_h.merge(
          "phone_pairing" => { "error" => reason, "request" => connection.phone_pairing_state["request"], "at" => now.utc.iso8601 }
        )
      )
    when "login.code_sent"
      # The phone-number sign-in: Telegram sent a code. Never the number
      # itself; only where the code went.
      require_status!(connection, %w[pairing])
      require_generation!(connection, event)
      login = code_step(event) || raise(Refused.new(:bad_code_step, :unprocessable_entity))
      # Never over the password step, nor over an attempt that has ended.
      if connection.login_state["step"] == "password" || connection.login_state["error"].present?
        raise Refused.new(:connection_not_accepting, :conflict)
      end
      consume_nonce!(connection, nonce, now)
      connection.update!(
        connector_state: connection.connector_state.to_h.merge("login" => login),
        pairing_qr: nil, pairing_qr_expires_at: nil, pairing_qr_issued_at: nil
      )
    when "login.password_required"
      require_status!(connection, %w[pairing])
      require_generation!(connection, event)
      consume_nonce!(connection, nonce, now)
      login = { "step" => "password", "hint" => event["hint"].to_s.first(200).presence }.compact
      connection.update!(
        connector_state: connection.connector_state.to_h.merge("login" => login),
        pairing_qr: nil, pairing_qr_expires_at: nil, pairing_qr_issued_at: nil
      )
    when "login.failed"
      require_status!(connection, %w[pairing])
      require_generation!(connection, event)
      code = event["code"].to_s
      raise Refused.new(:unknown_failure, :unprocessable_entity) unless LOGIN_FAILURES.include?(code)
      consume_nonce!(connection, nonce, now)
      login = connection.login_state.slice("step", "hint")
      login.delete("step") unless code == "password_invalid"
      login["error"] = code
      login["retry_after"] = event["retry_after"].to_i if code == "flood_wait" && event["retry_after"].to_i.positive?
      login["at"] = now.utc.iso8601
      attributes = { connector_state: connection.connector_state.to_h.merge("login" => login) }
      attributes.merge!(pairing_qr: nil, pairing_qr_expires_at: nil, pairing_qr_issued_at: nil) unless code == "password_invalid"
      connection.update!(attributes)
    when "connector.availability"
      state = event["state"].to_s
      raise Refused.new(:unknown_availability, :unprocessable_entity) unless ServiceConnection::CONNECTOR_AVAILABILITY.include?(state)
      consume_nonce!(connection, nonce, now)
      availability = { "state" => state, "reason" => event["reason"].to_s.first(200).presence,
                       "since" => time(event["since"])&.utc&.iso8601, "retry_after" => event["retry_after"]&.to_i }.compact
      connection.update!(connector_state: connection.connector_state.to_h.merge("availability" => availability))
    else
      raise Refused.new(:unknown_event, :unprocessable_entity)
    end
  end

  def sequence(event)
    return unless event.key?("seq")

    value = event["seq"]
    raise Refused.new(:bad_seq, :unprocessable_entity) unless value.is_a?(Integer) && value.positive?

    value
  end

  # The "code" login step from a connector's login.code_sent event or its
  # request_code reply: where the code went, and Telegram's length, next
  # delivery and resend timeout when given. nil if it names no known delivery.
  def code_step(data)
    delivery = data["delivery"].to_s
    return unless CODE_DELIVERIES.include?(delivery)

    step = { "step" => "code", "delivery" => delivery }
    length = data["length"]
    step["length"] = length if length.is_a?(Integer) && length.between?(1, 64)
    next_delivery = data["next_delivery"].to_s
    step["next_delivery"] = next_delivery if CODE_DELIVERIES.include?(next_delivery)
    timeout = data["timeout"]
    step["timeout"] = timeout if timeout.is_a?(Integer) && timeout.between?(1, 3600)
    step
  end

  def record_sequence!(connection, seq)
    connection.update_columns(comms_event_seq: seq)
  end

  # A phone code or failure names the phone request it answers; only the
  # connection's latest request is current.
  def current_phone_request?(connection, event)
    request = event["request_id"]
    request.is_a?(String) && request.present? && request == connection.phone_pairing_state["request"]
  end

  def require_status!(connection, allowed)
    raise Refused.new(:connection_not_accepting, :conflict) unless allowed.include?(connection.status)
  end

  def require_generation!(connection, event)
    raise Refused.new(:stale_generation, :conflict) unless event["generation"] == connection.login_generation
  end

  def require_attempt!(connection, event)
    raise Refused.new(:stale_attempt, :conflict) unless event["attempt"] == connection.pairing_attempt
  end

  def batch!(items)
    raise Refused.new(:bad_batch, :unprocessable_entity) unless items.is_a?(Array) && items.all?(Hash)
    raise Refused.new(:batch_too_large, :content_too_large) if items.size > MAX_BATCH

    items
  end

  def consume_nonce!(connection, nonce, now)
    connection.comms_request_nonces.where(created_at: ...(now - NONCE_RETENTION)).delete_all
    connection.comms_request_nonces.create!(nonce:, created_at: now)
  rescue ActiveRecord::RecordNotUnique
    raise CommsSignature::Invalid.new(:replayed_nonce)
  end

  def identity_attributes(identity)
    user_id = identity["user_id"].to_s.presence
    username = identity["username"].to_s.presence
    display = identity["display_name"].to_s.presence
    shown = [ display, (username && "@#{username}") ].compact.join(" ").presence
    { external_subject_id: user_id, external_identity: shown&.first(200) }.compact
  end

  def upsert_chat!(connection, attributes)
    attributes = attributes.slice(*CHAT_FIELDS)
    chat = connection.comms_chats.find_or_initialize_by(provider_chat_id: attributes["provider_chat_id"].to_s)
    chat.assign_attributes(
      name: attributes.key?("name") ? attributes["name"] : chat.name,
      kind: attributes.key?("kind") ? attributes["kind"] : chat.kind,
      last_activity_at: [ chat.last_activity_at, time(attributes["last_activity_at"]) ].compact.max
    )
    chat.sync_state = merged_sync_state(chat.sync_state, attributes["sync_state"]) if attributes.key?("sync_state")
    chat.save! if chat.changed?
    chat
  end

  # The connector's word on sync scope and coverage. synced_through only moves
  # forward; deletions_not_applied is a count the connector owns.
  def merged_sync_state(current, incoming)
    raise Refused.new(:bad_sync_state, :unprocessable_entity) unless incoming.is_a?(Hash)

    incoming = incoming.slice(*CommsChat::SYNC_FIELDS)
    if incoming.key?("reason") && incoming["reason"].present? && !CommsChat::UNSYNCED_REASONS.include?(incoming["reason"])
      raise Refused.new(:bad_sync_state, :unprocessable_entity)
    end
    merged = current.to_h.merge(incoming.except("synced_through"))
    merged["history_from"] = time(merged["history_from"])&.utc&.iso8601 if merged.key?("history_from")
    through = [ time(current.to_h["synced_through"]), time(incoming["synced_through"]) ].compact.max
    merged["synced_through"] = through.utc.iso8601 if through
    merged.compact
  end

  # One checkpoint event names every synced chat of a connection, up to
  # MAX_BATCH of them. The chats are read in one query and written together
  # (CommsChat.save_synced_through!), so an event that gives its chats one
  # time costs the same however many it names. A chat Rails does not have is
  # skipped. Each chat that moves is validated where it stands in the batch,
  # as saving it there used to: a stored chat that is no longer valid refuses
  # the whole event. Validating reads nothing, because the chats are loaded
  # through the connection and so already have it.
  def apply_checkpoints!(connection, checkpoints)
    ids = checkpoints.map { |checkpoint| checkpoint["provider_chat_id"].to_s }
    chats = connection.comms_chats.where(provider_chat_id: ids).index_by(&:provider_chat_id)

    checkpoints.zip(ids) do |checkpoint, id|
      chat = chats[id] || next
      through = time(checkpoint["synced_through"]) || raise(Refused.new(:bad_checkpoint, :unprocessable_entity))
      chat.validate! if chat.advance_synced_through(through)
    end
    CommsChat.save_synced_through!(chats.values)
  end

  def upsert_message!(connection, attributes)
    attributes = attributes.slice(*MESSAGE_FIELDS)
    sent_at = time(attributes["sent_at"]) || raise(Refused.new(:bad_message, :unprocessable_entity))
    chat = connection.comms_chats.find_or_create_by!(provider_chat_id: attributes["chat"].to_s)
    # The first delivery of a message wins its content; a later delivery of
    # the same id in the same chat (a retry, a backfill page) changes it only
    # if it carries a newer edit than the one stored. A tombstone stays a
    # tombstone. A placeholder (an edit or deletion that came first) gets its
    # sender and time from the original, and keeps its newer content.
    message = chat.comms_messages.find_or_initialize_by(provider_message_id: attributes["provider_message_id"].to_s)
    edited_at = time(attributes["edited_at"])
    if message.persisted?
      fill_placeholder!(message, attributes, sent_at) if message.placeholder?
      apply_content!(message, attributes, edited_at) unless message.deleted?
      return message
    end

    message.assign_attributes(
      service_connection: connection,
      sender_id: attributes["sender_id"],
      sender_name: attributes["sender_name"],
      sent_at: sent_at,
      body: attributes["body"],
      media_kind: attributes["media_kind"],
      caption: attributes["caption"],
      edited_at: edited_at,
      edit_version: edited_at && version_of(edited_at)
    )
    message.save!
    chat.update!(last_activity_at: sent_at) if chat.last_activity_at.nil? || sent_at > chat.last_activity_at
    message
  end

  # An edit replaces the content of a message we hold, unless it is deleted
  # or a newer edit is already applied. An edit for a message we don't hold
  # yet leaves a placeholder with the edited content, so the original's
  # later (older) delivery cannot put the superseded text back.
  def apply_edit!(connection, attributes)
    attributes = attributes.slice(*EDIT_FIELDS)
    edited_at = time(attributes["edited_at"]) || raise(Refused.new(:bad_edit, :unprocessable_entity))
    chat = connection.comms_chats.find_or_create_by!(provider_chat_id: attributes["chat"].to_s)
    message = chat.comms_messages.find_or_initialize_by(provider_message_id: attributes["provider_message_id"].to_s)
    if message.new_record?
      message.update!(service_connection: connection, sent_at: edited_at, placeholder: true,
                      body: attributes["body"], caption: attributes["caption"],
                      edited_at:, edit_version: version_of(edited_at))
      return
    end
    return if message.deleted?

    apply_content!(message, attributes, edited_at)
  end

  def apply_content!(message, attributes, edited_at)
    return unless edited_at

    version = version_of(edited_at)
    return if message.edit_version && message.edit_version >= version

    message.update!(body: attributes["body"], caption: attributes["caption"], edited_at:, edit_version: version)
  end

  def fill_placeholder!(message, attributes, sent_at)
    message.update!(
      placeholder: false, sent_at: sent_at,
      sender_id: attributes["sender_id"], sender_name: attributes["sender_name"],
      media_kind: attributes["media_kind"]
    )
  end

  def version_of(time)
    (time.to_r * 1_000_000).to_i
  end

  # Deletions name their chat (the connector resolves Telegram's peerless
  # deletes from its own durable map, or counts them as unresolved). A
  # deletion for a message we don't hold yet leaves a tombstone, so a backfill
  # or a late delivery can never bring it back.
  def apply_deletion!(connection, deletion, now)
    ids = deletion["provider_message_ids"]
    raise Refused.new(:bad_deletion, :unprocessable_entity) unless ids.is_a?(Array) && ids.size <= MAX_BATCH
    deleted_at = time(deletion["deleted_at"]) || now

    chat = connection.comms_chats.find_or_create_by!(provider_chat_id: deletion["chat"].to_s)
    ids.map(&:to_s).uniq.each do |id|
      message = chat.comms_messages.find_or_initialize_by(provider_message_id: id)
      if message.persisted?
        message.tombstone!(at: deleted_at)
      else
        message.update!(service_connection: connection, sent_at: deleted_at, deleted_at:, placeholder: true)
      end
    end
  end

  def record_unresolved_deletions!(connection, count)
    state = connection.connector_state.to_h
    connection.update!(connector_state: state.merge("deletions_not_applied" => state["deletions_not_applied"].to_i + count))
  end

  def time(value)
    return value if value.is_a?(Time)

    Time.iso8601(value.to_s)
  rescue ArgumentError
    nil
  end

end
