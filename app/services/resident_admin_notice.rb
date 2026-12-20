# The line a resident admin's change to the account's people leaves in the
# room it was asked in: who was invited or changed, and a link to Users,
# where an owner can undo it. Account audit logs are for site admins, so this
# line is how an owner sees what the resident did. Written in the same
# transaction as the change, so a failed notice undoes the change too.
class ResidentAdminNotice

  def self.post!(chat, content, account:)
    chat.messages.create!(
      role: "system",
      content: content,
      notice_link: { label: "Users", path: Rails.application.routes.url_helpers.account_users_path(account) }
    )
  end

end
