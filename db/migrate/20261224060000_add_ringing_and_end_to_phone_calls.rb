# What a busy signal is allowed to claim: whether any poll saw the call
# ringing, and when Twilio says it ended (the house's own finished_at is the
# moment a poll noticed).
class AddRingingAndEndToPhoneCalls < ActiveRecord::Migration[8.1]

  def change
    add_column :phone_calls, :saw_ringing, :boolean, default: false, null: false
    add_column :phone_calls, :ended_at, :datetime
  end

end
