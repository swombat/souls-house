class Current < ActiveSupport::CurrentAttributes

  attribute :session
  attribute :account
  attribute :api_key
  attribute :api_agent
  attribute :api_user
  attribute :site_admin_answer
  attribute :settings_read_once

  # User can come from either session (web) or api_user (API)
  def user
    api_user || session&.user
  end

  # Whether the person making this request is a site admin: the same answer
  # as `Current.user&.site_admin`, asked of the database once a request and
  # not once for each thing on the page that depends on it. A page of thirty
  # messages asked up to four times a message. Kept with the user object
  # it was asked of, so a request that changes who is signed in asks again.
  #
  # It is a snapshot for the length of a request: right for deciding what a
  # page shows, wrong for authorising a write, which asks the user itself
  # (Message#owned_by?).
  def site_admin?
    viewer = user
    return unless viewer

    answer = site_admin_answer
    answer = self.site_admin_answer = [ viewer, viewer.site_admin ] unless answer && answer.first.equal?(viewer)
    answer.last
  end

end
