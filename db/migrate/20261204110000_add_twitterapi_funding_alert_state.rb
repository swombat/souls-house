# A refused house TwitterAPI.io key (YZWlde): which refusal opened the halt,
# who has been told about it, and tweet cards waiting for it to lift.
class AddTwitterapiFundingAlertState < ActiveRecord::Migration[8.1]

  def change
    add_column :settings, :field_tweets_house_halt_status, :integer
    add_column :settings, :field_tweets_house_halt_alerted_user_ids, :jsonb, default: [], null: false
    add_column :tweet_embeds, :parked_at, :datetime
    add_index :tweet_embeds, :parked_at, where: "parked_at IS NOT NULL AND state = 'pending'"
  end

end
