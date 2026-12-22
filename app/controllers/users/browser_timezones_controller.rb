# Fills an empty timezone from the browser, so times reach the person's residents,
# notices and emails in their own zone without a visit to settings.
class Users::BrowserTimezonesController < ApplicationController

  def create
    audit(:update_timezone, Current.user, from: "browser") if Current.user.profile&.adopt_browser_timezone!(params[:timezone])
    head :no_content
  end

end
