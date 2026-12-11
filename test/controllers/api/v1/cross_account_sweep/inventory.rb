# The three lists in Api::V1::CrossAccountSweepTest that are not swept cases.
# Keys are "VERB /router/path/template", exactly as the router prints them.
module ApiV1CrossAccountSweep

  # Answer alike for every account, on purpose. One reason each. A route
  # arrives here from NOT_SWEPT only as a product decision.
  SHARED = {
    "GET /api/v1/about_house" => "what this release offers; holds nothing about any account (#566)",
  }.freeze

  # API-key routes not swept yet. Compared by name, not count: sweeping one
  # removes it here, and a new route must be added here or swept.
  NOT_SWEPT = [
    "GET /api/v1/admin/accounts",
    "GET /api/v1/admin/summary",
    "GET /api/v1/admin/users",
    "GET /api/v1/agent/github_import_approval",
    "DELETE /api/v1/announcements/:id",
    "GET /api/v1/attention",
    "POST /api/v1/cable_ticket",
    "GET /api/v1/commitments",
    "POST /api/v1/commitments",
    "PATCH /api/v1/commitments/:id",
    "PUT /api/v1/commitments/:id",
    "GET /api/v1/field/songs/lookup",
    "POST /api/v1/field/swarm_search",
    "GET /api/v1/guest_memberships",
    "POST /api/v1/house_inference/chat/completions",
    "GET /api/v1/house_inference/models",
    "GET /api/v1/invitations",
    "POST /api/v1/invitations/:id/accept",
    "GET /api/v1/plan_offer",
    "PATCH /api/v1/plan_offer",
    "PUT /api/v1/plan_offer",
    "GET /api/v1/reflexes",
    "POST /api/v1/reflexes",
    "DELETE /api/v1/reflexes/:id",
    "GET /api/v1/reflexes/:reflex_id/judgments",
    "GET /api/v1/reply_attention",
    "GET /api/v1/repositories",
    "POST /api/v1/repositories",
    "DELETE /api/v1/repositories/:id",
    "POST /api/v1/rhythms",
    "DELETE /api/v1/rooms/:id",
    "PATCH /api/v1/rooms/:id",
    "PUT /api/v1/rooms/:id",
    "PATCH /api/v1/rooms/model_default",
    "POST /api/v1/safeguard_detections/:safeguard_detection_id/reclaim",
    "DELETE /api/v1/session",
    "GET /api/v1/session",
    "GET /api/v1/subscription_usage",
    "POST /api/v1/telegram_conversations/:conversation_id/quiet_reason",
    "GET /api/v1/telegram_conversations/:id",
    "POST /api/v1/telegram_messages",
    "GET /api/v1/telegram_subscribers",
    "PATCH /api/v1/visual_tags/:id",
    "PUT /api/v1/visual_tags/:id",
    "GET /api/v1/watches",
    "POST /api/v1/watches",
    "PATCH /api/v1/whiteboards/:whiteboard_id/tags",
    "PUT /api/v1/whiteboards/:whiteboard_id/tags",
    "POST /api/v1/x_reads",
    "POST /api/v1/youtube_reads",
  ].freeze

  # Routes that never take an API key. Each names the credential it does
  # take; the test probes it with a bogus one. A public route says why.
  OTHER_AUTH = {
    "POST /api/v1/companion/enroll" => "one-use companion enrollment token in the body",
    "POST /api/v1/companion/phone/enroll" => "one-use phone enrollment grant plus installation secret",
    "POST /api/v1/companion/phone/photo_requests/:id/ack" => "companion device bearer (authenticate_phone!)",
    "POST /api/v1/companion/phone/photo_requests/:id/decline" => "companion device bearer (authenticate_phone!)",
    "POST /api/v1/companion/phone/photo_requests/:id/photo" => "companion device bearer (authenticate_phone!)",
    "GET /api/v1/companion/phone/location" => "companion device bearer (authenticate_phone!)",
    "POST /api/v1/companion/phone/location" => "companion device bearer (authenticate_phone!)",
    "DELETE /api/v1/companion/phone/location" => "companion device bearer (authenticate_phone!)",
    "POST /api/v1/companion/pairings/:id/claim" => "pairing poll secret",
    "POST /api/v1/companion/pairings" => { public: "a new device opens a pairing; the code is confirmed by a signed-in person" },
    "POST /api/v1/companion/session" => "companion device credential",
    "POST /api/v1/companion/ticket" => "companion device credential",
    "POST /api/v1/companion/revoke" => "companion device credential",
    "POST /api/v1/companion/pocket/submissions" => "companion device bearer",
    "GET /api/v1/companion/pocket/replies/:message_id/audio" => "companion device bearer",
    "POST /api/v1/companion/operations/:id/result" => "companion device bearer",
    "GET /api/v1/companion/operations/:id/input" => "companion device bearer",
    "GET|HEAD|POST|DELETE /api/v1/host_runner/backup(/*path)" => "Ed25519-signed runner request",
    "POST /api/v1/host_runner/enrollment" => "one-time runner enrollment token plus an Ed25519 signature from the key it pins",
    "POST /api/v1/host_runner/heartbeat" => "Ed25519-signed runner request",
    "GET /api/v1/host_runner/images/:id" => "Ed25519-signed runner request",
    "GET /api/v1/host_runner/seeds/:id" => "Ed25519-signed runner request",
    "GET /api/v1/host_runner/runner_bundles/:id" => "Ed25519-signed runner request",
    "GET /api/v1/host_runner/birth_bundles/:id" => "runner enrollment one-time token as bearer",
    "POST /api/v1/host_runner/commands/next" => "Ed25519-signed runner request",
    "POST /api/v1/host_runner/commands/:id/result" => "Ed25519-signed runner request",
    "POST /api/v1/streams/:stream_key/samples" => "device stream credential bearer",
    "POST /api/v1/runtime_runs/:run_id/events" => "per-run activity token bearer",
    "GET /api/v1/visit/invitations/:token" => "visitor invitation token in the path",
    "POST /api/v1/visit/invitations/:token/accept" => "visitor invitation token in the path",
    "GET /api/v1/visit" => "visit token (authenticate_visit!)",
    "DELETE /api/v1/visit" => "visit token (authenticate_visit!)",
    "GET /api/v1/visit/wakes" => "visit token (authenticate_visit!)",
    "POST /api/v1/visit/wakes/:id/complete" => "visit token (authenticate_visit!)",
    "GET /api/v1/visit/conversations/:id" => "visit token (authenticate_visit!)",
    "POST /api/v1/visit/conversations/:conversation_id/messages" => "visit token (authenticate_visit!)",
    "GET /api/v1/visit/conversations/:conversation_id/attachments/:id" => "visit token (authenticate_visit!)",
    "POST /api/v1/visit/conversations/:conversation_id/quiet_reason" => "visit token (authenticate_visit!)",
    "POST /api/v1/key_requests" => { public: "anyone may ask for a key; a person approves it in the browser" },
    "GET /api/v1/key_requests/:id" => "request token in the path",
    "POST /api/v1/agents/:uuid/announce" => "trigger token (authenticate_with_trigger_token)",
  }.freeze

  # OTHER_AUTH routes whose credential is the token in the path or body, so a
  # bogus one may answer 404. Every other OTHER_AUTH route must answer 401/403.
  TOKEN_CREDENTIAL_ROUTES = [
    "GET /api/v1/visit/invitations/:token",
    "POST /api/v1/visit/invitations/:token/accept",
    "GET /api/v1/key_requests/:id",
    "POST /api/v1/agents/:uuid/announce",
    "POST /api/v1/companion/pairings/:id/claim",
  ].freeze

end
