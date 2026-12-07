# Field items that take an id: tags, tweets, songs and files, with the tags
# on each item and a PDF's pages.
module ApiV1CrossAccountSweep

  def self.sweep_by(side, kind) = kind == :resident ? side.resident : side.user

  def self.sweep_upload(name = "test.txt", type = "text/plain")
    Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files", name), type)
  end

  def self.sweep_field_file(side, kind = :human)
    side.account.field_files.create!(file: sweep_upload, title: "Sweep", uploaded_by: sweep_by(side, kind))
  end

  def self.sweep_field_song(side, kind = :human)
    side.account.field_songs.create!(title: "Sweep", links: [ "https://youtu.be/y8AWFf7EAc4" ], added_by: sweep_by(side, kind))
  end

  def self.sweep_field_tweet(side)
    now = Time.current
    payload = {
      "type" => "tweet", "id" => "11", "url" => "https://x.com/sweep/status/11", "text" => "Sweep",
      "createdAt" => now.utc.strftime("%a %b %d %H:%M:%S +0000 %Y"), "likeCount" => 0, "retweetCount" => 0,
      "replyCount" => 0, "quoteCount" => 0, "viewCount" => 0, "isReply" => false, "conversationId" => "11",
      "author" => { "type" => "user", "userName" => "sweep", "id" => "4242", "name" => "Sweep" }
    }
    side.account.field_tweets.create!(FieldTweet.attributes_from(payload, fetched_at: now))
  end

  # Renaming or deleting a tag reaches items other people tagged, so only a
  # person may (TagsController, require_human_actor!).
  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field/tags/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      residents_on!
      tag = side.account.field_tags.create!(name: "sweep", created_by: side.user)
      { path: "/api/v1/field/tags/#{tag.to_param}", params: { name: "renamed" }, effect: -> { tag.reload.name == "renamed" } }
    end
  end

  sweep "DELETE /api/v1/field/tags/:id", keys: :human, own: :no_content, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    tag = side.account.field_tags.create!(name: "sweep", created_by: side.user)
    { path: "/api/v1/field/tags/#{tag.to_param}", effect: -> { tag.reload.discarded? } }
  end

  sweep "GET /api/v1/field/tweets/:id" do |side, _kind|
    { path: "/api/v1/field/tweets/#{sweep_field_tweet(side).to_param}" }
  end

  # Residents read tweets; only a person deletes one (require_human_actor!).
  sweep "DELETE /api/v1/field/tweets/:id", keys: :human, own: :no_content, refused: { resident: :forbidden } do |side, _kind|
    residents_on!
    tweet = sweep_field_tweet(side)
    { path: "/api/v1/field/tweets/#{tweet.to_param}", effect: -> { tweet.reload.discarded? } }
  end

  sweep "GET /api/v1/field/songs/:id" do |side, _kind|
    residents_on!
    { path: "/api/v1/field/songs/#{sweep_field_song(side).to_param}" }
  end

  sweep "GET /api/v1/field/songs/:id/audio", own: :found do |side, _kind|
    residents_on!
    song = sweep_field_song(side)
    song.audio.attach(io: StringIO.new("ID3"), filename: "sweep.mp3", content_type: "audio/mpeg")
    { path: "/api/v1/field/songs/#{song.to_param}/audio" }
  end

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field/songs/:id" do |side, _kind|
      residents_on!
      song = sweep_field_song(side)
      { path: "/api/v1/field/songs/#{song.to_param}", params: { artist: "Swept" }, effect: -> { song.reload.artist == "Swept" } }
    end
  end

  # A resident deletes only songs it added: its case uses one it added.
  sweep "DELETE /api/v1/field/songs/:id", own: :no_content do |side, kind|
    residents_on!
    song = sweep_field_song(side, kind)
    { path: "/api/v1/field/songs/#{song.to_param}", effect: -> { song.reload.discarded? } }
  end

  sweep "GET /api/v1/field/files/:id" do |side, _kind|
    { path: "/api/v1/field/files/#{sweep_field_file(side).to_param}" }
  end

  sweep "GET /api/v1/field/files/:id/download", own: :found do |side, _kind|
    { path: "/api/v1/field/files/#{sweep_field_file(side).to_param}/download" }
  end

  # Retitling a file is a person's act (require_human_actor!).
  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/field/files/:id", keys: :human, refused: { resident: :forbidden } do |side, _kind|
      residents_on!
      file = sweep_field_file(side)
      { path: "/api/v1/field/files/#{file.to_param}", params: { title: "Swept" }, effect: -> { file.reload.title == "Swept" } }
    end
  end

  # A resident deletes only files it brought in: its case uses one it did.
  sweep "DELETE /api/v1/field/files/:id", own: :no_content do |side, kind|
    file = sweep_field_file(side, kind)
    { path: "/api/v1/field/files/#{file.to_param}", effect: -> { file.reload.discarded? } }
  end

  # Pages exist only for a PDF that has been read (pdf_status set).
  def self.sweep_read_pdf(side)
    file = sweep_field_file(side)
    file.update_columns(pdf_status: "extracted", pdf_page_count: 1)
    file.pages.create!(page_number: 1, native_status: "empty")
    file
  end

  sweep "GET /api/v1/field/files/:file_id/pages" do |side, _kind|
    { path: "/api/v1/field/files/#{sweep_read_pdf(side).to_param}/pages" }
  end

  sweep "GET /api/v1/field/files/:file_id/pages/:id" do |side, _kind|
    { path: "/api/v1/field/files/#{sweep_read_pdf(side).to_param}/pages/1" }
  end

  # Tags on an item: people and residents both may.
  { "files" => :sweep_field_file, "songs" => :sweep_field_song, "tweets" => :sweep_field_tweet }.each do |kind_path, maker|
    param = "#{kind_path.delete_suffix('s')}_id"
    %w[PATCH PUT].each do |verb|
      sweep "#{verb} /api/v1/field/#{kind_path}/:#{param}/tags" do |side, _kind|
        residents_on!
        item = send(maker, side)
        { path: "/api/v1/field/#{kind_path}/#{item.to_param}/tags", params: { add: [ "swept" ] },
          effect: -> { item.tag_names.include?("swept") } }
      end
    end
  end

end
