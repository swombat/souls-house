class AddLastReportedAtToPhoneLocationShares < ActiveRecord::Migration[8.1]

  def change
    add_column :phone_location_shares, :last_reported_at, :datetime
  end

end
