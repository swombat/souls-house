require "test_helper"

class LivePartialEvaluationTest < ActionDispatch::IntegrationTest

  setup do
    @account = accounts(:personal_account)
    Setting.instance.update!(allow_agents: true)
    sign_in users(:site_admin_user)
    # Rhythm declares timezone validation at load time; the negative presenter
    # stub below must not intercept that unrelated one-time model load.
    Rhythm.column_names
  end

  test "Field listing and tweet partials do not rerun the active search" do
    FieldSearch.stub :new, ->(*) { flunk "unrequested full-text search" } do
      %w[items tweet_stream].each do |prop|
        get account_field_path(@account, q: "meeting"),
          headers: partial("field/index", prop)
        assert_response :success
        assert_not response.parsed_body.fetch("props").key?("search")
      end
    end
  end

  test "audit entry partial skips whole-table filter options" do
    controller = Admin::AuditLogsController.new
    Admin::AuditLogsController.stub :new, controller do
      controller.stub :filter_options, -> { flunk "unrequested filter options" } do
        get admin_audit_logs_path, headers: partial("admin/audit-logs", "audit_logs,pagination")
        assert_response :success
        assert_not response.parsed_body.fetch("props").key?("filters")
      end
    end
  end

  test "settings marker skips operational scans and status presenters" do
    controller = Admin::SettingsController.new
    never = { controller => %i[follow_through_residents site_announcement_residents backup_never_removed_residents stalled_sweep_accounts billing_status],
              Agents::VmBirthPolicy => %i[current], SpareServers => %i[new], FieldOcr => %i[status_json], FieldTweets => %i[status_json] }
    Admin::SettingsController.stub :new, controller do
      without_calling(never) do
        get admin_settings_path, headers: partial("admin/settings", "setting")
        assert_response :success
        assert_equal %w[errors setting], response.parsed_body.fetch("props").keys.sort - %w[flash]
      end
    end
  end

  test "requested settings status still evaluates and returns" do
    FieldOcr.stub :status_json, { synthetic: true } do
      get admin_settings_path, headers: partial("admin/settings", "field_ocr")
      assert_response :success
      assert_equal true, response.parsed_body.dig("props", "field_ocr", "synthetic")
    end
  end

  test "unrequested shared accounts are not materialized" do
    user = users(:site_admin_user)
    Current.stub :user, user do
      user.stub :confirmed_accounts, -> { flunk "unrequested shared account list" } do
        get admin_settings_path, headers: partial("admin/settings", "setting")
        assert_response :success
        assert_not response.parsed_body.fetch("props").key?("accounts")
      end
    end
    get admin_settings_path, headers: partial("admin/settings", "accounts")
    assert_response :success
    assert_kind_of Array, response.parsed_body.dig("props", "accounts")
  end

  test "rhythm-only partial skips resident choices, rooms and timezones" do
    controller = RhythmsController.new
    RhythmsController.stub :new, controller do
      without_calling(controller => %i[resident_options room_options], ActiveSupport::TimeZone => %i[all]) do
        get account_rhythms_path(@account), headers: partial("rhythms/index", "rhythms")
        assert_response :success
        assert_empty response.parsed_body.fetch("props").keys & %w[residents room_options timezones]
      end
    end
  end

  private

  # Every method listed fails the test if the block reaches it.
  def without_calling(methods, &block)
    methods.flat_map { |object, names| names.map { |name| [ object, name ] } }.reduce(block) do |inner, (object, name)|
      -> { object.stub(name, ->(*) { flunk "unrequested #{name}" }) { inner.call } }
    end.call
  end

  def partial(component, props)
    {
      "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest,
      "X-Inertia-Partial-Component" => component, "X-Inertia-Partial-Data" => props
    }
  end

end
