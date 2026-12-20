# field_tweets_site_monthly_usd_ceiling is now per Colleagues account: the
# house-wide cap is it times the accounts on Colleagues (Daniel, YmKGgj
# 2026-12-20: "$20 per one of these accounts as the house-wide cap").
class TweetSiteCeilingPerColleaguesAccount < ActiveRecord::Migration[8.1]
  def up
    change_column_default :settings, :field_tweets_site_monthly_usd_ceiling, from: "10.0", to: "20.0"
    execute "UPDATE settings SET field_tweets_site_monthly_usd_ceiling = 20 WHERE field_tweets_site_monthly_usd_ceiling = 10"
  end

  def down
    change_column_default :settings, :field_tweets_site_monthly_usd_ceiling, from: "20.0", to: "10.0"
  end
end
