module TestSupport
  class E2eController < ApplicationController

    include TestSupport::E2e::FieldVoiceSampleFixtures
    include TestSupport::E2e::InteractiveStoneFixtures

    allow_unauthenticated_access
    skip_forgery_protection

    before_action :ensure_test_environment

    PASSWORD = "password123"

    # Synthetic persisted names only; no inference or resident wake.
    # Sets (or clears, with no params) the companion's checksummed downloads: Mac early, Linux, and Windows.
    def companion_download_fixture
      Setting.instance.update!(companion_mac_early_download_url: params[:early_url].presence,
        companion_mac_early_download_sha256: params[:early_sha256].presence,
        companion_linux_installer_download_url: params[:linux_installer_url].presence,
        companion_linux_installer_download_sha256: params[:linux_installer_sha256].presence,
        companion_linux_amd64_download_url: params[:linux_amd64_url].presence,
        companion_linux_amd64_download_sha256: params[:linux_amd64_sha256].presence,
        companion_linux_arm64_download_url: params[:linux_arm64_url].presence,
        companion_linux_arm64_download_sha256: params[:linux_arm64_sha256].presence,
        companion_windows_amd64_download_url: params[:windows_amd64_url].presence,
        companion_windows_amd64_download_sha256: params[:windows_amd64_sha256].presence,
        companion_windows_arm64_download_url: params[:windows_arm64_url].presence,
        companion_windows_arm64_download_sha256: params[:windows_arm64_sha256].presence)
      head :ok
    end

    def glossary_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      case params.fetch(:operation)
      when "create"
        create_agent!(account, "Glossary arrival", "teal")
      when "rename"
        account.agents.find_by!(name: "Glossary arrival").update!(name: "Glossary renamed")
      when "health"
        account.agents.find_by!(name: "Glossary renamed").update!(health_state: "healthy", last_health_check_at: Time.current)
      when "site_name"
        previous = Setting.instance.site_name
        Setting.instance.update!(site_name: params.fetch(:name))
        RefreshGlossarySettingsJob.perform_now
        return render json: { previous: previous }
      else
        return head :unprocessable_entity
      end
      head :ok
    end

    # Local records only; no resident runtime or provider is contacted.
    def account_cost_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      if params[:operation] == "create"
        agent = create_agent!(account, "Live cost resident", "teal")
        return render json: { id: agent.to_param }
      end
      agent = account.agents.find_by!(name: "Live cost resident")
      case params.fetch(:operation)
      when "finish"
        agent.agent_runtime_interactions.create!(trigger_kind: "wake", started_at: Time.current).record_result!(
          status: 200, body: { "status" => "ok", "telemetry" => {
            "schema_version" => 1, "runtime" => { "provider" => "openai", "model" => "gpt-6-astra" },
            "usage" => { "scope" => "trigger", "complete" => true,
              "uncached_input_tokens" => 1_000_000, "cache_creation_input_tokens" => 0,
              "cache_read_input_tokens" => 1_000_000, "output_tokens" => 1_000_000 }
          } }
        )
      when "correct_usage"
        agent.agent_runtime_interactions.last.update!(uncached_input_tokens: 2_000_000)
      when "health"
        agent.update!(last_health_check_at: Time.current, health_state: "healthy")
      else
        return head :unprocessable_entity
      end
      head :ok
    end

    # Real local rows/events only; never contacts Telegram or a connector.
    def comms_count_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      if params[:operation] == "prepare"
        account.service_connections.create!(
          provider: "telegram", status: "connected", label: "Connector counts",
          connected_by_user: account.memberships.find_by!(role: "owner").user,
          external_subject_id: "synthetic-comms-counts", management_scope: "personal",
          credential_kind: "session", credential_metadata: { credential_strategy: "connector" }
        )
      else
        connection = account.service_connections.find_by!(label: "Connector counts", provider: "telegram")
        now = Time.current
        event = case params.fetch(:operation)
        when "arrive", "late"
          { type: "message.upsert", messages: [
            { chat: "user:count", provider_message_id: "1", sent_at: now.iso8601, body: "Synthetic arrival" }
          ] }
        when "flip"
          { type: "chat.upsert", chats: [ { provider_chat_id: "user:count", sync_state: { synced: false } } ] }
        when "checkpoint"
          { type: "sync.checkpoint", chats: [ { provider_chat_id: "user:count", synced_through: now.iso8601 } ] }
        when "message"
          { type: "message.upsert", messages: [
            { chat: "user:count", provider_message_id: "2", sent_at: now.iso8601, body: "Synthetic ordinary message" }
          ] }
        when "remove"
          chat = connection.comms_chats.find_by!(provider_chat_id: "user:count")
          chat.comms_messages.each(&:destroy!)
          chat.comms_messages.reset
          chat.destroy!
          nil
        else
          return head :unprocessable_entity
        end
        CommsEvents.receive!(connection, event.deep_stringify_keys, nonce: SecureRandom.hex(16)) if event
      end
      head :ok
    end

    def guest_directory_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      if params[:operation] == "setup"
        user = account.memberships.find_by!(role: "owner").user
        home = Account.create!(name: "#{account.name} Guest home", account_type: :team)
        home.add_user!(user, role: "owner", skip_confirmation: true)
        visitor = create_agent!(home, "Live visitor", "teal")
        spare = create_agent!(home, "Spare visitor", "slate")
        return render json: { home: home.to_param, visitor: visitor.to_param, spare: spare.to_param }
      end

      home = Account.find_by!(name: "#{account.name} Guest home")
      visitor = home.agents.find_by!(name: "Live visitor")
      case params.fetch(:operation)
      when "join"
        account.guest_memberships.create!(agent: visitor, added_by: account.memberships.find_by!(role: "owner").user)
      when "leave"
        account.guest_memberships.find_by!(agent: visitor).destroy!
      when "delete"
        visitor.destroy!
      when "candidate_arrive"
        create_agent!(home, "New candidate", "blue")
      when "candidate_offline"
        home.agents.find_by!(name: "New candidate").update!(active: false)
      when "candidate_return"
        home.agents.find_by!(name: "New candidate").update!(active: true)
      when "candidate_bookkeeping"
        home.agents.find_by!(name: "New candidate").touch
      else
        return head :unprocessable_entity
      end
      head :ok
    end

    # Synthetic persisted state only; never registers a real Telegram webhook.
    def telegram_presentation_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      agent = account.agents.find(params.fetch(:agent_id))
      case params.fetch(:operation)
      when "prepare", "rename"
        username = params[:operation] == "prepare" ? "synthetic_bot" : "renamed_synthetic_bot"
        agent.update_columns(telegram_bot_username: username, telegram_bot_token: "SYNTHETIC-TEST-TOKEN")
        TelegramPresentation.refresh!(agent.id)
      when "subscribe"
        user = account.memberships.find_by!(role: "owner").user
        agent.telegram_subscriptions.create!(user: user, telegram_chat_id: agent.id, blocked: false)
      when "block"
        agent.telegram_subscriptions.first!.mark_blocked!
      when "bookkeeping"
        agent.telegram_subscriptions.first!.request_runtime_reset!
      when "group"
        agent.telegram_groups.create!(telegram_chat_id: -agent.id, title: "E2E group")
      else
        return head :unprocessable_entity
      end
      head :ok
    end

    # Persisted presentation only: never starts a runtime or provider sign-in.
    def provider_presentation_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      agent = account.agents.find(params.fetch(:agent_id))
      case params.fetch(:operation)
      when "prepare"
        agent.update!(runtime: "external", health_state: "healthy",
          model_id: "anthropic/claude-opus-4.6", provider_auth_modes: {},
          provider_connections: {})
      when "connect", "late"
        email = params[:operation] == "late" ? "late@example.invalid" : "remote@example.invalid"
        agent.update!(provider_auth_modes: { "anthropic" => "oauth_account" },
          provider_connections: { "anthropic" => { "status" => "connected", "email" => email, "plan" => "Synthetic" } })
      when "clear"
        agent.update!(provider_auth_modes: {}, provider_connections: {})
      when "bookkeeping"
        agent.update!(provider_connections: agent.provider_connections.deep_merge(
          "anthropic" => { "connected_at" => Time.current.iso8601 }))
      else
        return head :unprocessable_entity
      end
      head :ok
    end

    def tweet_stream_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      case params.fetch(:operation)
      when "enable", "enable_unfunded"
        Setting.instance.update!(field_tweets_enabled: true, field_tweets_site_monthly_usd_ceiling: 10,
          field_tweets_account_monthly_usd_ceiling: 1, field_tweets_daily_import_cap: 50,
          field_tweets_poll_minutes: 15)
        return head :ok if params[:operation] == "enable_unfunded"

        create_synthetic_tweet_funding!(account)
      when "fund"
        create_synthetic_tweet_funding!(account)
      when "unfund"
        account.service_connections.connected.where(label: "Synthetic tweet funding").last!.update!(status: "revoked")
      when "funding_bookkeeping"
        account.service_connections.find_by!(label: "Synthetic tweet funding").update!(comms_event_seq: 7)
      when "limits", "feature_off", "feature_on"
        attributes = case params[:operation]
        when "limits" then { field_tweets_daily_import_cap: 37, field_tweets_poll_minutes: 30 }
        when "feature_off" then { field_tweets_enabled: false }
        else { field_tweets_enabled: true }
        end
        Setting.instance.update!(attributes)
        # The isolated browser server has no queue worker. Producer/job enqueue
        # semantics are covered separately; execute the real fan-out job here.
        FieldTweets::RefreshSettingsJob.perform_now
      when "create"
        account.create_field_tweet_source!(handle: "example", own_monthly_usd_limit: 5)
      when "advance"
        account.field_tweet_source.update!(checkpoint_at: Time.current, last_success_at: Time.current)
      when "bookkeeping"
        account.field_tweet_source.update!(window_cursor: "hidden-browser-cursor", failure_count: 2)
      else
        return head :unprocessable_entity
      end
      head :ok
    end

    def create_synthetic_tweet_funding!(account)
      connection = account.service_connections.new(provider: "twitterapi_io", management_scope: "account_managed",
        credential_kind: "api_key", status: "connected", connected_by_user: account.users.first!,
        label: "Synthetic tweet funding", credential_fingerprint: SecureRandom.hex(16))
      connection.credential_payload_hash = { "api_key" => "synthetic-no-vendor-access" }
      connection.save!
    end
    private :create_synthetic_tweet_funding!

    def field_activity_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      case params.fetch(:operation)
      when "arrive"
        note = account.whiteboards.create!(name: "Live arrival", content: "Live note words")
        account.field_songs.create!(title: "Live song", instrumental: true,
          links: [ "https://example.invalid/live-song" ])
        account.field_tweets.create!(provider_tweet_id: "987654321", author_handle: "example",
          text: "Live tweet", posted_at: Time.current, fetched_at: Time.current,
          url: "https://x.com/example/status/987654321")
        render json: { note: note.to_param }
      when "delete"
        account.whiteboards.find(params.fetch(:note)).soft_delete!
        head :ok
      when "rename"
        account.whiteboards.find(params.fetch(:note)).update!(
          name: "Renamed live note", content: "Changed elsewhere")
        head :ok
      when "late"
        account.whiteboards.create!(name: "Live late arrival", content: "Live late words")
        head :ok
      when "chat"
        chat = account.chats.create!(title: "Unrelated Field test chat", model_id: "openrouter/auto")
        chat.messages.create!(role: "assistant", agent: account.agents.first!, content: "Unrelated chat activity")
        head :ok
      else
        head :unprocessable_entity
      end
    end

    def room_navigation_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      room = if params[:operation] == "create"
        account.rooms.create!(name: params.fetch(:name))
      else
        Room.resolve_for(account, params.fetch(:room))
      end
      case params[:operation]
      when "rename" then room.update!(name: params.fetch(:name))
      when "move" then room.move!(params.fetch(:direction).to_i)
      when "delete" then room.destroy!
      when "create" # The create above is itself the producer.
      else return head :unprocessable_entity
      end
      render json: { id: room.to_param }
    end

    def expired_subscription_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      if params[:operation] == "setup"
        user = account.users.find_by!(email_address: params.fetch(:email))
        other = Account.create!(name: "#{account.name} Other", account_type: :team)
        other.add_user!(user, role: "owner", skip_confirmation: true)
        private_account = Account.create!(name: "#{account.name} Inaccessible", account_type: :team)
        [ other, private_account ].each { |target| create_agent!(target, "#{target.name} Resident", "slate") }
        render json: { other: other.to_param, hidden: private_account.to_param }
        return
      end

      agent = account.agents.first!
      case params.fetch(:operation)
      when "expire"
        agent.record_provider_connection!("anthropic", status: "connected")
        agent.mark_provider_connection_status!("anthropic", "expired")
      when "reconnect"
        agent.record_provider_connection!("anthropic", status: "connected")
      when "api_key"
        agent.use_provider_auth_mode!("anthropic", "api_key")
      when "retire"
        agent.update!(runtime: "deprecated")
      when "remove"
        agent.destroy!
      else
        return head :unprocessable_entity
      end
      render json: { agent_name: agent.name }
    end

    # What the transcription endpoint returns besides the text: the recording, stored and signed.
    # Browser tests stub transcription itself (no speech-to-text provider in test) but send a
    # real signed id, so the composers keep their audio hold until the send has gone through.
    # Voice mode on for one account (#748): the account's own switch, a
    # placeholder transcription key so the mode counts as available, and a
    # standard voice on its residents so their replies are speakable. The e2e
    # refuses the voice session request and stubs speech audio in the browser,
    # so neither OpenAI nor ElevenLabs is reached.
    # speech_engine: "elevenlabs" puts the account on ElevenLabs (the site
    # offering the choice, a placeholder account key) so the stream path is
    # exercised; otherwise the account stays on Phonon, the default.
    def voice_mode_fixture
      account = Account.find(params.fetch(:account_id))
      account.update!(voice_mode_enabled: true, openai_api_key: "sk-e2e-voice-mode")
      if params[:speech_engine] == "elevenlabs"
        Setting.instance.update!(speech_engine_scope: "account_choice")
        account.update!(speech_engine: "elevenlabs", eleven_labs_api_key: "xi-e2e-placeholder")
      end
      # update_column: the voice_id validation asks ElevenLabs for its voice list
      # over the network, which CI has no key for and a test must not depend on.
      account.agents.active.find_each { |agent| agent.update_column(:voice_id, "TX3LPaxmHKxFdv7VOQHJ") }
      render json: { voice_mode: VoiceMode.status_for(account).to_h }
    end

    def audio_blob
      blob = ActiveStorage::Blob.create_and_upload!(
        io: Rails.root.join("test/fixtures/files/test_audio.webm").open,
        filename: "recording.webm",
        content_type: "audio/webm"
      )
      render json: { signed_id: blob.signed_id }
    end

    def song_card_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      song = account.field_songs.create!(title: "Hallelujah", artist: "Jeff Buckley",
        links: [ "https://youtu.be/y8AWFf7EAc4" ], lyrics: "A secret chord\nA second line",
        added_by: account.users.first!)
      gone = account.field_songs.create!(title: "Discarded secret",
        links: [ "https://youtu.be/y8AWFf7EAc4" ], lyrics: "discarded words")
      gone.discard!
      chat = account.chats.create!(title: "Song card conversation", model_id: "openrouter/auto")
      chat.messages.create!(role: "assistant", agent: account.agents.first!, content: <<~TEXT)
        This is the version I meant.

        [[song:#{song.to_param}]]

        This one is no longer here:

        [[song:#{gone.to_param}]]

        Example, not a card: `[[song:#{song.to_param}]]`

        ```text
        [[song:#{song.to_param}]]
        ```

            [[song:#{song.to_param}]]
      TEXT
      if params[:outside_offers]
        chat.messages.create!(role: "assistant", agent: account.agents.first!, content: <<~TEXT)
          An offer, not an addition to your Field.

          [[song:https://youtu.be/aqz-KE-bpKQ | Outside song | Example artist]]

          [[song:https://music.apple.com/us/album/example/123 | Apple offer | Example artist]]

          [[song:https://example.invalid/unsafe | Unsupported offer | Nobody]]

          [[song:https://youtu.be/aqz-KE-bpKQ | | Example artist]]
        TEXT
      end
      render json: {
        chat_url: account_chat_path(account, chat),
        song_url: account_field_song_path(account, song)
      }
    end

    # A recording that never became ready (failed), carrying meeting notes:
    # its notes must still be reachable from the Field viewer.
    def field_recording_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      audio = ActiveStorage::Blob.create_and_upload!(io: file_fixture_audio, filename: "standup.mp3", content_type: "audio/mpeg")
      recording = account.field_recordings.create!(title: params.fetch(:title, "Failed standup"), notes: params[:notes],
        transcript_source: params[:speakers_ready] ? "supplied" : "vendor",
        uploaded_by: account.users.first!, audio: audio)
      if params[:speakers_ready]
        # Synthetic supplied transcript: no transcriber, recognition or remote jobs.
        # `solo`: one speaker only, like a journal entry. `speakers`: how many
        # (default 2); `named`: how many of the first ones carry a name.
        count = params[:solo] ? 1 : params.fetch(:speakers, 2).to_i.clamp(1, 8)
        recording.store_supplied_transcript!(count.times.map { |i|
          { "spk" => "speaker_#{i}", "s" => nil, "t" => i.zero? ? "A local speaker's first words." : (i == 1 ? "Another local speaker replies." : "Another local speaker replies (#{i}).") }
        })
        recording.speakers.order(:position).first(params[:named].to_i).each_with_index do |speaker, i|
          speaker.name_as!(account.field_voices.create!(name: "Named person #{i + 1}"), by: account.users.first!)
        end
      else
        recording.update_columns(status: "failed", failure_reason: "The transcriber couldn't read this file.")
      end
      render json: { recording_param: recording.to_param }
    end

    # Synthetic stored state only: no voice service, recognition gate
    # overrides or real embeddings. Normal callbacks provide the hints.
    def field_voice_lifecycle_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      recording = account.field_recordings.find(params.fetch(:recording_param))
      speaker = recording.speakers.order(:position).first!
      if params[:operation] == "setup"
        voice = account.field_voices.create!(name: "Synthetic lifecycle voice")
        speaker.name_as!(voice, by: account.users.first!)
        return head :ok
      end

      voice = account.field_voices.kept.find_by!(name: "Synthetic lifecycle voice")
      raise ActiveRecord::RecordNotFound unless speaker.field_voice_id == voice.id

      case params.fetch(:operation)
      when "remember"
        voice.with_lock do
          generation = voice.print_generation + 1
          voice.update_columns(print_generation: generation)
          FieldVoiceprint.create!(account:, field_voice: voice, generation:,
            print: "synthetic-not-a-biometric-print", profile: "ecapa-synthetic", sample_digest: "synthetic",
            sample_count: 1, recording_count: 1, speech_ms: 12_000)
        end
      when "metadata"
        voice.voiceprint.update!(speech_ms: 21_000, sample_count: 2, recording_count: 2)
      else
        return head :unprocessable_entity
      end
      head :ok
    end

    def stone_fixture
      account = Account.find(params.fetch(:account_id))
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E ")

      chat = account.chats.create!(title: "Private stone source", model_id: "openrouter/auto")
      author = account.users.first!
      html = <<~HTML
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Stone comparison</title>
        <style>body{font-family:system-ui;padding:24px;background:#faf9f6;color:#252422}table{border-collapse:collapse;width:100%}td,th{padding:16px;border:1px solid #ddd}svg{max-width:100%}</style>
        </head><body><h1>Two ways to explain an idea</h1>
        <svg viewBox="0 0 500 100" role="img" aria-label="A simple comparison"><rect x="0" y="10" width="180" height="70" rx="12" fill="#b3a1cf"></rect><rect x="220" y="10" width="280" height="70" rx="12" fill="#91b6a2"></rect></svg>
        <table><thead><tr><th>Conversation</th><th>Stone</th></tr></thead><tbody><tr><td>Develop the idea together</td><td>See its shape at a glance</td></tr></tbody></table>
        <details><summary>Why both?</summary><p>The page supports the conversation, not the other way round.</p></details></body></html>
      HTML
      stone = Stone.publish!(chat: chat, title: "A first stone", html: html, author: author, public: true)
      revision = stone.latest_revision
      message = chat.messages.create!(content: "Compare these approaches.", role: "user", user: author)
      message.stone_revisions << revision
      if params[:hostile]
        # Deliberately bypass upload validation in this test-only fixture to
        # exercise the independent browser boundary against compromised storage.
        hostile = <<~HTML
          <!doctype html><h1>Hostile storage fixture</h1>
          <script>document.body.dataset.scriptRan="yes";fetch("/login");top.location="/login";</script>
          <img src="/login?stone_probe=img" onerror="document.body.dataset.eventRan='yes'">
          <style>body{background-image:url('/login?stone_probe=css')}</style>
          <iframe src="/login?stone_probe=frame"></iframe>
          <form action="/login?stone_probe=form"><button>Attempt submit</button></form>
          <a href="/login?stone_probe=top" target="_top">Attempt escape</a>
        HTML
        blob = ActiveStorage::Blob.create_and_upload!(
          io: StringIO.new(hostile), filename: "hostile.html", content_type: "text/html", identify: false)
        revision.html_attachment.update_column(:blob_id, blob.id)
      else
        stone.revise!(title: "A revised stone", html: html.sub("at a glance", "side by side"),
          author: author, public: true, base_revision_id: revision.to_param)
      end
      render json: {
        url: stone_revision_path(stone.public_token, 1),
        content_url: stone_revision_content_path(stone.public_token, 1),
        chat_url: account_chat_path(account, chat),
        cookie_name: Rails.application.config.session_options[:key]
      }
    end

    def setup
      run_id = params.fetch(:run_id)
      cleanup_run(run_id)
      # Parallel browser fixtures create several synthetic accounts each. Admission
      # policy is tested separately, after the ordinary browser project finishes.
      Setting.instance.update!(allow_agents: true, allow_chats: true, max_accounts: 1000)

      primary_user = create_user!("e2e-#{run_id}-primary@example.com")
      if params[:direct_tag_profile]
        primary_user.profile.update!(first_name: "TagReader", last_name: "Example")
      end
      secondary_user = create_user!("e2e-#{run_id}-secondary@example.com")
      admin_user = create_user!("e2e-#{run_id}-admin@example.com", site_admin: true)
      # Colleagues: what the account plan backfill gives an account like this
      # (several members, residents on the house with sub-agents).
      account = Account.create!(name: "E2E #{run_id} Team", account_type: :team, granted_plan: "colleagues")
      account.add_user!(primary_user, role: "owner", skip_confirmation: true) unless params[:single_account]
      account.add_user!(secondary_user, role: "member", skip_confirmation: true)
      if params[:admin_account_list]
        12.times do |index|
          Account.create!(name: "E2E #{run_id} Browse #{index.to_s.rjust(2, '0')}", account_type: :team)
        end
        account.update!(name: "E2E #{run_id} #{"LongAccountName" * 12}")
      end
      account.update!(use_system_ai_credentials: false, openrouter_api_key: "test-only-router") if params[:resident_credentials]
      account.whiteboards.create!(name: "E2E Whiteboard", content: "# E2E Whiteboard")

      agents = [
        create_agent!(account, "E2E Researcher", "slate"),
        create_agent!(account, "E2E Critic", "teal"),
        create_agent!(account, "E2E Paused Fork", "zinc", paused: true),
        create_agent!(account, "E2E Inactive Fork", "gray", active: false)
      ]
      agents.each { |agent| agent.update_columns(runtime: "deprecated") } if params[:deprecated]
      if params[:subagent_settings]
        account.update!(use_system_ai_credentials: false, openrouter_api_key: "test-only-router", openai_api_key: "test-only-openai")
        agents.first.update!(model_id: "anthropic/claude-opus-5.5", provider_auth_modes: { "anthropic" => "oauth_account" },
                             provider_connections: { "anthropic" => { "status" => "connected" } })
      end
      if params[:reflexes]
        clock = agents.first.reflexes.create!(name: "Check the clock", shape: "Does the post state the time of day?",
          reminder: "The time in the hook is the clock; the conversation's time is not.")
        agents.first.reflexes.create!(name: "Old habit", shape: "Does the post apologise?",
          reminder: "Say what happened instead.").discard
        chat = account.chats.create!(title: "Reflex session", model_id: "openrouter/auto")
        interaction = AgentRuntimeInteraction.create!(agent: agents.first, chat: chat, trigger_kind: "conversation",
          started_at: Time.current)
        post = chat.messages.create!(role: "assistant", agent: agents.first, runtime_interaction: interaction,
          content: "It is a quarter to four, so the deploy can go out before five.")
        clock.judgments.create!(message: post, score: 0.93, offered: true)
      end
      # Where each resident runs (Settings -> Advanced): the first on the
      # main server, the second on a synthetic, never-contacted Hetzner VM.
      if params[:hosting_location]
        agents.first.update_columns(health_state: "healthy", last_health_check_at: Time.current)
        placement = AgentPlacement.create!(agent: agents.second, backend: "hetzner_cloud", state: "ready",
          location: "fsn1", provider_server_id: 900_000_000 + rand(99_999_999))
        CloudProcurementOperation.create!(agent_placement: placement, requested_by: admin_user,
          public_id: SecureRandom.hex(4), approval_reference: "e2e", location: "fsn1", server_type: "cx23",
          image_id: 1, ssh_key_ids: [ 1 ], provider_name: "e2e-#{run_id}-resident", state: "provisioned")
      end
      if params[:missing_resident_credentials]
        account.update!(use_system_ai_credentials: false)
        agents.first.update!(health_state: "healthy", birth_committed_at: Time.current,
          orientation_last_error: "Synthetic raw provider exception", orientation_last_error_at: Time.current)
      end
      # Who sees what on a resident's Settings and Hosting tabs: a Claude
      # resident (so the clamping block renders) that the house marked
      # unhealthy, and a healthy one that should show no status line.
      if params[:hosting_visibility]
        agents.first.update_columns(model_id: "anthropic/claude-opus-5.5", health_state: "unhealthy",
          sandbox_last_error: "Synthetic: container exited (code 137)", sandbox_last_error_at: Time.current)
        agents.second.update_columns(health_state: "healthy", last_health_check_at: Time.current)
      end
      if params[:costs].in?(%w[mixed unpriced])
        2.times do
          AgentRuntimeInteraction.create!(agent: agents.second, trigger_kind: "wake", started_at: Time.current,
            model: "future-unpriced-model", telemetry_schema_version: 1, usage_scope: "trigger",
            usage_complete: true, uncached_input_tokens: 1_000, cache_creation_input_tokens: 0,
            cache_read_input_tokens: 0, output_tokens: 100)
        end
        if params[:costs] == "mixed"
          AgentRuntimeInteraction.create!(agent: agents.first, trigger_kind: "wake", started_at: Time.current,
            provider: "openai", model: "gpt-6-astra", telemetry_schema_version: 1, usage_scope: "trigger",
            usage_complete: true, uncached_input_tokens: 1_000_000, cache_creation_input_tokens: 0,
            cache_read_input_tokens: 1_000_000, output_tokens: 1_000_000)
        end
      end
      if params[:busy_house_orientation]
        resident = agents.first
        resident.update!(model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID, health_state: "healthy",
          birth_committed_at: Time.current, orientation_requested_at: Time.current)
        grant = HouseInferenceGrant.create!(agent: resident, user: primary_user)
        grant.house_inference_calls.create!(month: HouseInference::Offering.month,
          model_id: resident.model_id, provider_route: "fireworks/us", charge_usd: 0.75)
      end
      if params[:resident_dashboard]
        resident = agents.first
        resident.update_columns(model_id: "anthropic/claude-opus-4.6", health_state: "healthy",
          provider_auth_modes: { "anthropic" => "oauth_account" }, provider_connections: { "anthropic" => { "status" => "connected" } },
          journal_entry_stats: { count: 27, status: "measured", measured_at: Time.current.iso8601 },
          journal_stats_requested_at: Time.current,
          storage_usage: { status: "measured", bytes: 1073741824, measured_at: Time.current.iso8601 })
        connection = account.service_connections.create!(provider: "github", connected_by_user: primary_user,
          management_scope: "personal", credential_kind: "token", credential_metadata: { "repository" => "example/dashboard" })
        resident.agent_service_accesses.create!(service_connection: connection, enabled: true)
        conversation = account.chats.create!(model_id: "openrouter/auto", title: "Dashboard activity")
        subscription = resident.telegram_subscriptions.create!(user: primary_user, telegram_chat_id: 123)
        14.times do |offset|
          conversation.messages.create!(agent: resident, role: "assistant", content: "Recorded post #{offset}", created_at: offset.days.ago)
          subscription.telegram_messages.create!(role: "assistant", text: "Recorded Telegram post #{offset}", sent_at: offset.days.ago, telegram_message_id: offset + 1) if offset.even?
          AgentRuntimeInteraction.create!(agent: resident, trigger_kind: %w[wake memory_aggregation_daily conversation][offset % 3], started_at: offset.days.ago)
        end
      end

      # What woke a resident (AgentWakeSourceReport): priced runs of each kind,
      # one on a subscription and one with no price.
      if params[:wake_sources]
        resident = agents.first
        room = account.chats.create!(model_id: "openrouter/auto", title: "Wake sources")
        usage = { telemetry_schema_version: 1, usage_scope: "trigger", usage_complete: true, provider: "anthropic",
                  model: "claude-sonnet-5", uncached_input_tokens: 40_000, cache_creation_input_tokens: 0,
                  cache_read_input_tokens: 0, output_tokens: 2_000 }
        [
          [ "conversation", [ "human" ] ], [ "conversation", [ "human" ] ], [ "telegram", [] ],
          [ "conversation", [ "peer" ] ], [ "wake", [] ], [ "wake", [] ], [ "conversation", [ "scheduled" ] ],
          [ "memory_aggregation_daily", [] ], [ "conversation", [ "peer", "human" ] ], [ "conversation", [] ]
        ].each_with_index do |(trigger_kind, kinds), index|
          AgentRuntimeInteraction.create!(agent: resident, chat: (room if trigger_kind == "conversation"),
            trigger_kind: trigger_kind, wake_source_kinds: kinds, started_at: (index + 1).hours.ago, **usage)
        end
        AgentRuntimeInteraction.create!(agent: resident, chat: room, trigger_kind: "conversation", wake_source_kinds: [ "scheduled" ],
          started_at: 30.minutes.ago, provider_auth_mode: "oauth_account", **usage)
        AgentRuntimeInteraction.create!(agent: resident, trigger_kind: "wake", started_at: 20.minutes.ago,
          **usage.merge(model: "future-model"))
      end

      if params[:integrations]
        account.service_connections.create!(provider: "dropbox", connected_by_user: primary_user,
          external_subject_id: "synthetic-shared-#{run_id}", external_identity: "team@example.com",
          label: "Team files", management_scope: "account_managed", credential_kind: "oauth2",
          credential_metadata: { "credential_strategy" => "static" })
        account.service_connections.create!(provider: "github", connected_by_user: secondary_user,
          label: "member/project", management_scope: "personal", credential_kind: "token",
          credential_metadata: { "repository" => "member/project" })
      end

      # A busy settings page, entirely synthetic: no payloads, network calls or
      # provider credentials. Keep the ordinary integrations fixture small.
      if params[:busy_integrations]
        agents << create_agent!(account, "E2E Archivist", "amber")
        agents << create_agent!(account, "E2E Gardener", "violet")
        17.times do |index|
          provider = index.even? ? "dropbox" : "cloudflare"
          connection = account.service_connections.create!(provider: provider, connected_by_user: primary_user,
            external_subject_id: "synthetic-busy-#{run_id}-#{index}",
            label: "#{index.even? ? "Project files" : "Project DNS"} #{index + 1}",
            management_scope: "account_managed", credential_kind: index.even? ? "oauth2" : "token",
            credential_metadata: { "credential_strategy" => "static" })
          agents.select(&:active?).each_with_index do |agent, resident_index|
            connection.agent_service_accesses.find_or_initialize_by(agent: agent).update!(
              enabled: (index + resident_index).even?)
          end
        end
        shared = account.service_connections.find_by!(label: "Team files")
        agents.select(&:active?).each do |agent|
          shared.agent_service_accesses.find_or_initialize_by(agent: agent).update!(enabled: true)
        end
      end

      telegram_fixtures(account, primary_user) if params[:telegram]
      whatsapp = whatsapp_fixture(account, primary_user) if params[:whatsapp]
      if params[:connection_names]
        %w[447700900123 447700900456].each do |subject|
          fixture = whatsapp_fixture(account, primary_user)
          account.service_connections.find_by_public_id!(fixture[:id]).update!(
            status: "connected", label: "WhatsApp", external_subject_id: subject, external_identity: "Sam"
          )
        end
      end

      github_imports = github_import_fixtures(account, primary_user, run_id) if params[:github_resident_onboarding]

      render json: {
        run_id: run_id,
        password: PASSWORD,
        account_id: account.id,
        account_chats_path: account_chats_path(account),
        account_param: account.to_param,
        empty_account_id: primary_user.personal_account.id,
        primary_user: user_json(primary_user),
        secondary_user: user_json(secondary_user),
        admin_user: user_json(admin_user),
        **(github_imports || {}),
        **(whatsapp ? { whatsapp: whatsapp } : {}),
        agents: agents.map { |agent|
          { id: agent.to_param, name: agent.name, edit_url: edit_account_agent_path(account, agent) }
        }
      }
    end

    def assistant_message
      chat = Chat.find(params.fetch(:chat_id))
      agent = chat.agents.first || chat.account.agents.active.first
      message = chat.messages.create!(
        role: "assistant",
        agent: agent,
        content: params.fetch(:content),
        thinking: params[:thinking],
        streaming: false,
        runtime_interaction: params[:runtime_run_id] && chat.agent_runtime_interactions.find_by!(run_id: params[:runtime_run_id]),
        created_at: Time.current - params.fetch(:seconds_ago, 0).to_i.clamp(0, 3600).seconds
      )
      if params[:attach_image]
        message.attachments.attach(
          io: Rails.root.join("test/fixtures/files/test_image.png").open,
          filename: "agent-generated-image.png",
          content_type: "image/png"
        )
      end
      if params[:attach_second_image]
        message.attachments.attach(
          io: Rails.root.join("test/fixtures/files/test_photo.jpg").open,
          filename: "second-image.jpg",
          content_type: "image/jpeg"
        )
      end
      if params[:reply_attention_email]
        user = chat.account.users.find_by!(email_address: params[:reply_attention_email])
        chat.with_lock { ReplyExpectation.record!(message: message, user: user, score: 0.99) }
        message.update_column(:reply_attention_pending, false)
      end

      render json: { message_id: message.to_param }
    end

    # Synthetic lifecycle fixture only; never invokes a runtime or provider.
    def runtime_activity
      chat = Chat.find(params.fetch(:chat_id))
      agent = chat.agents.first!
      agent.update!(share_working_narration: false) if params[:hide_helpers]
      run = if params[:runtime_run_id]
        chat.agent_runtime_interactions.find_by!(run_id: params[:runtime_run_id])
      else
        AgentRuntimeInteraction.reserve!(agent: agent, chat: chat).tap do |interaction|
          interaction.claim_dispatch!
          interaction.activity_configuration!
        end
      end
      if params[:silence_seconds]
        run.update!(started_at: params[:silence_seconds].to_i.clamp(0, 3600).seconds.ago)
      end
      if params[:post_update]
        chat.messages.create!(agent: agent, role: "assistant", content: "Synthetic progress update.")
      end
      attempt = run.agent_runtime_attempts.first
      attempt_id = attempt&.attempt_id || SecureRandom.uuid
      seq = attempt&.last_seq || 0
      events = if params[:complete]
        unless params[:quiet_complete]
          chat.messages.create!(agent: agent, role: "assistant", content: "Synthetic work is complete.", runtime_interaction: run)
        end
        [ { "seq" => seq + 1, "type" => "supervisor.finished", "data" => { "outcome" => "completed" } } ]
      elsif attempt.nil?
        [
          { "seq" => 1, "type" => "attempt.started", "data" => { "narration_capability" => params[:narration] ? "supported" : "unsupported" } },
          { "seq" => 2, "type" => "turn.started", "data" => {} },
          { "seq" => 3, "type" => "tool.started", "data" => { "category" => "command", "operation_id" => "synthetic-command", "command_preview" => "grep -n runtime app/services/agent_dispatch.rb" } }
        ]
      else
        []
      end
      if params[:narration] && attempt.nil? && !params[:complete]
        events << { "seq" => 4, "type" => "commentary.completed", "data" => { "text" => "Checking the runtime configuration." } }
      end
      next_seq = [ seq, *events.map { |event| event["seq"] } ].max
      if params[:helper_status]
        count = params.fetch(:helper_count, 1).to_i.clamp(1, 40)
        count.times do |index|
          events << { "seq" => next_seq += 1, "type" => "agent.status_changed", "data" => {
            "parent_process_id" => "synthetic-parent", "child_process_id" => "synthetic-child-#{index}",
            "agent_nickname" => "Helper #{index + 1}", "model" => "synthetic-model",
            "status" => params[:helper_status]
          } }
        end
      end
      events << { "seq" => next_seq += 1, "type" => "stream.gap", "data" => {} } if params[:stream_gap]
      events << { "seq" => next_seq + 1, "type" => "heartbeat", "data" => {} } if events.empty?
      RuntimeActivityIngestion.new(run, {
        "schema_version" => 1, "run_id" => run.run_id, "attempt_id" => attempt_id,
        "attempt_number" => 1, "events" => events
      }).call
      run.agent_runtime_attempts.last.update!(last_report_at: 31.seconds.ago) if params[:stale_report]
      render json: { runtime_run_id: run.run_id }
    end

    # Build a deterministic conversation without involving an LLM. This gives
    # browser tests enough history to cross the 30-message pagination boundary
    # while keeping the fixture cheap and repeatable.
    def conversation_fixture
      account = Account.find(params.fetch(:account_id))
      count = params.fetch(:count, 65).to_i.clamp(0, 200)
      prefix = params.fetch(:prefix, "History message").to_s.first(80)
      user = account.users.order(:id).first!
      agents = account.agents.active.order(:id).first(params.fetch(:resident_count, 2).to_i.clamp(1, 2))
      # Unseated residents for lists that must scroll (Manage residents on a phone).
      if account.name.start_with?("E2E ")
        params.fetch(:extra_residents, 0).to_i.clamp(0, 20).times do |index|
          create_agent!(account, "E2E Extra #{index.to_s.rjust(2, "0")}", "blue")
        end
      end

      chat = account.chats.new(
        model_id: "openrouter/auto",
        manual_responses: true,
        title: params.key?(:title) ? params[:title].presence : "E2E long conversation"
      )
      chat.agents = agents
      chat.save!

      messages = count.times.map do |index|
        chat.messages.create!(
          role: "user",
          user: user,
          content: "#{prefix} #{index.to_s.rjust(3, "0")}",
          created_at: Time.current - params.fetch(:seconds_ago, 0).to_i.clamp(0, 3600).seconds
        )
      end

      if params[:diagnostics]
        chat.messages.create!(role: "assistant", agent: agents.first, content: "Synthetic reply", input_tokens: 120, output_tokens: 30)
        [ [ "api_key", 500, 1, 2.hours.ago ], [ "oauth_account", 200, 0, 1.hour.ago ] ].each do |mode, status, code, time|
          AgentRuntimeInteraction.create!(agent: agents.first, chat: chat, trigger_kind: "conversation",
            session_id: "diagnostic-#{chat.id}", started_at: time, finished_at: time + 1.minute,
            provider_auth_mode: mode, transport_status: status, runtime_returncode: code,
            runtime_status: code.zero? ? "ok" : "error")
        end
      end

      render json: {
        chat_id: chat.to_param,
        # This controller is available only on the owned test backend. The
        # synthetic resident key exercises the actual post API, never a provider.
        resident_api_key: params[:resident_api_key] ? ApiKey.generate_for(user, name: "E2E rich message", agent: agents.first).raw_token : nil,
        message_count: messages.length,
        first_message: messages.first&.content,
        last_message: messages.last&.content
      }
    end

    # A resident's commitment in a conversation, through the model's own
    # callbacks so the sidebar hears about it the way it does in production.
    # "deliver" writes the end state the sweep leaves when the wake's run
    # ended ok; the sweep itself (message, wake) is covered by its own tests.
    def commitment_fixture
      case params.fetch(:op)
      when "create"
        chat = Chat.find(params.fetch(:chat_id))
        agent = chat.agents.order(:id).first!
        commitment = Commitment.create!(agent: agent, source_chat: chat, text: "E2E come back #{SecureRandom.hex(4)}",
          summary: "Come back to this", due_at: 2.days.from_now)
        render json: { commitment_id: commitment.id, resident_name: agent.name }
      when "cancel"
        commitment = Commitment.find(params.fetch(:commitment_id))
        commitment.cancel!(by: commitment.account.users.order(:id).first!)
        head :no_content
      when "deliver"
        commitment = Commitment.find(params.fetch(:commitment_id))
        now = Time.current
        commitment.update!(status: "activated", activated_at: now, wake_state: "delivered", delivered_at: now)
        head :no_content
      else
        head :unprocessable_entity
      end
    end

    # Append a burst through the normal persistence/broadcast path. A small
    # optional delay lets tests overlap broadcasts with Inertia reloads and
    # ActionCable resubscriptions instead of only testing a single quiet update.
    def append_messages
      chat = Chat.find(params.fetch(:chat_id))
      count = params.fetch(:count, 1).to_i.clamp(1, 50)
      delay_ms = params.fetch(:delay_ms, 0).to_i.clamp(0, 200)
      prefix = params.fetch(:prefix, "Live message").to_s.first(80)
      user = chat.account.users.order(:id).first!

      messages = count.times.map do |index|
        message = chat.messages.create!(
          role: "user",
          user: user,
          content: "#{prefix} #{index.to_s.rjust(3, "0")}"
        )
        sleep(delay_ms / 1000.0) if delay_ms.positive? && index < count - 1
        message
      end

      render json: {
        messages: messages.map { |message| { id: message.to_param, content: message.content } }
      }
    end

    # The write GenerateTitleJob makes, through the normal broadcast path, so a
    # test can watch an open conversation's header pick up a title.
    def title_chat
      chat = Chat.find(params.fetch(:chat_id))
      chat.update!(title: params.fetch(:title).to_s.first(80))
      render json: { chat_id: chat.to_param, title: chat.title }
    end

    def invitation_url
      membership = Membership.joins(:user)
        .where(users: { email_address: params.fetch(:email) })
        .order(created_at: :desc)
        .first!

      render json: {
        url: email_confirmation_path(token: membership.confirmation_token_for_url)
      }
    end

    def ownership_transfer_fixture
      run_id = params.fetch(:run_id)
      sender = User.find_by!(email_address: "e2e-#{run_id}-primary@example.com")
      recipient_email = params.fetch(:recipient_email)
      account = if params[:account_name].present?
        Account.create!(name: "E2E #{run_id} #{params[:account_name]}", account_type: :team, granted_plan: "colleagues").tap do |acc|
          acc.add_user!(sender, role: "owner", skip_confirmation: true)
        end
      else
        Account.find(params.fetch(:account_id))
      end
      raise ActiveRecord::RecordNotFound unless account.name.start_with?("E2E #{run_id}")

      transfer = AccountOwnershipTransfer.issue!(
        account: account,
        initiated_by: sender,
        recipient_email: recipient_email
      )

      render json: {
        account_id: account.id,
        account_param: account.to_param,
        account_name: account.name,
        offer_id: transfer.to_param,
        offer_version: transfer.offer_version,
        url: ownership_transfer_path(anchor: "token=#{transfer.token_for_url}")
      }
    end

    def state
      run_id = params.fetch(:run_id)
      account = params[:account_id].present? ? Account.find(params[:account_id]) : Account.find_by!(name: "E2E #{run_id} Team")
      primary_user = User.find_by!(email_address: "e2e-#{run_id}-primary@example.com")

      render json: {
        account: {
          id: account.id,
          account_type: account.account_type,
          disabled: account.disabled?,
          active: account.active?,
          use_system_ai_credentials: account.use_system_ai_credentials?,
          members: account.memberships.includes(:user).map { |membership|
            {
              email: membership.user.email_address,
              role: membership.role,
              confirmed: membership.confirmed?
            }
          },
          chats: account.chats.includes(:agents).order(created_at: :desc).map { |chat|
            {
              id: chat.to_param,
              manual_responses: chat.manual_responses?,
              web_access: chat.web_access?,
              agent_names: chat.agents.map(&:name)
            }
          }
        },
        primary_user: {
          first_name: primary_user.first_name,
          last_name: primary_user.last_name,
          full_name: primary_user.full_name,
          timezone: primary_user.timezone,
          avatar_attached: primary_user.profile.avatar.attached?
        },
        agents: account.agents.map { |agent|
          {
            id: agent.to_param,
            name: agent.name,
            system_prompt: agent.system_prompt,
            paused: agent.paused?,
            refinement_threshold: agent.refinement_threshold,
            heartbeat_wakes_per_day: agent.heartbeat_wakes_per_day
          }
        },
        # The phone request a WhatsApp connector would have been sent in the
        # signed pair_phone command (the browser test plays the connector,
        # and its code event must name the request it answers).
        whatsapp: account.service_connections.where(provider: "whatsapp").order(:id).last&.then { |connection|
          { id: connection.public_id, phone_request: connection.phone_pairing_state["request"] }
        }
      }
    end

    def cleanup
      cleanup_run(params.fetch(:run_id))
      head :no_content
    end

    private

    # Three Telegram connections owned by the primary user, with no connector
    # behind them: one showing a QR code, one asking for the two-step
    # password, and one signed in with a few chats.
    def telegram_fixtures(account, user)
      adapter = Services::Definition.fetch("telegram").adapter
      create = lambda do |label, **attributes|
        result = adapter.connection_attributes(credentials: {}, user: user)
        account.service_connections.create!(
          connected_by_user: user, provider: "telegram", management_scope: "personal", label: label,
          credential_kind: result[:credential_kind], credential_fingerprint: result[:credential_fingerprint],
          credential_metadata: result[:credential_metadata], credential_payload_hash: result[:credential_payload],
          login_generation: 1, **attributes
        )
      end
      now = Time.current
      create.call("Telegram sign-in", status: "pairing",
        pairing_qr: "tg://login?token=e2e-#{SecureRandom.hex(16)}",
        pairing_qr_issued_at: now, pairing_qr_expires_at: now + 5.minutes)
      create.call("Telegram password", status: "pairing",
        connector_state: { "login" => { "step" => "password", "hint" => "the usual one" } })
      connected = create.call("Telegram account", status: "connected",
        external_subject_id: "e2e-telegram-#{SecureRandom.hex(6)}", external_identity: "Ada Example (@ada_example)",
        connector_state: { "availability" => { "state" => "backlogged", "reason" => "6,000 events waiting" } })
      [ [ "user:1", "direct", true ], [ "chat:2", "group", true ], [ "channel:3", "broadcast", false ] ].each do |chat_id, kind, synced|
        connected.comms_chats.create!(provider_chat_id: chat_id, kind: kind, name: "E2E #{kind}",
          sync_state: synced ? { "synced" => true } : { "synced" => false, "reason" => "broadcast_channel" })
      end
    end

    # A WhatsApp connection owned by the primary user, waiting to pair, with no
    # connector behind it. The test gets the callback secret so it can sign
    # the connector's events itself and post them to the real events endpoint.
    def whatsapp_fixture(account, user)
      result = Services::Definition.fetch("whatsapp").adapter.connection_attributes(credentials: {}, user: user)
      connection = account.service_connections.create!(
        connected_by_user: user, provider: "whatsapp", management_scope: "personal", status: "pairing",
        label: result[:label], credential_kind: result[:credential_kind],
        credential_fingerprint: result[:credential_fingerprint], credential_metadata: result[:credential_metadata],
        credential_payload_hash: result[:credential_payload]
      )
      { id: connection.public_id, callback_secret: result[:credential_payload]["callback_secret"] }
    end

    def github_import_fixtures(account, user, run_id)
      connection = account.service_connections.create!(
        provider: "github", connected_by_user: user, status: "connected",
        external_subject_id: "example-identity", external_identity: "example-user",
        label: "example-org/example-home", management_scope: "personal",
        credential_kind: "token",
        credential_fingerprint: Services::GithubTokenAdapter.fingerprint("github_pat_EXAMPLE_NOT_A_REAL_TOKEN"),
        credential_payload_hash: { "token" => "github_pat_EXAMPLE_NOT_A_REAL_TOKEN" },
        credential_metadata: {
          "repository" => "example-org/example-home", "repository_id" => "123456",
          "default_branch" => "main", "token_kind" => "fine_grained",
          "oauth_scopes" => nil, "authority_source" => "token_format"
        }
      )
      attributes = {
        account: account, requested_by: user, service_connection: connection,
        name: "Example resident", model_id: HouseInference::Offering::DEEPSEEK_MODEL_ID,
        repository: "example-org/example-home", repository_id: "123456", branch: "main",
        commit_sha: "0123456789abcdef0123456789abcdef01234567",
        portable_home_id: "example-#{run_id}",
        credential_fingerprint: connection.credential_fingerprint,
        token_metadata: connection.credential_metadata.slice("token_kind", "oauth_scopes", "authority_source")
      }
      pending = GithubResidentImport.create!(attributes)
      failed = GithubResidentImport.create!(attributes.merge(
        name: "Example failed import", portable_home_id: "example-failed-#{run_id}",
        status: "failed", last_error: "Synthetic setup failure; no real repository or runtime was contacted."
      ))
      waiting_trust = GithubResidentImport.create!(attributes.merge(
        name: "Example awaiting runtime trust", portable_home_id: "example-trust-#{run_id}",
        status: "needs_runtime_trust", approved_by: user, approved_at: Time.current,
        approved_commit_sha: attributes[:commit_sha],
        observed_branch_sha_at_approval: attributes[:commit_sha],
        approved_credential_fingerprint: connection.credential_fingerprint,
        approved_image: "example-runtime:synthetic"
      ))
      standard_attributes = attributes.merge(
        name: "Example standard sync", portable_home_id: "example-standard-#{run_id}",
        sync_strategy: "standard",
        sync_configuration: {
          "auto_commit_paths" => [ "journals", "notes" ],
          "append_only_paths" => [ "journals" ], "allow_destructive_paths" => []
        }
      )
      standard = GithubResidentImport.create!(standard_attributes) if params[:standard_home_sync]
      if standard
        ready_attributes = standard_attributes.merge(
          status: "ready", approved_by: user, approved_at: Time.current,
          approved_commit_sha: attributes[:commit_sha],
          observed_branch_sha_at_approval: attributes[:commit_sha],
          approved_credential_fingerprint: connection.credential_fingerprint,
          approved_image: "example-runtime:synthetic"
        )
        conflict_health = {
          "state" => "needs_attention", "checked_at" => Time.current.iso8601,
          "last_success_at" => 2.hours.ago.iso8601, "reason_code" => "merge_conflict",
          "rescue_ref" => "rescue/synthetic/20261006T100000000000Z-abcdef012345", "rescue_status" => "pushed"
        }
        conflict = GithubResidentImport.create!(ready_attributes.merge(
          name: "Example sync conflict", portable_home_id: "example-conflict-#{run_id}",
          sync_health: conflict_health
        ))
        rescue_failed = GithubResidentImport.create!(ready_attributes.merge(
          name: "Example rescue failure", portable_home_id: "example-rescue-failed-#{run_id}",
          sync_health: conflict_health.merge("rescue_status" => "failed")
        ))
        dirty = GithubResidentImport.create!(ready_attributes.merge(
          name: "Example blocked sync", portable_home_id: "example-dirty-#{run_id}"
        ))
        dirty.record_sync_health!({
          "state" => "blocked", "reason_code" => "dirty_worktree", "checked_at" => Time.current.iso8601,
          "blocking_paths" => [ "memory/weekly journals/été.md", "<img src=x onerror=alert(1)>.md", "memory/#{"long-" * 70}.md" ],
          "blocking_paths_truncated" => true
        })
        stale = GithubResidentImport.create!(ready_attributes.merge(
          name: "Example stale sync", portable_home_id: "example-stale-#{run_id}",
          sync_configuration: {},
          sync_health: {
            "state" => "ok", "checked_at" => 2.days.ago.iso8601,
            "last_success_at" => 2.days.ago.iso8601, "reason_code" => "synced", "rescue_status" => "not_needed"
          }
        ))
      end
      base = "/accounts/#{account.to_param}/github_resident_imports"
      { github_import_url: "#{base}/#{pending.to_param}", github_import_new_url: "#{base}/new",
        github_import_failed_url: "#{base}/#{failed.to_param}",
        github_import_trust_url: "#{base}/#{waiting_trust.to_param}",
        **(standard ? {
          standard_sync_review_url: "#{base}/#{standard.to_param}",
          standard_sync_conflict_url: "#{base}/#{conflict.to_param}",
          standard_sync_rescue_failed_url: "#{base}/#{rescue_failed.to_param}",
          standard_sync_dirty_url: "#{base}/#{dirty.to_param}",
          standard_sync_stale_url: "#{base}/#{stale.to_param}"
        } : {}) }
    end

    def ensure_test_environment
      head :not_found unless Rails.env.test?
    end

    def file_fixture_audio
      StringIO.new(File.binread(Rails.root.join("test/fixtures/files/test_audio.mp3")))
    end

    def cleanup_run(run_id)
      users = User.where("email_address LIKE ?", "e2e-#{run_id}-%@example.com")
      member_account_ids = Membership.where(user_id: users.select(:id)).select(:account_id)
      accounts = Account.where("accounts.name LIKE ?", "E2E #{run_id}%")
        .or(Account.where(id: member_account_ids))

      accounts.includes(:agents).find_each do |account|
        account.agents.each do |agent|
          next if agent.container_name.blank?
          Agents::Sandbox.new(agent).remove!(delete_volume: true)
        end
      end

      grants = HouseInferenceGrant.where(user: users)
      HouseInferenceCall.where(house_inference_grant: grants).delete_all
      grants.delete_all
      agent_ids = accounts.joins(:agents).select("agents.id")
      Agent.where(id: agent_ids).update_all(outbound_api_key_id: nil, outbound_api_token: nil)
      ApiKey.where(agent_id: agent_ids).destroy_all
      AuditLog.where(account: accounts).or(AuditLog.where(user: users)).destroy_all
      Session.where(user: users).destroy_all
      GithubResidentImport.where(account: accounts).destroy_all
      # Purchases are history and block a placement's destroy; synthetic ones go.
      CloudProcurementOperation.where(agent_placement: AgentPlacement.where(agent_id: agent_ids)).delete_all
      connections = ServiceConnection.where(account_id: accounts.select(:id))
      CommsMessage.where(service_connection: connections).delete_all
      CommsChat.where(service_connection: connections).delete_all
      Commitment.where(account_id: accounts.select(:id)).delete_all
      accounts.find_each(&:destroy!)
      users.find_each(&:destroy!)
    end

    def create_user!(email, site_admin: false)
      User.create!(email_address: email, password: PASSWORD, password_confirmation: PASSWORD, is_site_admin: site_admin).tap do |user|
        user.memberships.update_all(confirmed_at: Time.current)
      end
    end

    def create_agent!(account, name, colour, active: true, paused: false)
      account.agents.create!(
        name: name,
        runtime: "external",
        system_prompt: "You are #{name}, a deterministic E2E test agent.",
        model_id: "openrouter/auto",
        colour: colour,
        icon: "Robot",
        active: active,
        paused: paused
      )
    end

    def user_json(user)
      { email: user.email_address }
    end

  end
end
