# A companion device's controls (pause, resume, revoke). The operations under
# a device need its live socket and stay in NOT_SWEPT.
module ApiV1CrossAccountSweep

  # A computer enrolled in the side's account for its resident.
  def self.sweep_companion_device(side)
    request_id = "sweep-#{SecureRandom.hex(4)}"
    grant = CompanionEnrollmentGrant.create!(account: side.account, minting_agent: side.resident,
      created_by_user: side.user, name: "Sweep", device_request_id: request_id,
      policy: { "residents" => [ { "id" => side.resident.obfuscated_id,
        "volumes" => [ { "volume" => "sweep-volume", "access" => "read" } ], "execute" => false } ] },
      expires_at: 1.hour.from_now)
    device, _credential = CompanionEnrollmentGrant.enroll!(grant.issue_token!(side.resident), request_id)
    device or raise "sweep: enrollment refused"
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/companion_devices/:id", keys: :human, refused: { resident: :forbidden }, own: :no_content do |side, _kind|
      device = sweep_companion_device(side)
      { path: "/api/v1/companion_devices/#{device.to_param}", params: { control: "pause" }, effect: -> { device.reload.paused? } }
    end
  end

end
