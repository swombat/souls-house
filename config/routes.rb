Rails.application.routes.draw do
  constraints ->(request) { request.env["souls_house.stone_name"].present? } do
    get "/", to: "stones#show"
    get "/revisions/:number", to: "stones#show", as: :hosted_stone_revision
    get "/revisions/:number/content", to: "stones#content", as: :hosted_stone_content
    get "/revisions/:number/data", to: "stones#data", as: :hosted_stone_data
    post "/revisions/:number/rows", to: "stones#write", as: :hosted_stone_rows
  end
  # Same-origin, uncached text for attachment previews (AttachmentPreviewsController).
  get "attachment_previews/:signed_id/*filename", to: "attachment_previews#show", as: :attachment_preview, format: false
  # Sandboxed, uncached HTML for in-conversation iframe previews (AttachmentHtmlPreviewsController).
  get "attachment_html_previews/:signed_id/*filename", to: "attachment_html_previews#show", as: :attachment_html_preview, format: false
  resources :stones, only: :show do
    get "revisions/:number", to: "stones#show", as: :revision
    get "revisions/:number/content", to: "stones#content", as: :revision_content
  end
  if Rails.env.test?
    namespace :test_support, path: "test" do
      namespace :e2e do
        post :setup, to: "/test_support/e2e#setup"
        post :conversation_fixture, to: "/test_support/e2e#conversation_fixture"
        post :commitment_fixture, to: "/test_support/e2e#commitment_fixture"
        post :append_messages, to: "/test_support/e2e#append_messages"
        post :title_chat, to: "/test_support/e2e#title_chat"
        post :assistant_message, to: "/test_support/e2e#assistant_message"
        post :runtime_activity, to: "/test_support/e2e#runtime_activity"
        post :invitation_url, to: "/test_support/e2e#invitation_url"
        post :state, to: "/test_support/e2e#state"
        post :cleanup, to: "/test_support/e2e#cleanup"
        post :stone_fixture, to: "/test_support/e2e#stone_fixture"
        post :interactive_stone_fixture, to: "/test_support/e2e#interactive_stone_fixture"
        post :field_table_row_fixture, to: "/test_support/e2e#field_table_row_fixture"
        post :song_card_fixture, to: "/test_support/e2e#song_card_fixture"
        post :field_recording_fixture, to: "/test_support/e2e#field_recording_fixture"
        post :field_voice_lifecycle_fixture, to: "/test_support/e2e#field_voice_lifecycle_fixture"
        post :field_voice_sample_fixture, to: "/test_support/e2e#field_voice_sample_fixture"
        post :field_activity_fixture, to: "/test_support/e2e#field_activity_fixture"
        post :tweet_stream_fixture, to: "/test_support/e2e#tweet_stream_fixture"
        post :guest_directory_fixture, to: "/test_support/e2e#guest_directory_fixture"
        post :account_cost_fixture, to: "/test_support/e2e#account_cost_fixture"
        post :glossary_fixture, to: "/test_support/e2e#glossary_fixture"
        post :companion_download_fixture, to: "/test_support/e2e#companion_download_fixture"
        post :provider_presentation_fixture, to: "/test_support/e2e#provider_presentation_fixture"
        post :comms_count_fixture, to: "/test_support/e2e#comms_count_fixture"
        post :telegram_presentation_fixture, to: "/test_support/e2e#telegram_presentation_fixture"
        post :room_navigation_fixture, to: "/test_support/e2e#room_navigation_fixture"
        post :expired_subscription_fixture, to: "/test_support/e2e#expired_subscription_fixture"
        post :audio_blob, to: "/test_support/e2e#audio_blob"
        post :voice_mode_fixture, to: "/test_support/e2e#voice_mode_fixture"
        post :ownership_transfer_fixture, to: "/test_support/e2e#ownership_transfer_fixture"
      end
    end
  end

  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Public favicon files are served directly from /public when present.
  # These routes only run as a fallback when those files are missing.
  get "favicon.:format", to: "favicon#show", as: :favicon, defaults: { format: "ico" }
  get "favicon", to: "favicon#show", defaults: { format: "ico" }
  get "apple-touch-icon.png", to: "favicon#apple_touch_icon"

  get "login" => "sessions#new", as: :login
  post "login" => "sessions#create"
  delete "logout" => "sessions#destroy", as: :logout

  get "signup" => "registrations#new", as: :signup
  post "signup" => "registrations#create"
  get "check-email" => "registrations#check_email", as: :check_email
  get "email-confirmation" => "registrations#confirm_email", as: :email_confirmation
  get "set-password" => "registrations#set_password", as: :set_password
  patch "set-password" => "registrations#update_password"

  # The envelope in the account menu: accept an invitation while signed in.
  post "invitations/:invitation_id/accept" => "invitation_acceptances#create", as: :accept_invitation

  # Signed-in landing when a person belongs to zero accounts.
  get "no-account" => "no_account#show", as: :no_account

  # Single-use account ownership transfer review and explicit POST acceptance.
  get "ownership-transfers" => "ownership_transfers#show", as: :ownership_transfer
  post "ownership-transfers/open" => "ownership_transfers#open", as: :open_ownership_transfer
  post "ownership-transfers/setup" => "ownership_transfers#setup", as: :setup_ownership_transfer
  post "ownership-transfers/accept" => "ownership_transfers#accept", as: :accept_ownership_transfer

  resources :passwords, param: :token, only: %i[new create edit update]

  resource :user, only: %i[edit update] do
    scope module: :users do
      resource :password, only: [ :edit, :update ]
      resource :avatar, only: %i[update destroy]
      resource :browser_timezone, only: :create
      resource :deletion, only: %i[show create]
      resources :phone_numbers, only: %i[index create update destroy]
      resources :phone_calls, only: %i[create update]
    end
  end

  # Legacy entry point for browser-managed external access keys.
  # The controller redirects this to the user's default account.
  get "api_keys", to: "api_keys#index", as: :api_keys
  # Personal recovery controls remain reachable after account membership ends.
  resources :device_streams, only: [ :index, :show, :destroy ] do
    member do
      delete :revoke
      delete :erase_session
    end
  end

  # API Key Approvals (all actions keyed by token)
  get    "api_keys/approvals/:token", to: "api_key_approvals#show",    as: :api_key_approval
  post   "api_keys/approvals/:token", to: "api_key_approvals#create"
  delete "api_keys/approvals/:token", to: "api_key_approvals#destroy"

  # Telegram webhook (called by Telegram, no auth)
  post "telegram/webhook/:token", to: "telegram_webhooks#receive", as: :telegram_webhook

  # ElevenLabs speech-to-text results for Field recordings (HMAC-signed, no session)
  # GitHub repository webhooks for repository watches (signed, no session)
  post "webhooks/repositories/:receiver_token", to: "repository_webhooks#receive", as: :repository_webhook

  post "webhooks/elevenlabs/stt", to: "eleven_labs_stt_webhooks#create", as: :eleven_labs_stt_webhook
  # How a call the house placed ended (one unguessable address per call, no session)
  post "webhooks/twilio/calls/:token", to: "twilio_call_webhooks#create", as: :twilio_call_webhook
  # Stripe billing events (signed, no session)
  post "webhooks/stripe", to: "stripe_webhooks#create", as: :stripe_webhook

  # Comms connector events over the private network (HMAC-signed with each
  # connection's callback secret, no session).
  namespace :internal do
    namespace :comms do
      resources :connections, only: [] do
        resources :events, only: :create
      end
    end
  end

  resources :accounts, only: [ :new, :create, :show, :edit, :update ] do
    resources :rhythms do
      get :preview, on: :collection
      member do
        post :pause
        post :resume
        post :start
      end
    end
    resources :device_streams, only: [ :index, :create, :show, :update, :destroy ] do
      member do
        post :credential
        delete :revoke
        delete :erase_session
      end
    end
    resources :members, controller: "account_members", only: [ :update, :destroy ]
    resources :resident_roles, only: [ :update ], module: :accounts
    resource :membership, controller: "account_memberships", only: [ :destroy ]
    resource :ownership_transfer, only: [ :create, :destroy ], module: :accounts do
      post :resend
    end
    resources :invitations, only: [ :create ] do
      member do
        post :resend
      end
    end

    resource :agent_api_keys, only: [ :show, :update ], module: :accounts
    resources :guest_memberships, only: [ :create, :update, :destroy ], module: :accounts
    # Visitors from other houses (JdWxAj): owner-only, JSON.
    get "visitors", to: "accounts/visitors#index", as: :visitors
    post "visitors/invitations", to: "accounts/visitors#create_invitation", as: :visitor_invitations
    delete "visitors/invitations/:id", to: "accounts/visitors#revoke_invitation", as: :visitor_invitation
    delete "visitors/:id", to: "accounts/visitors#destroy", as: :visitor
    resource :costs, only: :show, module: :accounts
    # Account export and import (docs/features/account-portability.md).
    resource :portability, only: :show, module: :accounts, controller: "portability" do
      post :release_field
    end
    resources :exports, only: [ :create ], module: :accounts, controller: "account_exports" do
      get :download, on: :member
    end
    resources :imports, only: [ :create ], module: :accounts, controller: "account_imports" do
      post :confirm, on: :member
    end
    resource :billing, only: :show, module: :accounts do
      post :checkout
      post :add_resident
      post :plan_change
      post :account_plan_checkout
      post :portal
      post :end_plan
      post :confirm_end_plan
      post :keep_plan
      resources :codes, only: :create, controller: "billing_codes"
    end
    resource :billing_card, only: :create, module: :accounts do
      post :complete
    end
    resources :birth_orders, only: :create, module: :accounts do
      member do
        post :payment
        post :confirm
        # An item order: the owner confirms the quote (eoXAEj slice 2b).
        post :confirm_item
        # Where Stripe's free-trial Checkout returns the browser.
        get :trial_return
      end
    end
    resources :notices, only: [ :index, :create, :destroy ], module: :accounts
    resource :transcription_glossary, path: "glossary", only: [ :show, :create, :update, :destroy ], module: :accounts
    resources :practices, only: [ :index, :create, :update, :destroy ], module: :accounts
    resources :api_keys, path: "external_access", only: [ :index, :create, :destroy ]
    resources :services, only: :index, module: :accounts
    resource :personal_services, only: :show, module: :accounts
    resource :integrations, only: :show, module: :accounts
    resource :users, only: :show, module: :accounts
    # Visual tags live at /tags; /interface keeps answering (it redirects there),
    # and its PATCH still sets the logo colour, which now sits on General.
    resource :interface, only: %i[show update], module: :accounts
    resource :tags, only: :show, module: :accounts, controller: :tags
    # The account's feature switches: what changes in its conversations (JQvGmY).
    resource :features, only: :show, module: :accounts, controller: :features
    # Computers enrolled through the companion app, and the owner's switches.
    resources :companion_devices, path: "computers", only: %i[index update], module: :accounts
    # Adding a computer by the code it shows (CompanionPairing).
    # A phone registering itself from inside the app (PhoneEnrollment).
    resources :phone_enrollments, path: "phones/enrollments", only: :create, module: :accounts
    resources :companion_pairings, path: "computers/pairings", only: :create, module: :accounts do
      post :lookup, on: :collection
    end
    resources :visual_tags, only: [ :create, :update, :destroy ], module: :accounts
    resources :rooms, only: [ :index, :create, :update, :destroy ], module: :accounts
    resource :resident_room, only: :update, module: :accounts
    resource :main_room, only: :update, module: :accounts
    resource :room_model_default, only: :update, module: :accounts
    resources :service_authorizations, only: :create
    resources :service_connections, only: [ :create, :update, :destroy ], module: :accounts do
      # Where a new connection lands: choose which residents can use it.
      resource :access, only: :show, controller: "service_connection_accesses"
      resource :pairing, only: :show, controller: "service_connection_pairings" do
        get :link
        post :restart
        post :phone
      end
      # What residents sent as the owner, and the send grant history. Owner only.
      resource :comms_sends, only: :show, controller: "service_connection_sends"
      resource :login, only: :show, controller: "service_connection_logins" do
        post :phone
        post :code
        post :password
        post :restart
        post :cancel
      end
    end
    # Repository watches on the Integrations page's GitHub card.
    resources :watched_repositories, path: "repositories", only: [ :create, :update, :destroy ], module: :accounts
    resources :commit_statuses, only: :index, module: :accounts
    resources :conversation_titles, only: :index, module: :accounts
    resources :repository_watches, path: "watches", only: :destroy, module: :accounts
    resources :github_resident_imports, only: [ :new, :create, :show ] do
      post :approve, on: :member
      post :refresh, on: :member
      post :retry_activation, on: :member
      post :move, on: :member
      post :rename, on: :member
    end

    resources :chats, except: :destroy do
      get :activity, on: :member
      get :commitments, on: :member
      collection do
        get :search
        post :transcription, to: "chats/transcriptions#create"
        delete :transcription, to: "chats/transcriptions#destroy"
        # The sidebar's Actions menu: many conversations in one request.
        post "bulk/mark_read", to: "chats/bulk_actions#mark_read", as: :bulk_mark_read
        patch "bulk/visual_tag", to: "chats/bulk_actions#visual_tag", as: :bulk_visual_tag
      end
      scope module: :chats do
        resource :visual_tag, only: :update
        resource :room, only: :update
        resource :reply_dismissal, only: :create
        resource :draft, only: [ :show, :update ]
        resource :archive, only: [ :create, :destroy ]
        resource :privacy, only: :create
        resource :discard, only: [ :create, :destroy ]
        resource :fork, only: :create
        resource :moderation, only: :create
        resource :agent_assignment, only: :create
        resource :participant, only: [ :create, :update, :destroy ]
        resource :agent_trigger, only: :create
        resource :model_selection, only: :update
        resource :transcription, only: [ :create, :destroy ]
        resource :voice_mode_session, only: :create
      end
      resources :messages, only: [ :index, :create ]
    end

    get "agents", as: nil, to: redirect { |params, request| "/accounts/#{params[:account_id]}/residents#{request.query_string.present? ? "?#{request.query_string}" : ""}" }
    get "agents/*legacy_path", as: nil, to: redirect { |params, request| "/accounts/#{params[:account_id]}/residents/#{params[:legacy_path]}#{request.query_string.present? ? "?#{request.query_string}" : ""}" }
    resources :agents, path: "residents", except: :show do
      collection do
        get :import, to: "agents/portability#new"
        post :import_preview, to: "agents/portability#preview"
        post :import_archive, to: "agents/portability#create"
      end
      member do
        get :portable_export, to: "agents/portability#export"
        post :portability_stop, to: "agents/portability#stop"
        post :portability_activate, to: "agents/portability#activate"
        get :onboarding, to: "agents/onboarding#show"
        get "identity_export", to: "agents/runtime_checks#identity_export", as: :identity_export
        post "send_test_request", to: "agents/runtime_checks#send_test_request", as: :send_test_request
        post "send_orientation", to: "agents/runtime_checks#send_orientation", as: :send_orientation
        patch :avatar, to: "agents/avatars#update"
        delete :avatar, to: "agents/avatars#destroy"
        get :voices, to: "agents/voices#index"
        patch :voice, to: "agents/voices#update"
        get "voice_preview/:voice_id", to: "agents/voices#preview", as: :voice_preview
      end

      scope module: :agents do
        resources :other_body_keys, controller: "api_keys", only: [ :create, :destroy ]
        resources :reflex_releases, only: :create, path: "reflexes/:reflex_id/release"
        resources :commitments, only: %i[index update destroy]
        resource :provisioning_retry, only: :create
        resource :orientation_retry, only: :create
        resource :hosting_diagnostics, only: :show do
          get :file_preview
        end
        resource :memory_overview, only: :show do
          get :history
        end
        resource :sandbox_recreation, only: :create
        resource :telegram_test, only: :create
        resources :telegram_groups, only: [ :show, :update ]
        resource :telegram_webhook, only: :create
        resource :predecessor, only: :create
        resource :provider_subscription, only: [ :show, :create, :update, :destroy ] do
          post :cancel
          post :code
        end
        resource :provider_subscription_usage, only: :show
        # #690: paid API-key fallback when the subscription allowance runs out.
        resource :fallback_policy, only: [ :show, :update ]
        # jaMBVj: which Chaos hooks this resident's runs are held to. Owners only.
        resource :hook_expectations, only: [ :show, :update ]
        resources :visits, only: %i[index create destroy] do
          post :preview, on: :collection
        end
        resources :service_accesses, only: :update do
          # Sending as a comms connection's owner: granted by the owner only.
          resource :send_grant, only: :update, controller: "service_send_grants"
        end
        # The home's answer when another house shares a connection with this
        # resident (JWblqj): approve, decline or revoke. Owners only.
        resources :guest_access_approvals, only: :update
        resource :tailnet, only: [ :show, :create ]
        resources :memories, only: [] do
          resource :discard, only: [ :create, :destroy ], module: :memories
          resource :protection, only: [ :create, :destroy ], module: :memories
        end
      end
    end

    resources :agents, only: [ :index, :show ]
    get "field", to: "field#index", as: :field
    resources :field_tags, path: "field/tags", only: [ :update, :destroy ]
    patch "field/item_tags", to: "field_item_tags#update", as: :field_item_tags
    resources :field_files, path: "field/files", only: [ :create, :update, :destroy ] do
      post :resummarize, on: :member
    end
    resources :field_tweets, path: "field/tweets", only: [ :destroy ]
    resources :field_songs, path: "field/songs", only: [ :show, :create, :update, :destroy ] do
      get :lookup, on: :collection
      match :offer, via: [ :get, :post ], on: :collection
    end
    resource :field_tweet_source, path: "field/tweet_stream", only: [ :create, :update, :destroy ] do
      post :pause
      post :resume
    end
    resources :field_recording_uploads, path: "field/recordings/uploads", only: [ :create ]
    resources :field_recordings, path: "field/recordings", only: [ :show, :create, :update, :destroy ] do
      post :retry, on: :member
      post :retranscribe, on: :member
      post :resummarize, on: :member
      post :identify_again, on: :member
      patch :line, on: :member, action: :correct_line
      patch :line_speaker, on: :member, action: :reassign_line
      post :dismiss_you_hint, on: :collection
      resources :speakers, only: [ :update ], controller: "field_recording_speakers"
      resources :shares, only: [ :create, :destroy ], controller: "field_recording_shares"
    end
    resources :field_voices, path: "field/voices", only: [ :index, :update, :destroy ] do
      resources :samples, only: [ :index, :update ], controller: "field_voice_samples" do
        get :audio, on: :member
        post :relearn, on: :member
        post :prepare, on: :collection
        post :warm, on: :collection
      end
      delete :forget, on: :member, path: "print"
      post :remember, on: :member
      post :merge, on: :member
      delete :forget_all, on: :collection, path: "prints"
      post :prepare_samples, on: :collection
      patch :recognition, on: :collection
      post :retry_conversion, on: :collection
    end
    resources :field_tables, path: "field/tables", only: [ :index, :show, :create, :update, :destroy ] do
      member do
        get :export
        post :import
      end
      resources :rows, controller: "field_table_rows", only: [ :create, :update, :destroy ]
      resources :columns, controller: "field_table_columns", only: [ :create, :update, :destroy ], param: :key
      delete "stones/:stone_id", to: "field_tables#detach_stone", as: :stone
      post "stones/:stone_id/write_link", to: "field_tables#issue_write_link", as: :stone_write_link
      delete "stones/:stone_id/write_link", to: "field_tables#revoke_write_link"
    end
    resources :whiteboards, only: [ :index, :create, :update, :destroy ] do
      resources :versions, only: [ :index, :show ], controller: "whiteboard_versions"
    end
  end

  resources :messages, only: [ :update, :destroy ] do
    scope module: :messages do
      resource :retry, only: :create
      resource :voice, only: :create
      resource :speech, only: :show
      resource :speech_text, only: :show
      resource :safeguard_reset, only: :create
    end
  end

  namespace :admin do
    resource :dashboard, only: :show
    resource :deploy_info, only: :show
    resources :deploys, only: [ :index, :create ] do
      get :status, on: :collection
    end
    patch "resident_turns/capacity", to: "resident_turns#update"
    resources :resident_turns, only: [ :index, :destroy ]
    resources :stalled_sweeps, only: :index
    resource :hetzner_availability, only: :show
    resources :residents, only: :index
    resources :runtime_sessions, only: :index, controller: "agent_runtime_sessions"
    resources :agents, only: [] do
      resource :runtime, only: :show, controller: "agent_runtime_sessions"
      resource :provider_subscription_usage, only: :show, controller: "agent_provider_subscription_usages"
      resource :migration, only: %i[show create], controller: "resident_migrations" do
        post :measure
        get :measure, action: :show
      end
    end
    resources :accounts, only: [ :index ] do
      member do
        patch :disable
        patch :enable
        patch :convert
        patch :shared_ai_credentials
        patch :founding
        patch :billing_required
        patch :granted_plan
        patch :field_swarm
        patch :phone_calls
        patch :guest_field_transcripts
        patch :field_tweets_house_key
        patch :house_eleven_labs_key
        patch :x_posting_house_app
        post :refresh_storage
      end
      resources :memberships, only: [ :create, :destroy ], controller: "account_memberships"
    end
    resources :audit_logs, only: [ :index ]
    resources :jobs, only: [ :index, :create ]
    resources :notices, only: [ :index, :create, :destroy ]
    resource :settings, only: [ :show, :update ] do
      get :companion_release
    end
    resources :billing_codes, only: [ :index, :create ] do
      patch :revoke, on: :member
    end
    patch "billing_code_redemptions/:id/withdraw", to: "billing_codes#withdraw", as: :withdraw_billing_code_redemption
  end

  # Native-app sign-in (issue #94). No application-management UI or public metadata discovery.
  use_doorkeeper do
    skip_controllers :applications, :authorized_applications, :metadata
    controllers authorizations: "oauth/authorizations", tokens: "oauth/tokens"
  end

  # JSON API for external clients (Claude Code, etc.)
  namespace :api do
    namespace :app do
      namespace :v1 do
        resource :session, only: [ :show, :destroy ]
        resource :cable_ticket, only: :create
        resources :accounts, only: :index do
          resources :conversations, only: [ :index, :create ]
        end
        resources :conversations, only: [] do
          member do
            post :invoke
            get :activity
          end
          resources :messages, only: [ :index, :create, :update, :destroy ] do
            get :dispatch, on: :member, action: :dispatch_status
            resources :attachments, only: :show
          end
          resources :uploads, only: :create
          get :changes, to: "changes#index"
        end
      end
    end

    namespace :v1 do
      scope "resident_witness", module: :resident_witness, as: :resident_witness do
        post "entries", to: "entries#create"
        post "proofs/lookup", to: "entries#lookup"
      end
      resources :companion_enrollment_grants, only: :create do
        post :token, on: :member
      end
      namespace :companion do
        post :enroll, to: "enrollments#create"
        # A phone's native code redeems its grant with its installation secret.
        post "phone/enroll", to: "phone_enrollments#create"
        # A phone acknowledges, declines, or sends a photo for a resident's request.
        post "phone/photo_requests/:id/ack", to: "phone_photo_requests#ack", as: :phone_photo_request_ack
        post "phone/photo_requests/:id/decline", to: "phone_photo_requests#decline", as: :phone_photo_request_decline
        post "phone/photo_requests/:id/photo", to: "phone_photo_requests#photo", as: :phone_photo_request_photo
        # A phone shares a one-off or live location fix, checks active status, or stops sharing.
        get "phone/location", to: "phone_locations#show", as: :phone_location
        post "phone/location", to: "phone_locations#create"
        delete "phone/location", to: "phone_locations#destroy"
        resources :pairings, only: :create do
          post :claim, on: :member
        end
        post :session, to: "sessions#create"
        post :ticket, to: "tickets#create"
        post :revoke, to: "revocations#create"
        # A pocket device's voice clip or photo (CompanionDevice::Pocket).
        post "pocket/submissions", to: "pocket_submissions#create"
        # The voice of the last reply the pocket device was sent.
        get "pocket/replies/:message_id/audio", to: "pocket_audios#show", as: :pocket_audio
      end
      resources :companion_devices, only: %i[index update] do
        resources :operations, only: [ :create, :show ], controller: "companion_operations" do
          get :body, on: :member
          put :input, on: :member
        end
        resources :phone_photo_requests, only: %i[create show]
        resource :phone_location, only: :show
      end
      post "companion/operations/:id/result", to: "companion_results#create"
      get "companion/operations/:id/input", to: "companion_inputs#show"

      # Host runners on house-ordered VMs: telemetry (#192) and commands (#238).
      namespace :host_runner do
        match "backup(/*path)", to: "backups#repository", via: %i[get head post delete], format: false
        resource :enrollment, only: :create
        resource :heartbeat, only: :create
        resources :images, only: :show, constraints: { id: /sha256:[0-9a-f]{64}/ }
        resources :seeds, only: :show, constraints: { id: /[0-9a-f]{64}/ }
        resources :runner_bundles, only: :show, constraints: { id: /[0-9a-f]{64}/ }
        resources :birth_bundles, only: :show, constraints: { id: /[0-9a-f]{64}/ }
        resources :commands, only: [] do
          post :next, on: :collection
          post :result, on: :member
        end
      end

      namespace :admin do
        resource :summary, only: :show, controller: "summaries"
        resources :accounts, only: :index
        resources :users, only: :index
      end
      # The key's own person: profile, settings, avatar and accounts. Human keys only.
      resource :plan_offer, only: %i[show update]
      resource :quiet_wake, only: %i[show update]
      resource :me, only: %i[show update], controller: "me" do
        resource :avatar, only: %i[update destroy], controller: "me/avatars"
      end
      resources :accounts, only: :index
      resources :visual_tags, only: %i[index update]
      resources :rooms, only: %i[index create update destroy] do
        collection do
          patch :main
          patch :resident_room
          patch :model_default
        end
      end
      resource :transcription_glossary, only: %i[show create update destroy]
      resources :account_practices, only: %i[index create update destroy]
      # Account administration with a person's key (the web's account pages).
      resource :account, only: %i[show update], controller: "account_administration" do
        scope module: :accounts do
          resources :invitations, only: :create do
            post :resend, on: :member
          end
          resources :members, only: %i[update destroy]
          resource :membership, only: :destroy
          resources :notices, only: %i[index create destroy]
          resource :costs, only: :show
          resource :subscription_usage, only: :show
          get "agents/:agent_id/costs", to: "costs#agent", as: :agent_costs
          get "conversations/:conversation_id/costs", to: "costs#conversation", as: :conversation_costs
          resources :visual_tags, only: %i[create update destroy]
          resources :api_keys, only: %i[index destroy]
          resources :guest_memberships, only: %i[index create update destroy]
          resources :service_connections, only: %i[index create update destroy] do
            get :providers, on: :collection
          end
          resource :ai_provider_keys, only: %i[show update]
        end
      end
      resources :rhythms, only: %i[index show create update destroy] do
        get :preview, on: :collection
        member do
          post :join
          post :leave
          post :pause
          post :resume
          post :start
        end
      end
      get "house_inference/models", to: "house_inference#models"
      post "house_inference/chat/completions", to: "house_inference#create"
      post "streams/:stream_key/samples", to: "stream_samples#create"
      get "streams/:stream_key/latest", to: "streams#latest"
      get "streams/:stream_key/sessions", to: "streams#sessions"
      get "streams/:stream_key/sessions/:session_id", to: "streams#show_session"
      post "runtime_runs/:run_id/events", to: "runtime_events#create"
      # Visitors (JdWxAj): the visited house's half. A visit token works only
      # here; the invitation token only on the first two.
      scope "visit", module: :visiting, as: :visit do
        get "invitations/:token", to: "invitations#show", as: :invitation
        post "invitations/:token/accept", to: "invitations#accept", as: :invitation_accept
        get "/", to: "visits#show", as: :status
        delete "/", to: "visits#destroy"
        get "wakes", to: "wakes#index", as: :wakes
        post "wakes/:id/complete", to: "wakes#complete", as: :wake_complete
        get "conversations/:id", to: "conversations#show", as: :conversation
        post "conversations/:conversation_id/messages", to: "messages#create", as: :conversation_messages
        get "conversations/:conversation_id/attachments/:id", to: "attachments#show", as: :conversation_attachment
        post "conversations/:conversation_id/quiet_reason", to: "quiet_reasons#create", as: :conversation_quiet_reason
      end
      get "agent/bookmarks", to: "agent_bookmarks#index", as: :agent_bookmarks
      # A resident's announcements: home account, or site-wide once granted.
      resources :announcements, only: %i[index create destroy]
      resources :reflexes, only: %i[index create destroy] do
        resources :judgments, only: :index, module: :reflexes
      end
      resources :commitments, only: %i[index show create update destroy]
      patch "agent/activity_preferences", to: "agents#activity_preferences"
      get "agent/hook_expectations", to: "hook_expectations#show"
      patch "agent/hook_expectations", to: "hook_expectations#update"
      get "agent/heartbeat_note", to: "heartbeat_notes#show", as: :agent_heartbeat_note
      put "agent/heartbeat_note", to: "heartbeat_notes#update"
      delete "agent/heartbeat_note", to: "heartbeat_notes#destroy"
      get "agent/appearance", to: "agent_appearances#show"
      patch "agent/appearance", to: "agent_appearances#update"
      patch "agent/avatar", to: "agent_avatars#update"
      delete "agent/avatar", to: "agent_avatars#destroy"
      get "agent/voice", to: "agent_voices#show"
      patch "agent/voice", to: "agent_voices#update"
      delete "agent/voice", to: "agent_voices#destroy"
      get "agent/voice/delivery", to: "agent_voices#show_delivery"
      put "agent/voice/delivery", to: "agent_voices#update_delivery"
      delete "agent/voice/delivery", to: "agent_voices#destroy_delivery"
      get "agent/github_import_approval", to: "github_import_approvals#show"
      namespace :memory do
        resources :formations, only: :create
        resource :export, only: :show
        resources :recalls, only: :create
        post "recalls/commit", to: "recalls#commit"
        post "vault/erasure", to: "vaults#request_erasure"
        delete "vault/erasure", to: "vaults#cancel_erasure"
        resource :vault, only: [ :show, :create, :update ]
        resources :nodes, only: [ :index, :show, :create, :update, :destroy ]
        resources :edges, only: [ :index, :show, :create, :update, :destroy ]
      end
      resources :key_requests, only: [ :create, :show ]
      post "agents/:uuid/announce", to: "agents#announce", as: :agent_announce
      get "agents/:uuid/health", to: "agents#health", as: :agent_health
      resources :conversations, only: [ :index, :show, :create, :update ] do
        collection do
          post "bulk/mark_read", to: "conversation_bulk_actions#mark_read"
          patch "bulk/visual_tag", to: "conversation_bulk_actions#visual_tag"
        end
        resources :stones, only: [ :index, :show, :create, :destroy ] do
          resource :write_link, only: [ :create, :destroy ], controller: "stone_write_links"
          resources :revisions, only: [ :index, :show, :create ], controller: "stone_revisions"
        end
        resource :draft, only: [ :show, :update ]
        get :search, on: :collection
        resource :bookmark, only: [ :show, :update, :destroy ], controller: "agent_bookmarks"
        resources :messages, only: [ :create, :update, :destroy ] do
          get :rich_ui, on: :member
          resources :attachments, only: :show
          resource :safeguard_reset, only: :create
          resource :restore, only: :create, controller: "message_restores"
        end
        resource :agent_trigger, only: :create
        resource :quiet_reason, only: :create
        resource :model, only: [ :show, :create ], controller: "conversation_models"
        resources :participants, only: :create
        resource :participant, only: :destroy
        resource :archive, only: [ :create, :destroy ], controller: "conversation_archives"
        resource :discard, only: [ :create, :destroy ], controller: "conversation_discards"
        resource :fork, only: :create, controller: "conversation_forks"
        resource :agent_assignment, only: :create
        resource :reply_dismissal, only: :create
        get :changes, to: "conversation_changes#index"
        get :activity, to: "conversation_changes#activity"
        get :who, to: "who#show"
      end
      resource :session, only: [ :show, :destroy ]
      get "who", to: "who#index"
      # What this house is, for a resident to answer from (#566).
      resource :about_house, only: :show
      resource :cable_ticket, only: :create
      resources :invitations, only: :index do
        post :accept, on: :member
      end
      resource :reply_attention, only: :show
      resources :agents, only: [ :index, :show ]
      resources :guest_memberships, only: [ :index, :destroy ]
      resources :visits, only: %i[index show destroy] do
        member do
          get "conversations/:conversation_id", action: :conversation, as: :conversation
          post "conversations/:conversation_id/messages", action: :create_message, as: :conversation_messages
          get "conversations/:conversation_id/attachments/:attachment_id", action: :attachment, as: :conversation_attachment
          post "conversations/:conversation_id/quiet_reason", action: :quiet_reason, as: :conversation_quiet_reason
          post "wakes/:wake_id/complete", action: :complete_wake, as: :complete_wake
        end
      end
      resources :residents, only: [ :show, :create, :update, :destroy ] do
        get :catalogue, on: :collection
        member do
          get :provisioning
          post :provisioning_retry
          post :orientation_retry
          get :memory_overview
          patch "service_accesses/:connection_id", action: :service_access, as: :service_access
          patch "service_accesses/:connection_id/send_grant", action: :service_send_grant, as: :service_send_grant
        end
      end
      resources :telegram_conversations, only: :show
      post "telegram_conversations/:conversation_id/quiet_reason", to: "telegram_quiet_reasons#create"
      get "telegram_conversations/:conversation_id/messages/:message_id/media",
        to: "telegram_media#show",
        as: :telegram_conversation_message_media
      get "telegram_conversations/:conversation_id/messages/:message_id/preview_frames/:id",
        to: "telegram_media#preview_frame",
        as: :telegram_conversation_message_preview_frame
      resources :telegram_messages, only: :create
      resources :telegram_subscribers, only: :index
      resources :safeguard_detections, only: :show do
        resource :reclaim, only: :create, controller: "safeguard_reclaims"
      end
      resource :attention, only: :show
      resource :subscription_usage, only: :show
      resources :youtube_reads, only: :create
      resources :x_reads, only: :create
      resources :x_posts, only: %i[create show update]
      resources :linkedin_posts, only: %i[create show update]
      # A resident connecting a service itself (issue #500).
      scope :resident, as: :resident do
        resources :service_connections, only: %i[index create update destroy], controller: "resident_service_connections" do
          get :providers, on: :collection
          patch "residents/:resident_id", action: :resident_access, on: :member, as: :resident_access
        end
        # A resident admin (agents.account_admin) managing its account's people.
        resources :members, only: %i[index update], controller: "resident_members"
        post :invitations, to: "resident_members#invite", as: :invitations
      end
      resources :service_connections, only: [] do
        get "postiz/channels", to: "postiz#channels", as: :postiz_channels
        post "postiz/drafts", to: "postiz#draft", as: :postiz_drafts
        post "postiz/posts", to: "postiz#create", as: :postiz_posts
        post "postiz/uploads", to: "postiz#upload", as: :postiz_uploads
        resource :access_token, only: :show, controller: "service_connection_tokens"
        # Google through the house: the resident never holds the token.
        post "google_request", to: "service_connection_google_requests#create", as: :google_request
        # Read-only forwarding for services whose tokens can't be scoped
        # down (Monzo). The adapter decides which paths are readable.
        get "read", to: "service_connection_reads#show", as: :read_proxy_root, format: false
        get "read/*path", to: "service_connection_reads#show", as: :read_proxy, format: false
        namespace :comms do
          resources :chats, only: :index
          resources :messages, only: %i[index create]
          resource :search, only: :show
        end
      end
      resources :repositories, only: %i[index create destroy]
      resources :watches, only: %i[index show create destroy]
      resources :whiteboards, only: [ :index, :show, :create, :update, :destroy ] do
        resources :versions, only: [ :index, :show ], controller: "whiteboard_versions"
        resource :tags, only: :update, controller: "field/item_tags"
      end
      resources :field_tables, only: %i[index show create update destroy] do
        resources :rows, controller: "field_table_rows", only: %i[index show create update destroy] do
          post :bulk, on: :collection
        end
        resources :columns, controller: "field_table_columns", only: %i[create update destroy], param: :key
      end
      namespace :field do
        resource :limits, only: :show
        resource :search, only: :show
        resource :swarm_search, only: :create
        resources :tags, only: [ :index, :update, :destroy ]
        resources :files, only: [ :index, :show, :create, :update, :destroy ] do
          get :download, on: :member
          resource :tags, only: :update, controller: "item_tags"
          resources :pages, only: [ :index, :show ], controller: "file_pages"
        end
        resources :tweets, only: [ :index, :show, :destroy ] do
          resource :tags, only: :update, controller: "item_tags"
        end
        get :tweet_stream, to: "tweets#stream"
        resources :songs, only: [ :index, :show, :create, :update, :destroy ] do
          get :audio, on: :member
          get :lookup, on: :collection
          resource :tags, only: :update, controller: "item_tags"
        end
        resources :recording_uploads, path: "recordings/uploads", only: :create
        resources :recordings, only: [ :index, :show, :create, :update, :destroy ] do
          member do
            get :audio
            post :retry
            get :lines
            patch "lines/:line", action: :correct_line, as: :line
          end
          post :dismiss_you_hint, on: :collection
          resources :speakers, only: :update
          resource :tags, only: :update, controller: "item_tags"
        end
        resources :samples, controller: "voice_samples", only: [ :show, :update, :destroy ] do
          get :audio, on: :member
        end
        resources :voices, only: [ :index, :create, :update, :destroy ] do
          get :resolve, on: :collection
          resources :samples, controller: "voice_samples", only: [ :index, :show, :create, :update, :destroy ] do
            get :audio, on: :member
          end
          delete :forget, on: :member, path: "print"
          post :remember, on: :member
          delete :forget_all, on: :collection, path: "prints"
          patch :recognition, on: :collection
        end
      end
      resources :device_streams, only: [ :index, :show, :create, :update, :destroy ] do
        member do
          post :credential
          delete "credentials/:credential_id", action: :revoke, as: :revoke_credential
          delete "sessions/:session_id", action: :erase_session, as: :erase_session
        end
      end
    end
  end

  get "service_authorizations/callback", to: "service_authorizations#callback", as: :service_authorization_callback

  # X/Twitter integration (OAuth 2.0 with PKCE)
  resource :x_integration, only: %i[show create update destroy], controller: "x_integration" do
    get :callback
    match :app, via: %i[put delete]
    patch :grant
  end

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Defines the root path route ("/")
  get "features" => "pages#features", as: :features
  get "companion" => "pages#companion", as: :companion
  get "computers" => "computers_redirects#show", as: :computers
  # A conversation's address without its account, as residents write it.
  %w[conversations chats c].each { |prefix| get "#{prefix}/:id" => "conversation_links#show", as: nil }
  get "changelog" => "pages#changelog", as: :changelog
  get "changelog/:slug" => "pages#changelog_entry", as: :changelog_entry, constraints: { slug: /[a-z0-9]+(?:-[a-z0-9]+)*/ }
  get "privacy" => "pages#privacy", as: :privacy
  get "charter" => "pages#charter", as: :charter
  get "context" => "pages#context", as: :context
  get "account-deletion" => "pages#account_deletion", as: :account_deletion
  get "self-host" => "pages#self_host", as: :self_host
  get "pricing" => "pages#pricing", as: :pricing
  get "self-host/technical" => "pages#self_host_technical", as: :self_host_technical
  get "data-model(/:area)" => "pages#data_model", as: :data_model
  get "terms" => "pages#terms", as: :terms
  resource :contact, only: %i[show create] do
    get :thanks
  end
  get "safeguard-responses" => "pages#safeguard_responses", as: :safeguard_responses
  # A transcript shared by link (FieldRecordingShare): no account needed. The
  # token travels in the URL's fragment, which no server or proxy ever sees,
  # and the page posts it back as a (log-filtered) parameter.
  get "shared/transcripts" => "shared_transcripts#show", as: :shared_transcripts
  post "shared/transcripts" => "shared_transcripts#reveal"
  get "decisions" => "decisions#index", as: :decisions
  get "decisions/:slug" => "decisions#show", as: :decision
  get "tool-shed" => "tool_shed#index", as: :tool_shed
  get "tool-shed/:slug" => "tool_shed#show", as: :tool_shed_tool
  get "create_flash" => "pages#create_flash"
  get "sitemap.xml" => "sitemaps#show", as: :sitemap, format: false, defaults: { format: :xml }
  get "robots.txt" => "sitemaps#robots", as: :robots, format: false, defaults: { format: :text }
  root "pages#home"
end
