require "test_helper"
require "support/query_shape"

class CurrentTest < ActiveSupport::TestCase

  include QueryShape

  setup do
    @member = users(:user_1)
    @member.update!(is_site_admin: false)
    @house = Account.create!(name: "Site admins #{SecureRandom.hex(4)}", account_type: "team", is_site_admin: true)
  end

  test "site_admin? is the viewer's own answer, asked of the database once" do
    Current.session = @member.sessions.create!
    assert_equal false, Current.site_admin?
    assert_empty query_shapes { 3.times { Current.site_admin? } }

    @house.memberships.create!(user: @member, role: "member", confirmed_at: Time.current)
    Current.reset
    Current.session = @member.sessions.create!
    assert_equal true, Current.site_admin?
  end

  test "site_admin? asks again when someone else becomes the viewer" do
    admin = User.create!(email_address: "admin-#{SecureRandom.hex(4)}@example.com", password: "password123", is_site_admin: true)
    Current.session = @member.sessions.create!
    assert_equal false, Current.site_admin?

    Current.session = admin.sessions.create!
    assert_equal true, Current.site_admin?
  end

  test "site_admin? answers for a viewer who has not been saved" do
    Current.session = Session.new(user: User.new(is_site_admin: true))
    assert_equal true, Current.site_admin?

    Current.session = Session.new(user: User.new)
    assert_equal false, Current.site_admin?
  end

  test "site_admin? is nil with nobody signed in, as Current.user&.site_admin is" do
    assert_nil Current.site_admin?
  end

end
