class Current < ActiveSupport::CurrentAttributes

  attribute :session
  attribute :account
  attribute :api_key
  attribute :api_agent
  attribute :api_user
  attribute :site_admin_answer

  # User can come from either session (web) or api_user (API)
  def user
    api_user || session&.user
  end

  # Whether the person making this request is a site admin: the same answer
  # as `Current.user&.site_admin`, asked of the database once a request and
  # not once for each thing on the page that depends on it. A page of thirty
  # messages asked up to four times a message. Kept with the person it was
  # asked about, so a request that changes who is signed in asks again.
  def site_admin?
    viewer = user
    return unless viewer

    self.site_admin_answer = [ viewer.id, viewer.site_admin ] unless site_admin_answer&.first == viewer.id
    site_admin_answer.last
  end

end
