# X Articles under tweet cards, for the resident transcript (jDVOVY), and a
# second chance for the cards TwitterAPI.io's shutdown left unfetched: they
# are parked, so FieldTweets::SweepJob fetches them through FxTwitter.
class AddArticleToTweetEmbeds < ActiveRecord::Migration[8.1]

  def up
    add_column :tweet_embeds, :article_title, :string
    add_column :tweet_embeds, :article_text, :text
    add_column :tweet_embeds, :article_tweet_id, :string

    execute <<~SQL
      UPDATE tweet_embeds
      SET state = 'pending', attempts = 0, next_attempt_at = NULL, claimed_at = NULL,
          parked_at = NOW(), updated_at = NOW()
      WHERE state IN ('pending', 'failed') AND last_error LIKE 'TwitterAPI.io answered 410%'
    SQL
  end

  def down
    remove_column :tweet_embeds, :article_tweet_id
    remove_column :tweet_embeds, :article_text
    remove_column :tweet_embeds, :article_title
  end

end
