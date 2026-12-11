# Repositories connected for watches, and the watch list and arm
# (Api::V1::RepositoriesController, Api::V1::WatchesController). Both take the
# account from the key, never from a named account_id: the two lists answer
# another account's key with exactly its own fixture, and create/delete find the
# named connection, repository or chat only in the caller's own scope, so
# another account's ids are 404 before GitHub is asked anything. GitHub is a
# fake client that records which connection each call went through.
module ApiV1CrossAccountSweep

  class SweepGithub

    def initialize(connection, calls)
      @connection = connection
      @calls = calls
    end

    def repository(full_name)
      record(:repository, full_name)
      { "id" => 99, "full_name" => full_name, "private" => true }
    end

    def create_hook(full_name, url:, secret:)
      record(:create_hook, full_name)
      { "id" => 4242 }
    end

    def delete_hook(full_name, hook_id)
      record(:delete_hook, full_name, hook_id)
    end

    private

    def record(*call)
      @calls << [ call.first, @connection.id, *call.drop(1) ]
    end

  end

  # A connected GitHub connection on the side, granted to its resident, so
  # both of the side's keys may see and use it.
  def self.sweep_granted_github(side)
    tag = SecureRandom.hex(4)
    connection = side.account.service_connections.create!(
      connected_by_user: side.user, provider: "github", external_subject_id: "sweep-repo-#{tag}", external_identity: "sweep",
      label: "sweep", management_scope: "personal", status: "connected", credential_kind: "token",
      credential_fingerprint: "sweep-repo-#{tag}", credential_payload_hash: { "token" => "github_pat_sweep" },
      credential_metadata: { "credential_strategy" => "static" }
    )
    side.resident.agent_service_accesses.create!(service_connection: connection, enabled: true)
    connection
  end

  def self.sweep_repository(side, connection, kind, hook_id: nil)
    tag = SecureRandom.hex(4)
    side.account.watched_repositories.create!(
      service_connection: connection, owner: "sweep", name: "site-#{tag}", full_name: "sweep/site-#{tag}",
      hook_status: "installed", hook_id:, private_repository: true,
      created_by_user: (side.user if kind == :human), created_by_agent: (side.resident if kind == :resident)
    )
  end

  # The fake GitHub client around one request, with the house's public URL
  # set so a hook has somewhere to point.
  def self.sweep_github_around(calls)
    lambda do |request|
      previous = Rails.configuration.x.public_url
      Rails.configuration.x.public_url = "https://house.example.test"
      RepositoryWatches::GithubClient.stub(:new, ->(connection) { SweepGithub.new(connection, calls) }) { request.call }
    ensure
      Rails.configuration.x.public_url = previous
    end
  end

  # The outsider's list shows exactly the one fixture seeded in its own
  # account: its id, nothing else, so the owner's can't be there and an
  # empty or anonymous entry can't pass.
  ONLY_ITS_OWN = ->(list, outsiders_own) { list.is_a?(Array) && list.map { |item| item["id"] } == [ outsiders_own.fetch(:own_id) ] }

  sweep "GET /api/v1/repositories", outsider: :ok do |side, kind|
    repository = sweep_repository(side, sweep_granted_github(side), kind)
    { path: "/api/v1/repositories", params: in_account(side), own_id: repository.to_param, outsider_body: { repositories: ONLY_ITS_OWN } }
  end

  sweep "POST /api/v1/repositories", own: :created do |side, kind|
    connection = sweep_granted_github(side)
    full_name = "sweep/connected-#{kind}-#{SecureRandom.hex(3)}"
    calls = []
    { path: "/api/v1/repositories", params: in_account(side, full_name:, service_connection_id: connection.public_id),
      around: sweep_github_around(calls), outbound: -> { calls },
      effect: lambda {
        side.account.watched_repositories.live.exists?(full_name:, service_connection_id: connection.id) &&
          calls.map(&:first) == %i[repository create_hook] && calls.all? { |call| call[1] == connection.id }
      } }
  end

  sweep "DELETE /api/v1/repositories/:id", own: :no_content do |side, kind|
    connection = sweep_granted_github(side)
    repository = sweep_repository(side, connection, kind, hook_id: 4242)
    calls = []
    { path: "/api/v1/repositories/#{repository.to_param}", params: in_account(side),
      around: sweep_github_around(calls), outbound: -> { calls },
      effect: -> { repository.reload.removed? && calls == [ [ :delete_hook, connection.id, repository.full_name, 4242 ] ] } }
  end

  # A resident lists the watches it armed; a person the account's.
  sweep "GET /api/v1/watches", outsider: :ok do |side, _kind|
    watch = sweep_watch(side)
    { path: "/api/v1/watches", params: in_account(side), own_id: watch.to_param, outsider_body: { watches: ONLY_ITS_OWN } }
  end

  sweep "POST /api/v1/watches", own: :created do |side, kind|
    repository = sweep_repository(side, sweep_granted_github(side), kind)
    chat = seated_chat(side)
    { path: "/api/v1/watches",
      params: in_account(side, repository_id: repository.to_param, chat_id: chat.to_param, event: "workflow_run",
                               workflow: "CI", sha: "c" * 40, wake: kind == :resident),
      effect: -> { RepositoryWatch.where(watched_repository: repository, chat:).one? } }
  end

end
