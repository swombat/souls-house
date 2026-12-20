# House spend on tweet streams per account by plan (Daniel, YmKGgj
# 2026-12-20: "$10 for the biggest account, $5 for the mid account, $1 for
# the smallest"). field_tweets_account_monthly_usd_ceiling stays as the
# Companions ceiling.
class AddPlanTweetCeilingsToSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :settings, :field_tweets_partners_monthly_usd_ceiling, :decimal, precision: 10, scale: 4, default: "5.0", null: false
    add_column :settings, :field_tweets_colleagues_monthly_usd_ceiling, :decimal, precision: 10, scale: 4, default: "10.0", null: false
  end
end
