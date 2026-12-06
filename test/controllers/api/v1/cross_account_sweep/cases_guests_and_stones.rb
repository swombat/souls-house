# Guest memberships by id, and a stone's write link.
module ApiV1CrossAccountSweep

  # Another account the side's owner also owns: a guest's home, or a host.
  def self.sweep_second_account(side)
    account = Account.create!(name: "Sweep #{side.name} second", account_type: :team)
    Membership.create!(account:, user: side.user, role: :owner, confirmed_at: 1.day.ago)
    account
  end

  # A resident from the owner's second account, visiting this one.
  def self.sweep_guest(side)
    residents_on!
    visitor = Agent.create!(account: sweep_second_account(side), name: "Visitor", system_prompt: "sweep", active: true, runtime: "external")
    GuestMembership.create!(account: side.account, agent: visitor, added_by: side.user, invite_to_new_conversations: true)
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/account/guest_memberships/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      membership = sweep_guest(side)
      { path: "/api/v1/account/guest_memberships/#{membership.to_param}", params: { invite_to_new_conversations: false },
        effect: -> { membership.reload.invite_to_new_conversations == false } }
    end
  end

  sweep "DELETE /api/v1/account/guest_memberships/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
    membership = sweep_guest(side)
    { path: "/api/v1/account/guest_memberships/#{membership.to_param}", effect: -> { !GuestMembership.exists?(membership.id) } }
  end

  # A resident leaves a guest membership of its own.
  sweep "DELETE /api/v1/guest_memberships/:id", keys: :resident, refused: { human: :forbidden } do |side, _kind|
    residents_on!
    membership = GuestMembership.create!(account: sweep_second_account(side), agent: side.resident, added_by: side.user)
    { path: "/api/v1/guest_memberships/#{membership.to_param}", effect: -> { !GuestMembership.exists?(membership.id) } }
  end

  CHART = '<!doctype html><html><head><title>Chart</title></head><body><ul id="rows"></ul>' \
          "<script>for (const r of field.tables.Posts.rows) { const li = document.createElement('li'); " \
          "li.textContent = r.platform; document.getElementById('rows').append(li); }</script></body></html>".freeze

  # An interactive stone that reads a Field table, so it may have a write link.
  def self.sweep_table_stone(side)
    chat = seated_chat(side)
    table = FieldTable.create_in!(side.account, name: "Posts", by: side.user, columns: [ { key: "platform" } ])
    stone = Stone.publish!(chat:, title: "Chart", html: CHART, author: side.user, public: true, interactive: true,
      publish_tables: true, field_table_ids: [ table.to_param ])
    [ chat, stone ]
  end

  sweep "POST /api/v1/conversations/:conversation_id/stones/:stone_id/write_link", own: :created do |side, _kind|
    chat, stone = sweep_table_stone(side)
    { path: "/api/v1/conversations/#{chat.to_param}/stones/#{stone.to_param}/write_link", effect: -> { stone.reload.writable? } }
  end

  sweep "DELETE /api/v1/conversations/:conversation_id/stones/:stone_id/write_link", own: :no_content do |side, _kind|
    chat, stone = sweep_table_stone(side)
    stone.issue_write_key!
    { path: "/api/v1/conversations/#{chat.to_param}/stones/#{stone.to_param}/write_link", effect: -> { !stone.reload.writable? } }
  end

end
