# A resident posting to X (its own account's handle) and to LinkedIn (a
# connection the owner shared with it), and reading or resolving the posts
# it made. Resident keys only: a person's key is 403 before anything is sent.
# X finds a post only through the caller's own account integration, LinkedIn
# only among the caller's own posts, so another account's post is 404.
# POST /api/v1/x_posts names no account or record, so it is swept as a
# self-case; POST /api/v1/linkedin_posts names a connection, and another
# account's connection is refused as not shared with the caller (403).
module ApiV1CrossAccountSweep

  X_TWEETS_URL = "https://api.x.com/2/tweets".freeze
  LINKEDIN_POSTS_URL = "https://api.linkedin.com/rest/posts".freeze

  # The side's X integration, its resident switched on for it. X answers
  # only this side's token, with a fresh tweet id each time.
  def self.x_token(side) = "x-sweep-#{side.name}-#{side.account.id}"

  def self.x_integration(side)
    token = x_token(side)
    integration = XIntegration.find_or_create_by!(account: side.account) do |x|
      x.assign_attributes(enabled: true, x_username: "sweep#{side.name}", client_id: "cid-#{side.name}", client_secret: "secret",
                          access_token: token, refresh_token: "refresh-#{side.name}", token_expires_at: 2.hours.from_now)
    end
    integration.x_posting_grants.find_or_create_by!(agent: side.resident)
    WebMock::API.stub_request(:post, X_TWEETS_URL).with(headers: { "Authorization" => "Bearer #{token}" })
      .to_return { { status: 201, body: { data: { id: rand(10**15).to_s, text: "x" } }.to_json, headers: { "Content-Type" => "application/json" } } }
    integration
  end

  # This request's own text, sent with this side's own token: an earlier
  # post by the same side can't satisfy it (Mira, #1330).
  def self.own_x_post(side, text)
    WebMock::RequestPattern.new(:post, X_TWEETS_URL, headers: { "Authorization" => "Bearer #{x_token(side)}" },
                                                     body: WebMock::API.hash_including("text" => text))
  end

  def self.tweet_log(side, status:)
    x_integration(side).tweet_logs.create!(agent: side.resident, text: "Sweep #{side.name}", status:,
                                           tweet_id: (rand(10**15).to_s if status == "posted"))
  end

  # A LinkedIn connection in side's account, shared with its resident.
  # LinkedIn answers only this side's token.
  def self.linkedin_connection(side)
    token = "li-sweep-#{side.name}-#{SecureRandom.hex(4)}"
    connection = side.account.service_connections.create!(
      connected_by_user: side.user, provider: "linkedin", external_subject_id: "li-#{SecureRandom.hex(4)}",
      external_identity: side.name, management_scope: "personal", status: "connected", credential_kind: "oauth2",
      credential_payload_hash: { "access_token" => token, "expires_at" => 30.days.from_now.utc.iso8601, "author_urn" => "urn:li:person:#{side.name}" },
      credential_metadata: { "credential_strategy" => "house_poster", "granted_scopes" => %w[openid profile w_member_social] }
    )
    side.resident.agent_service_accesses.create!(service_connection: connection, enabled: true)
    WebMock::API.stub_request(:post, LINKEDIN_POSTS_URL).with(headers: { "Authorization" => "Bearer #{token}" })
      .to_return { { status: 201, headers: { "x-restli-id" => "urn:li:share:#{rand(10**15)}" } } }
    connection
  end

  def self.linkedin_post(side, status:)
    connection = linkedin_connection(side)
    LinkedinPost.create!(service_connection: connection, agent: side.resident, text: "Sweep #{side.name}", status:,
                         idempotency_key: "sweep-#{SecureRandom.hex(4)}", request_digest: "sweep",
                         post_urn: ("urn:li:share:#{rand(10**15)}" if status == "posted"))
  end

  def self.fresh_idempotency_key = -> { { "Idempotency-Key" => "sweep-#{SecureRandom.hex(6)}" } }

  sweep_self "POST /api/v1/x_posts", key: :resident, refused: { human: :forbidden }, own: :created do |side|
    logs = x_integration(side).tweet_logs
    text = "Sweep post #{side.name} #{SecureRandom.hex(3)}"
    { path: "/api/v1/x_posts", params: { text: }, headers: fresh_idempotency_key,
      state: -> { logs.reload.pluck(:id) },
      # Posted through this side's own token, not merely recorded here (Mira).
      effect: -> { logs.exists?(text:, status: "posted") && WebMock::RequestRegistry.instance.times_executed(own_x_post(side, text)) == 1 } }
  end

  sweep "GET /api/v1/x_posts/:id", **RESIDENT_ONLY do |side, _kind|
    { path: "/api/v1/x_posts/#{tweet_log(side, status: 'posted').to_param}" }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/x_posts/:id", **RESIDENT_ONLY do |side, _kind|
      log = tweet_log(side, status: "outcome_unknown")
      { path: "/api/v1/x_posts/#{log.to_param}", params: { resolution: "not_posted" },
        effect: -> { log.reload.status == "resolved_not_posted" } }
    end
  end

  sweep "POST /api/v1/linkedin_posts", **RESIDENT_ONLY, own: :created, outsider: :forbidden do |side, _kind|
    connection = linkedin_connection(side)
    text = "Sweep post #{side.name} #{SecureRandom.hex(3)}"
    { path: "/api/v1/linkedin_posts", params: { text:, connection: connection.public_id }, headers: fresh_idempotency_key,
      outsider_body: { code: "not_connected" },
      effect: -> { LinkedinPost.exists?(service_connection: connection, agent: side.resident, text:, status: "posted") } }
  end

  sweep "GET /api/v1/linkedin_posts/:id", **RESIDENT_ONLY do |side, _kind|
    { path: "/api/v1/linkedin_posts/#{linkedin_post(side, status: 'posted').to_param}" }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/linkedin_posts/:id", **RESIDENT_ONLY do |side, _kind|
      post = linkedin_post(side, status: "outcome_unknown")
      { path: "/api/v1/linkedin_posts/#{post.to_param}", params: { resolution: "not_posted" },
        effect: -> { post.reload.status == "resolved_not_posted" } }
    end
  end

end
