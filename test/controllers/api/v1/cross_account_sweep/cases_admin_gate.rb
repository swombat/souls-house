# The three site-admin reads. They list every account on purpose, so the
# boundary is require_site_admin, swept as a gate case (sweep_gate in
# support.rb). a and b are moved into a closed window in the past, which no
# fixture shares, so the admin's report shows exactly the two of them.
module ApiV1CrossAccountSweep

  GATE_WINDOW = { from: "2020-01-01T00:00:00Z", to: "2020-01-02T00:00:00Z" }.freeze

  def self.into_gate_window(*sides)
    at = Time.utc(2020, 1, 1, 12)
    sides.each_with_index do |side, i|
      side.account.update_columns(created_at: at + i.seconds)
      side.user.update_columns(created_at: at + i.seconds)
    end
  end

  def self.gate_marks(side)
    [ side.account.name, side.account.to_param, side.user.to_param, side.user.email_address ]
  end

  sweep_gate "GET /api/v1/admin/accounts" do |a, b|
    into_gate_window(a, b)
    { path: "/api/v1/admin/accounts", params: GATE_WINDOW, b_marks: gate_marks(b),
      seen: [ a, b ].map { |s| [ s.account.to_param, s.account.name ] },
      read: ->(body) { body["accounts"].map { |row| [ row["id"], row["name"] ] } } }
  end

  sweep_gate "GET /api/v1/admin/users" do |a, b|
    into_gate_window(a, b)
    { path: "/api/v1/admin/users", params: GATE_WINDOW, b_marks: gate_marks(b),
      seen: [ a, b ].map { |s| s.user.to_param },
      read: ->(body) { body["users"].map { |row| row["id"] } } }
  end

  # Counts only: a report narrowed to one account would count one of each.
  sweep_gate "GET /api/v1/admin/summary" do |a, b|
    into_gate_window(a, b)
    { path: "/api/v1/admin/summary", params: GATE_WINDOW, b_marks: gate_marks(b),
      seen: [ 2, 2 ],
      read: ->(body) { body["counts"].values_at("new_accounts", "new_users") } }
  end

end
