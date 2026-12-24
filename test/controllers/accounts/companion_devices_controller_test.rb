require "test_helper"

class Accounts::CompanionDevicesControllerTest < ActionDispatch::IntegrationTest

  setup do
    @agent = agents(:research_assistant)
    @account = @agent.account
    @owner = users(:user_1)
    grant = CompanionEnrollmentGrant.create!(account: @account, minting_agent: @agent,
      created_by_user: @owner, name: "Daniel's Mac", device_request_id: "fixture",
      policy: { "residents" => [ { "id" => @agent.obfuscated_id,
        "volumes" => [ { "volume" => "Data", "access" => "read" } ], "execute" => false } ] },
      expires_at: 1.hour.from_now)
    @device, = CompanionEnrollmentGrant.enroll!(grant.issue_token!(@agent), "fixture")
    @device.update!(connection_epoch: "epoch")
  end

  def inertia
    { "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest }
  end

  def path
    account_companion_device_path(@account, @device)
  end

  test "an owner sees each computer, its residents, their folders and the warnings" do
    sign_in @owner
    get account_companion_devices_path(@account), headers: inertia
    assert_response :success
    props = inertia_shared_props
    assert_equal true, props.fetch("can_manage")
    device = props.fetch("devices").sole
    assert_equal [ "Daniel's Mac", true, false ], device.values_at("name", "connected", "paused")
    resident = device.fetch("residents").sole
    assert_equal [ "Research Assistant", false, false ], resident.values_at("name", "execute", "desktop")
    assert_equal [ { "volume" => "Data", "access" => "read" } ], resident.fetch("volumes")
    assert_equal false, resident.fetch("browser")
    assert_equal CompanionEnrollmentGrant::DESKTOP_WARNING, props.dig("warnings", "desktop")
    assert_equal CompanionEnrollmentGrant::BROWSER_WARNING, props.dig("warnings", "browser")
    assert_not_includes response.body, @device.credential_digest
  end

  test "each computer carries a week of job counts, its failures and the last job, but never what a job was" do
    op = ->(state, at) {
      CompanionOperation.create!(companion_device: @device, agent: @agent, kind: "list",
        arguments: { "path" => "secret-folder" }, state: state, connection_epoch: "epoch",
        grant_revision: @device.grant_revision, deadline: at + 1.minute, created_at: at)
    }
    op.call("completed", 2.hours.ago)
    op.call("failed", 2.hours.ago)
    op.call("completed", 3.days.ago)
    op.call("completed", 20.days.ago)

    sign_in @owner
    get account_companion_devices_path(@account), headers: inertia
    activity = inertia_shared_props.fetch("devices").sole.fetch("activity")
    assert_equal 7, activity.fetch("days").size
    assert_equal Time.current.utc.to_date.iso8601, activity.fetch("days").last.fetch("date")
    assert_equal 3, activity.fetch("days").sum { |day| day.fetch("jobs") }
    assert_equal 1, activity.fetch("failed")
    assert_in_delta 2.hours.ago, Time.zone.parse(activity.fetch("last_job_at")), 5
    assert_not_includes response.body, "secret-folder"
  end

  test "an owner turns desktop on and off, with an audit row and a new revision each time" do
    sign_in @owner
    assert_difference -> { AuditLog.where(action: "companion.device.authority_changed").count }, 2 do
      patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "desktop", value: "true" }
      assert_redirected_to account_companion_devices_path(@account)
      assert_equal true, @device.reload.policy.dig("residents", 0, "desktop")
      assert_equal 2, @device.grant_revision

      patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "desktop", value: "false" }
    end
    assert_not @device.reload.policy.dig("residents", 0).key?("desktop")
    assert_equal 3, @device.grant_revision
    assert_equal @owner, AuditLog.where(action: "companion.device.authority_changed").last.user
  end

  test "an owner lets a resident use Chrome and takes it back" do
    sign_in @owner
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "browser", value: "true" }
    get account_companion_devices_path(@account), headers: inertia
    assert_equal true, inertia_shared_props.fetch("devices").sole.fetch("residents").sole.fetch("browser")
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "browser", value: "false" }
    assert_not @device.reload.policy.dig("residents", 0).key?("browser")
  end

  test "an owner adds a resident who joined after pairing, with everything off, then allows Chrome" do
    newcomer = @account.agents.create!(name: "Newcomer", system_prompt: "Hi", model_id: @agent.model_id)
    page = -> {
      get account_companion_devices_path(@account), headers: inertia
      inertia_shared_props.fetch("devices").sole
    }
    sign_in @owner
    assert_includes page.call.fetch("addable_residents"), { "id" => newcomer.to_param, "name" => "Newcomer" }
    assert_not_includes page.call.fetch("addable_residents").pluck("id"), @agent.to_param

    before = @device.reload.policy.fetch("residents").first
    2.times { patch path, params: { control: "add_resident", resident_id: newcomer.to_param } }
    assert_equal [ before, { "id" => newcomer.to_param, "volumes" => [], "execute" => false } ], @device.reload.policy.fetch("residents")
    assert_equal 2, @device.grant_revision
    assert_equal @owner, AuditLog.where(action: "companion.device.resident_added").sole.user

    device = page.call
    assert_not_includes device.fetch("addable_residents").pluck("id"), newcomer.to_param
    # Before any report, offline, and after a report that doesn't name them.
    assert_equal [ false, true ], device.fetch("residents").pluck("unknown_locally")
    report = ->(ids) {
      assert @device.reload.record_ceiling_report!(epoch: "epoch", claimed_epoch: "epoch",
        ceiling: { "residents" => ids.map { |id| { "id" => id, "volumes" => [] } } })
    }
    report.call([ @agent.to_param ])
    @device.update!(connection_epoch: nil)
    assert_equal [ false, true ], page.call.fetch("residents").pluck("unknown_locally")
    @device.update!(connection_epoch: "epoch")
    report.call([ @agent.to_param, newcomer.to_param ])
    assert_equal [ false, false ], page.call.fetch("residents").pluck("unknown_locally")

    patch path, params: { control: "authority", resident_id: newcomer.to_param, permission: "browser", value: "true" }
    assert_equal true, @device.reload.policy.dig("residents", 1, "browser")
  end

  test "only this account's residents can be added, and only by someone who may change the computer" do
    outsider = agents(:other_account_agent)
    sign_in @owner
    [ outsider.to_param, "nonsense", "" ].each do |id|
      patch path, params: { control: "add_resident", resident_id: id }
      assert_redirected_to account_companion_devices_path(@account)
    end
    assert_equal 1, @device.reload.grant_revision
  end

  test "renaming a computer changes its name and nothing about its authority, with an audit row" do
    sign_in @owner
    before = @device.attributes.except("name", "updated_at")
    patch path, params: { control: "rename", name: "  Studio Mac " }
    assert_redirected_to account_companion_devices_path(@account)
    assert_equal "Studio Mac", @device.reload.name
    assert_equal before, @device.attributes.except("name", "updated_at")
    log = AuditLog.where(action: "companion.device.renamed").sole
    assert_equal [ @owner, "Daniel's Mac", "Studio Mac" ], [ log.user, log.data["before"], log.data["after"] ]
  end

  test "a name that is blank, too long, not text or over one line is refused" do
    sign_in @owner
    [ "  ", "x" * 101, "two\nlines", { a: "b" } ].each do |name|
      patch path, params: { control: "rename", name: name }
      assert_equal "A name needs 1 to 100 characters, on one line", flash[:alert]
    end
    assert_equal "Daniel's Mac", @device.reload.name
    assert_not AuditLog.exists?(action: "companion.device.renamed")
  end

  test "a member who is not an admin sees the page read-only and cannot change anything" do
    agent = agents(:other_account_agent)
    team = agent.account
    grant = CompanionEnrollmentGrant.create!(account: team, minting_agent: agent, created_by_user: @owner,
      name: "Team Mac", device_request_id: "team", expires_at: 1.hour.from_now,
      policy: { "residents" => [ { "id" => agent.obfuscated_id, "volumes" => [], "execute" => false } ] })
    device, = CompanionEnrollmentGrant.enroll!(grant.issue_token!(agent), "team")
    device.update!(connection_epoch: "team-epoch")
    assert device.record_ceiling_report!(epoch: "team-epoch", claimed_epoch: "team-epoch", ceiling: { "residents" => [
      { "id" => agent.obfuscated_id, "volumes" => [ { "volume" => "Data", "access" => "write" } ] } ] })
    sign_in users(:existing_user) # team_member: confirmed, role member
    get account_companion_devices_path(team), headers: inertia
    assert_response :success
    assert_equal false, inertia_shared_props.fetch("can_manage")
    assert_equal [ "Team Mac" ], inertia_shared_props.fetch("devices").map { |d| d.fetch("name") }
    # Members keep the read-only page and never receive what the computer reported.
    assert_nil inertia_shared_props.fetch("devices").sole["ceiling"]
    assert_equal [], inertia_shared_props.fetch("devices").sole["addable_residents"]
    assert_not_includes response.body, "\"access\":\"write\""

    team_path = account_companion_device_path(team, device)
    patch team_path, params: { control: "authority", resident_id: agent.obfuscated_id, permission: "execute", value: "true" }
    assert_redirected_to account_companion_devices_path(team)
    patch team_path, params: { control: "volume", resident_id: agent.obfuscated_id, volume: "Data", access: "write" }
    newcomer = team.agents.create!(name: "Newcomer", system_prompt: "Hi", model_id: agent.model_id)
    patch team_path, params: { control: "add_resident", resident_id: newcomer.to_param }
    patch team_path, params: { control: "revoke" }
    patch team_path, params: { control: "rename", name: "Mine now" }
    device.reload
    assert_equal "Team Mac", device.name
    assert_equal [], device.policy.dig("residents", 0, "volumes")
    assert_equal false, device.policy.dig("residents", 0, "execute")
    assert_nil device.revoked_at
    assert_equal 1, device.grant_revision
  end

  test "a member who added a computer can change that computer, and not one someone else added" do
    agent = agents(:other_account_agent)
    team = agent.account
    member = users(:existing_user) # team_member: confirmed, role member
    enroll = ->(by, name) {
      grant = CompanionEnrollmentGrant.create!(account: team, minting_agent: agent, created_by_user: by,
        name: name, device_request_id: name.parameterize, expires_at: 1.hour.from_now,
        policy: { "residents" => [ { "id" => agent.obfuscated_id, "volumes" => [], "execute" => false } ] })
      device, = CompanionEnrollmentGrant.enroll!(grant.issue_token!(agent), name.parameterize)
      device.update!(connection_epoch: "#{name}-epoch")
      device
    }
    theirs = enroll.call(member, "Their Mac")
    other = enroll.call(@owner, "Team Mac")

    sign_in member
    get account_companion_devices_path(team), headers: inertia
    assert_equal false, inertia_shared_props.fetch("can_manage")
    flags = inertia_shared_props.fetch("devices").to_h { |d| [ d.fetch("name"), d.fetch("can_manage") ] }
    assert_equal({ "Their Mac" => true, "Team Mac" => false }, flags)

    patch account_companion_device_path(team, theirs),
      params: { control: "authority", resident_id: agent.obfuscated_id, permission: "execute", value: "true" }
    assert_equal true, theirs.reload.policy.dig("residents", 0, "execute")
    assert_equal member, AuditLog.where(action: "companion.device.authority_changed").last.user

    patch account_companion_device_path(team, other),
      params: { control: "authority", resident_id: agent.obfuscated_id, permission: "execute", value: "true" }
    assert_equal false, other.reload.policy.dig("residents", 0, "execute")
    patch account_companion_device_path(team, other), params: { control: "revoke" }
    assert_nil other.reload.revoked_at

    patch account_companion_device_path(team, theirs), params: { control: "pause" }
    assert theirs.reload.paused
  end

  test "someone outside the account cannot see or change its computers" do
    sign_in users(:existing_user)
    get account_companion_devices_path(@account), headers: inertia
    assert_not_equal 200, response.status
    patch path, params: { control: "revoke" }
    assert_nil @device.reload.revoked_at
  end

  test "pause cancels active work and resume lifts it; remove revokes and hides the computer" do
    sign_in @owner
    operation = CompanionOperation.start!(device: @device, agent: @agent, kind: "stat",
      arguments: { "volume" => "Data", "path" => "fixture" })
    patch path, params: { control: "pause" }
    assert @device.reload.paused
    assert_equal [ "cancelled", "changed" ], operation.reload.values_at(:state, :outcome)
    assert AuditLog.exists?(action: "companion_pause", auditable: @device, account: @account)

    patch path, params: { control: "resume" }
    assert_not @device.reload.paused

    patch path, params: { control: "revoke" }
    assert @device.reload.revoked_at
    get account_companion_devices_path(@account), headers: inertia
    assert_empty inertia_shared_props.fetch("devices")
    patch path, params: { control: "resume" }
    assert_response :not_found
  end

  test "a malformed folder change changes nothing" do
    sign_in @owner
    patch path, params: { control: "volume", resident_id: @agent.obfuscated_id, volume: "Data", access: "admin" }
    patch path, params: { control: "volume", resident_id: @agent.obfuscated_id, volume: [ "Data" ], access: "off" }
    patch path, params: { control: "volume", resident_id: "nobody", volume: "Data", access: "off" }
    assert_equal [ { "volume" => "Data", "access" => "read" } ], @device.reload.policy.dig("residents", 0, "volumes")
    assert_equal 1, @device.grant_revision
  end

  test "an owner sees what the computer reported; before any report it is nil, and it is current only for this connection" do
    sign_in @owner
    get account_companion_devices_path(@account), headers: inertia
    assert_nil inertia_shared_props.fetch("devices").sole.fetch("ceiling")
    assert_equal CompanionEnrollmentGrant::WRITE_WARNING, inertia_shared_props.dig("warnings", "write")

    report = { "residents" => [ { "id" => @agent.obfuscated_id, "volumes" => [ { "volume" => "Data", "access" => "write" } ] } ] }
    assert @device.record_ceiling_report!(epoch: "epoch", claimed_epoch: "epoch", ceiling: report)
    get account_companion_devices_path(@account), headers: inertia
    ceiling = inertia_shared_props.fetch("devices").sole.fetch("ceiling")
    assert_equal true, ceiling.fetch("current")
    assert ceiling.fetch("reported_at")
    assert_equal({ @agent.obfuscated_id => [ { "volume" => "Data", "access" => "write" } ] }, ceiling.fetch("residents"))

    @device.update!(connection_epoch: nil)
    get account_companion_devices_path(@account), headers: inertia
    assert_equal false, inertia_shared_props.fetch("devices").sole.dig("ceiling", "current")
  end

  test "the page is told the Mac's commands are off only from the current connection's explicit false" do
    sign_in @owner
    get account_companion_devices_path(@account), headers: inertia
    assert_equal false, inertia_shared_props.fetch("devices").sole.fetch("commands_off_locally")

    empty = { "residents" => [] }
    assert @device.record_ceiling_report!(epoch: "epoch", claimed_epoch: "epoch", ceiling: empty,
      execute_lifecycle_accepted: false)
    get account_companion_devices_path(@account), headers: inertia
    assert_equal true, inertia_shared_props.fetch("devices").sole.fetch("commands_off_locally")

    @device.update!(connection_epoch: nil)
    get account_companion_devices_path(@account), headers: inertia
    assert_equal false, inertia_shared_props.fetch("devices").sole.fetch("commands_off_locally")
  end

  test "an owner changes one folder within the report; above it is refused with a reason" do
    @device.record_ceiling_report!(epoch: "epoch", claimed_epoch: "epoch", ceiling: { "residents" => [
      { "id" => @agent.obfuscated_id, "volumes" => [ { "volume" => "Data", "access" => "write" }, { "volume" => "Photos", "access" => "read" } ] } ] })
    sign_in @owner
    patch path, params: { control: "volume", resident_id: @agent.obfuscated_id, volume: "Data", access: "write" }
    assert_redirected_to account_companion_devices_path(@account)
    patch path, params: { control: "volume", resident_id: @agent.obfuscated_id, volume: "Photos", access: "write" }
    assert_match(/doesn't allow that/, flash[:alert])
    patch path, params: { control: "volume", resident_id: @agent.obfuscated_id, volume: "Photos", access: "read" }
    assert_equal [ { "volume" => "Data", "access" => "write" }, { "volume" => "Photos", "access" => "read" } ],
      @device.reload.policy.dig("residents", 0, "volumes")
    assert_equal 3, @device.grant_revision
    assert_equal @owner, AuditLog.where(action: "companion.device.volume_changed").last.user
  end

  test "an unknown control or a resident not on the computer changes nothing" do
    sign_in @owner
    patch path, params: { control: "explode" }
    patch path, params: { control: "authority", resident_id: agents(:research_assistant).obfuscated_id.reverse,
      permission: "execute", value: "true" }
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "execute", value: "yes" }
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "volumes", value: "true" }
    # The old two-flag shape is not accepted here: it would carry a stale copy of the other switch.
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, execute: "true", desktop: "true" }
    @device.reload
    assert_equal 1, @device.grant_revision
    assert_not @device.paused
  end

  test "a stale page switching one power off cannot put back the other one" do
    sign_in @owner
    # Both on, as a page loaded now would show them.
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "execute", value: "true" }
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "desktop", value: "true" }
    assert_equal [ true, true ], @device.reload.policy.dig("residents", 0).values_at("execute", "desktop")

    # Another tab turns desktop off.
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "desktop", value: "false" }
    # The first page, still showing desktop on, turns run-commands off.
    patch path, params: { control: "authority", resident_id: @agent.obfuscated_id, permission: "execute", value: "false" }

    resident = @device.reload.policy.dig("residents", 0)
    assert_equal false, resident["execute"]
    assert_not resident.key?("desktop"), "desktop came back without its confirmation"
    last = AuditLog.where(action: "companion.device.authority_changed").last
    assert_equal({ "execute" => false, "desktop" => false, "browser" => false }, last.data["after"])
  end


  test "a pocket device shows its owner, conversation and capture switches, and only its owner turns one on" do
    pairing, _code, secret = CompanionPairing.open!(name: "The stone", device_request_id: "stone-1", volumes: nil,
      kind: "pocket", capabilities: %w[mic])
    pairing.approve!(account: @account, user: @owner, agents: [ @agent ], accesses: {})
    _state, payload = CompanionPairing.claim(pairing.to_param, secret)
    stone, = CompanionEnrollmentGrant.enroll!(payload["enrollment_token"], "stone-1")

    sign_in @owner
    get account_companion_devices_path(@account), headers: inertia
    card = inertia_shared_props.fetch("devices").find { |d| d["id"] == stone.to_param }
    assert_equal "pocket", card["kind"]
    assert_equal({ "capabilities" => %w[mic], "mic" => false, "camera" => false, "owned_by_you" => true,
      "chat_id" => stone.chat.to_param, "chat_title" => "The stone", "chat_private" => false,
      "conversation_choices" => [ { "id" => stone.chat.to_param, "title" => "The stone", "private" => false } ] },
      card["pocket"].except("owner_name"))

    patch account_companion_device_path(@account, stone), params: { control: "capture", capability: "mic", value: "true" }
    assert stone.reload.mic_enabled
    patch account_companion_device_path(@account, stone), params: { control: "capture", capability: "camera", value: "true" }
    assert_not stone.reload.camera_enabled, "not offered"
    patch account_companion_device_path(@account, stone), params: { control: "capture", capability: "mic", value: "false" }
    assert_not stone.reload.mic_enabled
  end

  test "the phone's owner saves the whole list of residents for an action at once, and a stale page changes nothing" do
    team = accounts(:team_account)
    owner = users(:user_1)
    admin_user = users(:regular_user)
    Membership.create!(account: team, user: admin_user, role: "admin", confirmed_at: 1.day.ago)
    first = Agent.create!(account: team, name: "First Resident", system_prompt: "test", active: true, runtime: "external")
    second = Agent.create!(account: team, name: "Second Resident", system_prompt: "test", active: true, runtime: "external")
    gone = Agent.create!(account: team, name: "Gone Resident", system_prompt: "test", active: false, runtime: "external")

    secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    _grant, token = PhoneEnrollment.open!(account: team, user: owner, installation_digest: PhoneEnrollment.digest(secret),
      name: "Owner Phone", request_id: "set-phone-1")
    credential = PhoneEnrollment.redeem!(token, secret, "set-phone-1").fetch("device_credential")
    phone = CompanionDevice.authenticate(credential)
    grants = ->(device) { device.reload.phone_grants.map { |g| g["resident_id"] }.sort }

    sign_in owner
    revision = phone.grant_revision
    patch account_companion_device_path(team, phone), params: { control: "phone_grant", grant_action: "set",
      action_name: "photo", resident_ids: [ first.to_param, second.to_param ], grant_revision: revision }
    assert_redirected_to account_companion_devices_path(team)
    assert_equal [ first.to_param, second.to_param ].sort, grants.(phone)
    assert_equal revision + 1, phone.grant_revision, "one save, one revision"

    # The same list again from the page drawn before the save: refused, nothing changes.
    patch account_companion_device_path(team, phone), params: { control: "phone_grant", grant_action: "set",
      action_name: "photo", resident_ids: [ first.to_param ], grant_revision: revision }
    assert_match(/nothing was saved/, flash[:alert])
    assert_equal [ first.to_param, second.to_param ].sort, grants.(phone)

    # Unticking removes, and cancels that resident's active request.
    chat = Chat.create!(account: team, title: "Photo chat")
    chat.chat_agents.create!(agent: second)
    request_row = PhonePhotoRequest.create!(account: team, companion_device: phone, agent: second, chat: chat,
      state: "pending", grant_revision: phone.grant_revision, deadline: 5.minutes.from_now)
    patch account_companion_device_path(team, phone), params: { control: "phone_grant", grant_action: "set",
      action_name: "photo", resident_ids: [ first.to_param ], grant_revision: phone.grant_revision }
    assert_equal [ first.to_param ], grants.(phone)
    assert_equal "cancelled", request_row.reload.state

    # An inactive resident can't be ticked in.
    patch account_companion_device_path(team, phone), params: { control: "phone_grant", grant_action: "set",
      action_name: "photo", resident_ids: [ first.to_param, gone.to_param ], grant_revision: phone.grant_revision }
    assert_equal "That change wasn't possible", flash[:alert]
    assert_equal [ first.to_param ], grants.(phone)

    # A resident granted and then deactivated: off the checklist, marked
    # dormant, and an ordinary save of the visible list leaves their grant
    # alone (Mira, #1222). Their own Turn off removes it.
    third = Agent.create!(account: team, name: "Third Resident", system_prompt: "test", active: true, runtime: "external")
    patch account_companion_device_path(team, phone), params: { control: "phone_grant", grant_action: "set",
      action_name: "photo", resident_ids: [ first.to_param, second.to_param ], grant_revision: phone.grant_revision }
    second.update!(active: false)
    phone.reload
    get account_companion_devices_path(team), headers: inertia
    card = inertia_shared_props.fetch("devices").find { |d| d["id"] == phone.to_param }
    assert_not_includes card.dig("phone", "grant_choices").map { |c| c["id"] }, second.to_param
    assert_equal [ false, true ], card.dig("phone", "grants").sort_by { |g| g["resident_name"] }.map { |g| g["dormant"] }
    patch account_companion_device_path(team, phone), params: { control: "phone_grant", grant_action: "set",
      action_name: "photo", resident_ids: [ first.to_param, third.to_param ], grant_revision: phone.grant_revision }
    assert_nil flash[:alert]
    assert_equal [ first.to_param, second.to_param, third.to_param ].sort, grants.(phone)
    patch account_companion_device_path(team, phone),
      params: { control: "phone_grant", grant_action: "remove", action_name: "photo", resident_id: second.to_param }
    assert_equal [ first.to_param, third.to_param ].sort, grants.(phone)

    # An empty list turns everyone off.
    patch account_companion_device_path(team, phone), params: { control: "phone_grant", grant_action: "set",
      action_name: "photo", resident_ids: [], grant_revision: phone.grant_revision }
    assert_equal [], grants.(phone)

    # Only the owner saves a list, even an admin can't.
    sign_in admin_user
    patch account_companion_device_path(team, phone), params: { control: "phone_grant", grant_action: "set",
      action_name: "photo", resident_ids: [ first.to_param ], grant_revision: phone.grant_revision }
    assert_equal [], grants.(phone)
  end

  test "Devices page lists phone grants by resident, offers the owner ungranted residents, and lets an admin turn one off" do
    team = accounts(:team_account)
    owner = users(:user_1)
    admin_user = users(:regular_user)
    member_user = users(:existing_user) # team_member: confirmed, role member
    Membership.create!(account: team, user: admin_user, role: "admin", confirmed_at: 1.day.ago)

    agent = Agent.create!(account: team, name: "Granted Resident", system_prompt: "test", active: true, runtime: "external")
    other = Agent.create!(account: team, name: "Other Resident", system_prompt: "test", active: true, runtime: "external")

    secret = "shpi_#{SecureRandom.urlsafe_base64(32)}"
    _grant, token = PhoneEnrollment.open!(account: team, user: owner, installation_digest: PhoneEnrollment.digest(secret),
      name: "Owner Phone", request_id: "priv-phone-1")
    credential = PhoneEnrollment.redeem!(token, secret, "priv-phone-1").fetch("device_credential")
    phone = CompanionDevice.authenticate(credential)

    sign_in owner
    patch account_companion_device_path(team, phone),
      params: { control: "phone_grant", grant_action: "add", action_name: "photo", resident_id: agent.to_param }
    assert_redirected_to account_companion_devices_path(team)
    assert_equal [ { "resident_id" => agent.to_param, "action" => "photo" } ], phone.reload.phone_grants

    # A tab left open from before still sends a conversation; it changes nothing.
    patch account_companion_device_path(team, phone),
      params: { control: "phone_grant", grant_action: "add", action_name: "photo", resident_id: other.to_param,
        chat_id: "anything" }
    assert_redirected_to account_companion_devices_path(team)
    assert_equal 1, phone.reload.phone_grants.size

    get account_companion_devices_path(team), headers: inertia
    card = inertia_shared_props.fetch("devices").find { |d| d["id"] == phone.to_param }
    assert_equal [ { "resident_id" => agent.to_param, "resident_name" => "Granted Resident", "action" => "photo", "dormant" => false } ],
      card.dig("phone", "grants")
    choice_ids = card.dig("phone", "grant_choices").map { |c| c["id"] }
    assert_includes choice_ids, other.to_param
    assert_includes choice_ids, agent.to_param, "granted residents stay in the list, ticked"
    assert_equal [ "photo" ], card.dig("phone", "actions")

    # Only the owner is offered choices, and only the owner can add.
    sign_in member_user
    get account_companion_devices_path(team), headers: inertia
    member_card = inertia_shared_props.fetch("devices").find { |d| d["id"] == phone.to_param }
    assert_equal [], member_card.dig("phone", "grant_choices")
    patch account_companion_device_path(team, phone),
      params: { control: "phone_grant", grant_action: "add", action_name: "photo", resident_id: other.to_param }
    assert_equal 1, phone.reload.phone_grants.size

    # An account admin can turn a grant off.
    sign_in admin_user
    patch account_companion_device_path(team, phone),
      params: { control: "phone_grant", grant_action: "remove", action_name: "photo", resident_id: agent.to_param }
    assert_redirected_to account_companion_devices_path(team)
    assert_equal [], phone.reload.phone_grants
  end

end
