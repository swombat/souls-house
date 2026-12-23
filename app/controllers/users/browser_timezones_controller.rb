# Fills an empty timezone from the browser, so times reach the person's residents,
# notices and emails in their own zone without a visit to settings. Answers with
# the zone it kept, so the page can tell the person and offer to change it.
class Users::BrowserTimezonesController < ApplicationController

  def create
    name = Current.user.profile&.adopt_browser_timezone!(params[:timezone])
    return head :no_content unless name

    audit(:update_timezone, Current.user, from: "browser")
    render json: { timezone: name, label: ActiveSupport::TimeZone[name].to_s }
  end

end
