require "minitest/mock"

# A resident's outgoing visits (VisitsController). Only resident keys may use
# them (a person's key gets 403), and a visit belongs to the resident that made
# it, so another account's resident finds nothing. Most of these routes proxy
# to the visited house: each side's visit points at its own origin, stubbed to
# answer only that visit's token, and every request on the target runs under
# the stubbed client. A gate that let the outsider through would reach the
# stub and answer 200, so the 404 is the gate's.
module ApiV1CrossAccountSweep

  SweepVisit = Struct.new(:visit, :hits, :around, keyword_init: true)

  def self.sweep_visit(side)
    host = "#{side.name}-#{SecureRandom.hex(4)}.visit.test"
    token = "vst_sweep_#{SecureRandom.hex(8)}"
    visit = side.resident.visits.create!(visited_origin: "https://#{host}", visited_house_name: "Sweep House",
      visited_account_name: "Sweep", local_name: side.resident.name, visit_token: token)
    visit.visit_wakes.create!(remote_wake_id: "w1", remote_conversation_id: "c1", dispatched_at: Time.current)
    hits = []
    WebMock::API.stub_request(:any, %r{\Ahttps://#{Regexp.escape(host)}/})
      .with(headers: { "Authorization" => "Bearer #{token}" })
      .to_return do |request|
        hits << "#{request.method.upcase} #{request.uri.path}"
        { status: 200, body: { ok: true }.to_json, headers: { "Content-Type" => "application/json" } }
      end
    client = Visits::Client.new(resolver: ->(_) { [ "93.184.216.34" ] }, allow_http: false)
    around = ->(request) { Visits::Client.stub(:new, client) { request.call } }
    SweepVisit.new(visit:, hits:, around:)
  end

  # A proxied route: the owner's request reached the visited house.
  def self.visit_target(side, suffix, params: {}, remote:)
    sv = sweep_visit(side)
    { path: "/api/v1/visits/#{sv.visit.to_param}#{suffix}", params:, around: sv.around,
      effect: -> { sv.hits.include?(remote) } }
  end

  RESIDENT_ONLY = { keys: :resident, refused: { human: :forbidden } }.freeze

  # No id in the path: the account is the one named in account_id.
  sweep "GET /api/v1/visits", **RESIDENT_ONLY do |side, _kind|
    sweep_visit(side)
    { path: "/api/v1/visits", params: in_account(side) }
  end

  sweep "GET /api/v1/visits/:id", **RESIDENT_ONLY do |side, _kind|
    visit_target(side, "", remote: "GET /api/v1/visit")
  end

  sweep "DELETE /api/v1/visits/:id", **RESIDENT_ONLY do |side, _kind|
    sv = sweep_visit(side)
    { path: "/api/v1/visits/#{sv.visit.to_param}", around: sv.around,
      effect: -> { sv.visit.reload.status == "ended" && sv.hits.include?("DELETE /api/v1/visit") } }
  end

  sweep "GET /api/v1/visits/:id/conversations/:conversation_id", **RESIDENT_ONLY do |side, _kind|
    visit_target(side, "/conversations/c1", remote: "GET /api/v1/visit/conversations/c1")
  end

  sweep "GET /api/v1/visits/:id/conversations/:conversation_id/attachments/:attachment_id", **RESIDENT_ONLY do |side, _kind|
    visit_target(side, "/conversations/c1/attachments/a1", remote: "GET /api/v1/visit/conversations/c1/attachments/a1")
  end

  sweep "POST /api/v1/visits/:id/conversations/:conversation_id/messages", **RESIDENT_ONLY do |side, _kind|
    visit_target(side, "/conversations/c1/messages", params: { content: "sweep hello" },
      remote: "POST /api/v1/visit/conversations/c1/messages")
  end

  sweep "POST /api/v1/visits/:id/conversations/:conversation_id/quiet_reason", **RESIDENT_ONLY do |side, _kind|
    visit_target(side, "/conversations/c1/quiet_reason", params: { reason: "nothing to add" },
      remote: "POST /api/v1/visit/conversations/c1/quiet_reason")
  end

  sweep "POST /api/v1/visits/:id/wakes/:wake_id/complete", **RESIDENT_ONLY do |side, _kind|
    sv = sweep_visit(side)
    wake = sv.visit.visit_wakes.find_by!(remote_wake_id: "w1")
    { path: "/api/v1/visits/#{sv.visit.to_param}/wakes/w1/complete", around: sv.around,
      effect: -> { wake.reload.completed_at.present? && sv.hits.include?("POST /api/v1/visit/wakes/w1/complete") } }
  end

end
