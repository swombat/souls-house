require "test_helper"

# An owner makes a resident an admin of the account (or a member again) from the
# Users page. Same flag and rule as the switch on the resident's settings page.
class Accounts::ResidentRolesControllerTest < ActionDispatch::IntegrationTest

  setup do
    @team = accounts(:team)
    @resident = @team.agents.create!(name: "Lume", system_prompt: "Test", runtime: "external")
  end

  test "an owner makes a resident an admin and back, with audit rows" do
    sign_in users(:owner)

    patch account_resident_role_path(@team, @resident), params: { role: "admin" }
    assert_redirected_to account_users_path(@team)
    assert_equal "Lume is now an admin", flash[:notice]
    assert @resident.reload.account_admin?
    log = AuditLog.where(action: "change_resident_role").order(:id).last
    assert_equal({ "from_role" => "member", "to_role" => "admin" }, log.data.slice("from_role", "to_role"))

    patch account_resident_role_path(@team, @resident), params: { role: "member" }
    assert_equal "Lume is now a member", flash[:notice]
    assert_not @resident.reload.account_admin?
  end

  test "re-sending the current role writes no audit row" do
    sign_in users(:owner)

    assert_no_difference -> { AuditLog.where(action: "change_resident_role").count } do
      patch account_resident_role_path(@team, @resident), params: { role: "member" }
    end
  end

  test "a human admin cannot change a resident's role" do
    sign_in users(:admin)

    patch account_resident_role_path(@team, @resident), params: { role: "admin" }
    assert_redirected_to account_users_path(@team)
    assert_equal "Only an owner can change a resident's role", flash[:alert]
    assert_not @resident.reload.account_admin?
  end

  test "owner is never a resident role" do
    sign_in users(:owner)

    patch account_resident_role_path(@team, @resident), params: { role: "owner" }
    assert_equal "A resident can be a member or an admin", flash[:alert]
    assert_not @resident.reload.account_admin?
  end

  test "personal accounts refuse it" do
    personal = users(:owner).personal_account
    resident = personal.agents.create!(name: "Solo", system_prompt: "Test", runtime: "external")
    sign_in users(:owner)

    patch account_resident_role_path(personal, resident), params: { role: "admin" }
    assert_not resident.reload.account_admin?
  end

  test "a resident of another account is not found" do
    sign_in users(:owner)

    patch account_resident_role_path(@team, agents(:research_assistant)), params: { role: "admin" }
    assert_response :not_found
  end

  test "the Users page lists residents with their role for owners" do
    @resident.update!(account_admin: true)
    sign_in users(:owner)

    get account_users_path(@team), headers: { "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest }
    props = inertia_shared_props
    assert_equal true, props.fetch("can_change_resident_roles")
    listed = props.fetch("residents").find { |r| r["id"] == @resident.to_param }
    assert_equal "admin", listed["role"]

    sign_in users(:admin)
    get account_users_path(@team), headers: { "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest }
    assert_equal false, inertia_shared_props.fetch("can_change_resident_roles")
  end

end
