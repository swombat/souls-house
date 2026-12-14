# Routes with no id in the path, outside the Field: lists, creates and
# account-wide settings. The account is the one account_id names, so another
# account's key naming the owner's account must get 404 (ApiHomeAccountOnly,
# or requested_account, which admits only the key's home and, for a resident,
# houses where it is seated as a guest), never a quiet answer about its own.
module ApiV1CrossAccountSweep

  def self.idless_read(route, **options, &extra)
    sweep "GET #{route}", **options do |side, kind|
      residents_on!
      { path: route, params: in_account(side, extra ? extra.call(side, kind) : {}) }
    end
  end

  idless_read "/api/v1/account_practices"
  idless_read "/api/v1/whiteboards"
  idless_read "/api/v1/rooms"
  idless_read "/api/v1/rhythms"
  idless_read "/api/v1/transcription_glossary"
  idless_read "/api/v1/visual_tags"
  idless_read "/api/v1/who"
  idless_read "/api/v1/agents"
  idless_read "/api/v1/conversations"
  idless_read("/api/v1/conversations/search") { |_side, _kind| { query: "sweep" } }
  idless_read("/api/v1/rhythms/preview") do |_side, _kind|
    { rhythm: { title: "Sweep", opening: "Sweep", cadence: "daily", time_of_day: "09:00", timezone: "UTC" } }
  end
  # Announcements are for resident keys; people use /api/v1/account/notices.
  idless_read "/api/v1/announcements", keys: :resident, refused: { human: :forbidden }

  sweep "POST /api/v1/account_practices", own: :created do |side, kind|
    residents_on!
    text = "Swept practice #{kind}"
    { path: "/api/v1/account_practices", params: in_account(side, text:),
      effect: -> { side.account.account_practices.exists?(text:) } }
  end

  sweep "POST /api/v1/whiteboards", own: :created do |side, kind|
    name = "Swept board #{kind}"
    { path: "/api/v1/whiteboards", params: in_account(side, name:, content: "Notes"),
      effect: -> { side.account.whiteboards.active.exists?(name:) } }
  end

  sweep "POST /api/v1/rooms", own: :created do |side, kind|
    residents_on!
    name = "Swept room #{kind}"
    { path: "/api/v1/rooms", params: in_account(side, name:),
      effect: -> { side.account.rooms.exists?(name:) } }
  end

  sweep "PATCH /api/v1/rooms/main" do |side, kind|
    residents_on!
    name = "Swept main #{kind}"
    { path: "/api/v1/rooms/main", params: in_account(side, name:),
      effect: -> { side.account.reload.main_room_name == name } }
  end

  sweep "PATCH /api/v1/rooms/resident_room" do |side, _kind|
    residents_on!
    room = side.account.rooms.create!(name: "Swept resident room")
    { path: "/api/v1/rooms/resident_room", params: in_account(side, room_id: room.to_param),
      effect: -> { side.account.reload.resident_room == room } }
  end

  sweep "POST /api/v1/announcements", keys: :resident, own: :created, refused: { human: :forbidden } do |side, _kind|
    residents_on!
    body = "Swept announcement"
    { path: "/api/v1/announcements", params: in_account(side, body:),
      effect: -> { Notice.where(account: side.account, body:).exists? } }
  end

  def self.glossary_term!(side, term)
    TranscriptionGlossary.new(side.account).add!(term, by: side.user, pinned: false)
  end

  sweep "POST /api/v1/transcription_glossary", own: :created do |side, kind|
    term = "Sweepword#{kind}"
    { path: "/api/v1/transcription_glossary", params: in_account(side, term:),
      effect: -> { TranscriptionGlossaryTerm.where(account: side.account, term:, suppressed_at: nil).exists? } }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/transcription_glossary" do |side, kind|
      term = "Pinword#{verb}#{kind}"
      record = glossary_term!(side, term)
      { path: "/api/v1/transcription_glossary", params: in_account(side, term:, pinned: true),
        effect: -> { record.reload.pinned } }
    end
  end

  sweep "DELETE /api/v1/transcription_glossary" do |side, kind|
    term = "Dropword#{kind}"
    record = glossary_term!(side, term)
    { path: "/api/v1/transcription_glossary", params: in_account(side, term:),
      effect: -> { record.reload.suppressed_at.present? } }
  end

end
