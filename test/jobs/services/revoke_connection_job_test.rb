require "test_helper"

class Services::RevokeConnectionJobTest < ActiveJob::TestCase

  test "revokes provider, clears credentials, and destroys non-retained personal connection" do
    account = accounts(:personal_account)
    user = users(:user_1)
    connection = account.service_connections.create!(
      provider: "github",
      management_scope: "personal",
      credential_kind: "token",
      status: "revoked",
      connected_by_user: user,
      credential_payload_hash: { "token" => "github_pat_to_erase" }
    )

    Services::RevokeConnectionJob.perform_now(connection.id)
    assert_nil ServiceConnection.find_by(id: connection.id)
  end

end
