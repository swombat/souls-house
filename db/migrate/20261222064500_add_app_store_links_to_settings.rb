# Where the phone apps can be got (exPaoe). Blank means that app isn't out:
# the footer shows no link and the about sheet says there is no such app. A
# site admin fills each in from Site Admin once its store listing is live.
class AddAppStoreLinksToSettings < ActiveRecord::Migration[8.1]

  def change
    add_column :settings, :ios_app_url, :string, limit: 500
    add_column :settings, :android_app_url, :string, limit: 500
  end

end
