# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2027_01_01_170000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "account_exports", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "user_id", null: false
    t.string "status", default: "queued", null: false
    t.boolean "include_conversations", default: false, null: false
    t.jsonb "progress", default: {}, null: false
    t.jsonb "summary", default: {}, null: false
    t.string "error", limit: 1000
    t.datetime "finished_at"
    t.datetime "expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_account_exports_on_account_id"
    t.index ["user_id"], name: "index_account_exports_on_user_id"
    t.check_constraint "status::text = ANY (ARRAY['queued'::character varying::text, 'running'::character varying::text, 'ready'::character varying::text, 'failed'::character varying::text, 'expired'::character varying::text])", name: "account_exports_status"
  end

  create_table "account_imports", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "user_id", null: false
    t.string "status", default: "uploaded", null: false
    t.string "archive_sha256", limit: 64
    t.jsonb "preview", default: {}, null: false
    t.jsonb "ledger", default: {}, null: false
    t.string "error", limit: 1000
    t.datetime "confirmed_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_account_imports_on_account_id"
    t.index ["user_id"], name: "index_account_imports_on_user_id"
    t.check_constraint "status::text = ANY (ARRAY['uploaded'::character varying::text, 'validating'::character varying::text, 'previewed'::character varying::text, 'invalid'::character varying::text, 'importing'::character varying::text, 'imported'::character varying::text, 'failed'::character varying::text])", name: "account_imports_status"
  end

  create_table "account_ownership_transfers", force: :cascade do |t|
    t.datetime "accepted_at"
    t.bigint "accepted_by_user_id"
    t.bigint "account_id", null: false
    t.datetime "cancelled_at"
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.bigint "initiated_by_user_id", null: false
    t.string "recipient_email", null: false
    t.string "token_digest", null: false
    t.datetime "updated_at", null: false
    t.index ["accepted_by_user_id"], name: "index_account_ownership_transfers_on_accepted_by_user_id"
    t.index ["account_id"], name: "index_account_ownership_transfers_on_account_id"
    t.index ["account_id"], name: "index_account_ownership_transfers_one_active_per_account", unique: true, where: "((accepted_at IS NULL) AND (cancelled_at IS NULL))"
    t.index ["initiated_by_user_id"], name: "index_account_ownership_transfers_on_initiated_by_user_id"
    t.index ["recipient_email"], name: "index_account_ownership_transfers_on_recipient_email"
    t.index ["token_digest"], name: "index_account_ownership_transfers_on_token_digest", unique: true
  end

  create_table "account_plan_checkout_attempts", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.datetime "created_at", null: false
    t.jsonb "create_params", null: false
    t.string "idempotency_key", null: false
    t.string "plan", null: false
    t.datetime "resolved_at"
    t.string "stripe_price_id", null: false
    t.string "stripe_session_id"
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_account_plan_checkout_attempts_on_account_id"
    t.index ["account_id"], name: "one_unresolved_account_plan_checkout_per_account", unique: true, where: "(resolved_at IS NULL)"
    t.index ["idempotency_key"], name: "index_account_plan_checkout_attempts_on_idempotency_key", unique: true
    t.index ["stripe_session_id"], name: "index_account_plan_checkout_attempts_on_stripe_session_id", unique: true
  end

  create_table "account_practices", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "text", null: false
    t.integer "position", null: false
    t.bigint "updated_by_user_id"
    t.bigint "updated_by_agent_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "position"], name: "index_account_practices_on_account_id_and_position"
    t.index ["updated_by_agent_id"], name: "index_account_practices_on_updated_by_agent_id"
    t.index ["updated_by_user_id"], name: "index_account_practices_on_updated_by_user_id"
    t.check_constraint "\"position\" >= 1", name: "account_practices_position_positive"
    t.check_constraint "char_length(text::text) >= 1 AND char_length(text::text) <= 250", name: "account_practices_text_length"
    t.check_constraint "text::text !~ '[\\r\\n]'::text", name: "account_practices_one_line"
  end

  create_table "account_subscriptions", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.boolean "cancel_at_period_end", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "current_period_end"
    t.datetime "last_synced_at"
    t.datetime "past_due_since"
    t.string "plan", null: false
    t.integer "plan_changes_count", default: 0, null: false
    t.string "stripe_price_id"
    t.string "stripe_status", null: false
    t.string "stripe_subscription_id", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_account_subscriptions_on_account_id"
    t.index ["account_id"], name: "index_account_subscriptions_one_live_per_account", unique: true, where: "((stripe_status)::text = ANY (ARRAY[('incomplete'::character varying)::text, ('trialing'::character varying)::text, ('active'::character varying)::text, ('past_due'::character varying)::text]))"
    t.index ["stripe_subscription_id"], name: "index_account_subscriptions_on_stripe_subscription_id", unique: true
    t.check_constraint "plan::text = ANY (ARRAY['companions'::character varying::text, 'partners'::character varying::text, 'colleagues'::character varying::text])", name: "account_subscriptions_plan_paid"
  end

  create_table "accounts", force: :cascade do |t|
    t.integer "account_type", default: 0, null: false
    t.text "anthropic_api_key"
    t.datetime "created_at", null: false
    t.datetime "disabled_at"
    t.text "gemini_api_key"
    t.string "github_login"
    t.text "github_pat"
    t.boolean "is_site_admin", default: false, null: false
    t.string "logo_colour"
    t.text "minimax_api_key"
    t.text "moonshot_api_key"
    t.string "name", null: false
    t.text "openai_api_key"
    t.text "openrouter_api_key"
    t.jsonb "settings", default: {}
    t.string "slug"
    t.bigint "transcription_ms_limit_override"
    t.datetime "updated_at", null: false
    t.boolean "use_system_ai_credentials", default: false, null: false
    t.text "xai_api_key"
    t.text "zai_api_key"
    t.boolean "recognise_voices", default: true, null: false
    t.boolean "reflexes_enabled", default: false, null: false
    t.boolean "founding", default: false, null: false
    t.bigint "resident_room_id"
    t.boolean "field_swarm_enabled", default: false, null: false
    t.boolean "field_tweets_house_key", default: false, null: false
    t.boolean "house_eleven_labs_key", default: false, null: false
    t.boolean "stalled_sweep_enabled", default: false, null: false
    t.bigint "field_probe_generation", default: 0, null: false
    t.string "field_matched_cohort"
    t.string "voice_embedding_profile", default: "ecapa-voxceleb-0f99f2d0ebe8-speechbrain-1.1.2-torch-2.14.1-v1", null: false
    t.string "voice_conversion_status"
    t.string "voice_conversion_error"
    t.string "main_room_name"
    t.text "main_room_description"
    t.boolean "auto_name_voices", default: true, null: false
    t.boolean "x_posting_house_app", default: false, null: false
    t.boolean "billing_required", default: false, null: false
    t.boolean "voice_mode_enabled", default: false, null: false
    t.string "speech_engine", default: "phonon", null: false
    t.text "eleven_labs_api_key"
    t.string "granted_plan"
    t.datetime "trial_started_at"
    t.boolean "plan_offer_enabled", default: false, null: false
    t.boolean "show_chat_codes", default: false, null: false
    t.boolean "show_room_chat_counts", default: false, null: false
    t.string "chosen_plan"
    t.boolean "guest_field_transcripts_enabled", default: true, null: false
    t.datetime "owner_deleted_at"
    t.boolean "hide_quiet_rooms", default: false, null: false, comment: "Room menus leave out rooms with nothing flagged for the viewer: no pinned conversation, nothing waiting on them"
    t.boolean "phone_calls_enabled", default: false, null: false
    t.index ["account_type"], name: "index_accounts_on_account_type"
    t.index ["disabled_at"], name: "index_accounts_on_disabled_at"
    t.index ["resident_room_id"], name: "index_accounts_on_resident_room_id"
    t.index ["slug"], name: "index_accounts_on_slug", unique: true
    t.check_constraint "chosen_plan::text = ANY (ARRAY['companions'::character varying::text, 'partners'::character varying::text, 'colleagues'::character varying::text])", name: "accounts_chosen_plan_known"
    t.check_constraint "granted_plan::text = ANY (ARRAY['companions'::character varying::text, 'partners'::character varying::text, 'colleagues'::character varying::text])", name: "accounts_granted_plan_known"
  end

  create_table "action_mcp_session_messages", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "direction", default: "client", null: false, comment: "The message recipient"
    t.boolean "is_ping", default: false, null: false, comment: "Whether the message is a ping"
    t.string "jsonrpc_id"
    t.json "message_json"
    t.string "message_type", null: false, comment: "The type of the message"
    t.boolean "request_acknowledged", default: false, null: false
    t.boolean "request_cancelled", default: false, null: false
    t.string "session_id", null: false
    t.datetime "updated_at", null: false
    t.index ["session_id"], name: "index_action_mcp_session_messages_on_session_id"
  end

  create_table "action_mcp_session_subscriptions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "last_notification_at"
    t.string "session_id", null: false
    t.datetime "updated_at", null: false
    t.string "uri", null: false
    t.index ["session_id"], name: "index_action_mcp_session_subscriptions_on_session_id"
  end

  create_table "action_mcp_session_tasks", id: :string, force: :cascade do |t|
    t.json "continuation_state", default: {}
    t.datetime "created_at", null: false
    t.datetime "last_step_at"
    t.datetime "last_updated_at", null: false
    t.integer "poll_interval", comment: "Suggested polling interval in milliseconds"
    t.string "progress_message", comment: "Human-readable progress message"
    t.integer "progress_percent", comment: "Task progress as percentage 0-100"
    t.string "request_method", comment: "e.g., tools/call, prompts/get"
    t.string "request_name", comment: "e.g., tool name, prompt name"
    t.json "request_params", comment: "Original request params"
    t.json "result_payload", comment: "Final result data"
    t.string "session_id", null: false
    t.string "status", default: "working", null: false
    t.string "status_message"
    t.integer "ttl", comment: "Time to live in milliseconds"
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_action_mcp_session_tasks_on_created_at"
    t.index ["session_id", "status"], name: "index_action_mcp_session_tasks_on_session_id_and_status"
    t.index ["session_id"], name: "index_action_mcp_session_tasks_on_session_id"
    t.index ["status"], name: "index_action_mcp_session_tasks_on_status"
  end

  create_table "action_mcp_sessions", id: :string, force: :cascade do |t|
    t.json "client_capabilities", comment: "The capabilities of the client"
    t.json "client_info", comment: "The information about the client"
    t.json "consents", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "ended_at", comment: "The time the session ended"
    t.boolean "initialized", default: false, null: false
    t.integer "messages_count", default: 0, null: false
    t.json "prompt_registry", default: []
    t.string "protocol_version"
    t.json "resource_registry", default: []
    t.string "role", default: "server", null: false, comment: "The role of the session"
    t.json "server_capabilities", comment: "The capabilities of the server"
    t.json "server_info", comment: "The information about the server"
    t.json "session_data", default: {}, null: false
    t.string "status", default: "pre_initialize", null: false
    t.json "tool_registry", default: []
    t.datetime "updated_at", null: false
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "agent_backup_snapshots", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.datetime "created_at", null: false
    t.integer "duration_ms"
    t.string "graph_checkpoint_digest"
    t.integer "graph_schema_version"
    t.boolean "ok", default: false, null: false
    t.string "restic_snapshot_id", null: false
    t.bigint "size_bytes"
    t.text "stderr_tail"
    t.datetime "taken_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "taken_at"], name: "index_agent_backup_snapshots_on_agent_id_and_taken_at"
    t.index ["agent_id"], name: "index_agent_backup_snapshots_on_agent_id"
  end

  create_table "agent_bookmarks", force: :cascade do |t|
    t.bigint "chat_agent_id"
    t.datetime "created_at", null: false
    t.text "note", null: false
    t.datetime "updated_at", null: false
    t.bigint "agent_id", null: false
    t.bigint "chat_id", null: false
    t.index ["agent_id", "chat_id"], name: "index_agent_bookmarks_on_agent_id_and_chat_id", unique: true
    t.index ["agent_id"], name: "index_agent_bookmarks_on_agent_id"
    t.index ["chat_agent_id"], name: "index_agent_bookmarks_on_chat_agent_id", unique: true
    t.index ["chat_id"], name: "index_agent_bookmarks_on_chat_id"
  end

  create_table "agent_import_stages", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.string "role", null: false
    t.binary "archive", null: false
    t.string "sha256", null: false
    t.bigint "bytes", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "role"], name: "index_agent_import_stages_on_agent_id_and_role", unique: true
    t.check_constraint "bytes > 0", name: "agent_import_stages_positive_bytes"
    t.check_constraint "role::text = ANY (ARRAY['identity'::character varying::text, 'repo'::character varying::text, 'work'::character varying::text])", name: "agent_import_stages_role"
  end

  create_table "agent_memories", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.boolean "constitutional", default: false, null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.datetime "discarded_at"
    t.integer "memory_type", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "created_at"], name: "index_agent_memories_on_agent_id_and_created_at"
    t.index ["agent_id", "memory_type"], name: "index_agent_memories_on_agent_id_and_memory_type"
    t.index ["agent_id"], name: "index_agent_memories_on_agent_id"
    t.index ["discarded_at"], name: "index_agent_memories_on_discarded_at"
  end

  create_table "agent_placements", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.string "backend", default: "local", null: false
    t.string "state", default: "pending", null: false
    t.bigint "provider_server_id"
    t.string "runtime_endpoint"
    t.integer "generation", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "location"
    t.datetime "admitted_by_setting_at"
    t.datetime "birth_deadline_at"
    t.bigint "birth_requested_by_id"
    t.string "cleanup_reason"
    t.datetime "cleanup_requested_at"
    t.bigint "first_backup_command_id"
    t.bigint "refresh_command_id"
    t.string "refresh_last_error"
    t.datetime "refresh_requested_at"
    t.jsonb "refresh_snapshot"
    t.binary "seed_archive"
    t.string "seed_sha256"
    t.datetime "seeded_at"
    t.string "kind"
    t.datetime "house_runtime_ready_at"
    t.jsonb "carry"
    t.string "provider_sandbox_id"
    t.string "power_state"
    t.integer "power_epoch", default: 0, null: false
    t.integer "wake_request_version", default: 0, null: false
    t.integer "wake_confirmed_version", default: 0, null: false
    t.integer "wake_satisfied_version", default: 0, null: false
    t.datetime "stop_sent_at"
    t.string "stop_id"
    t.integer "stop_epoch"
    t.datetime "power_changed_at"
    t.datetime "power_review_at"
    t.string "power_review_reason"
    t.index ["agent_id"], name: "index_agent_placements_on_agent_id", unique: true
    t.index ["cleanup_requested_at"], name: "index_agent_placements_on_cleanup_requested_at", where: "(cleanup_requested_at IS NOT NULL)"
    t.index ["provider_sandbox_id"], name: "index_agent_placements_on_provider_sandbox_id", unique: true, where: "(provider_sandbox_id IS NOT NULL)"
    t.index ["provider_server_id"], name: "index_agent_placements_on_provider_server_id", unique: true, where: "(provider_server_id IS NOT NULL)"
    t.check_constraint "generation >= 1", name: "agent_placements_positive_generation"
    t.check_constraint "kind IS NULL OR (kind::text = ANY (ARRAY['birth'::character varying::text, 'archive_import'::character varying::text, 'github_import'::character varying::text, 'migration'::character varying::text]))", name: "agent_placements_kind"
    t.check_constraint "power_state IS NULL OR (power_state::text = ANY (ARRAY['awake'::character varying::text, 'stopping'::character varying::text, 'stopped'::character varying::text, 'waking'::character varying::text]))", name: "agent_placements_power_state"
    t.check_constraint "power_state IS NULL OR backend::text = 'boat'::text", name: "agent_placements_power_state_boat_only"
    t.check_constraint "provider_sandbox_id IS NULL OR provider_server_id IS NULL", name: "agent_placements_one_provider_id"
    t.check_constraint "provider_sandbox_id::text ~ '^bx_[23456789abcdefghjkmnpqrstuvwxyz]{8}$'::text", name: "agent_placements_sandbox_id_shape"
    t.check_constraint "provider_server_id > 0", name: "agent_placements_positive_server_id"
    t.check_constraint "stop_sent_at IS NULL OR power_state IS NOT NULL", name: "agent_placements_stop_sent_boat_only"
    t.check_constraint "wake_satisfied_version <= wake_confirmed_version AND wake_confirmed_version <= wake_request_version", name: "agent_placements_wake_versions"
  end

  create_table "agent_runtime_attempts", force: :cascade do |t|
    t.bigint "agent_runtime_interaction_id", null: false
    t.string "attempt_id", null: false
    t.datetime "created_at", null: false
    t.integer "detail_bytes", default: 0, null: false
    t.integer "detail_count", default: 0, null: false
    t.integer "dropped_count", default: 0, null: false
    t.datetime "last_broadcast_at"
    t.datetime "last_report_at"
    t.integer "last_seq", default: 0, null: false
    t.integer "number", null: false
    t.integer "revision", default: 0, null: false
    t.jsonb "snapshot", default: {}, null: false
    t.datetime "updated_at", null: false
    t.index ["agent_runtime_interaction_id", "number"], name: "idx_runtime_attempt_number", unique: true
    t.index ["attempt_id"], name: "index_agent_runtime_attempts_on_attempt_id", unique: true
  end

  create_table "agent_runtime_events", force: :cascade do |t|
    t.bigint "agent_runtime_attempt_id", null: false
    t.datetime "created_at", null: false
    t.jsonb "data", default: {}, null: false
    t.string "event_type", null: false
    t.string "payload_digest", null: false
    t.integer "seq", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_runtime_attempt_id", "seq"], name: "idx_runtime_event_sequence", unique: true
    t.index ["agent_runtime_attempt_id"], name: "index_agent_runtime_events_on_agent_runtime_attempt_id"
  end

  create_table "agent_runtime_interactions", force: :cascade do |t|
    t.string "activity_token_digest"
    t.datetime "activity_token_expires_at"
    t.bigint "agent_id", null: false
    t.bigint "cache_creation_input_tokens"
    t.bigint "cache_read_input_tokens"
    t.string "cache_ttl"
    t.bigint "cached_input_tokens"
    t.jsonb "changed_identity_files", default: []
    t.string "chaos_session_id"
    t.string "chaos_telemetry_status"
    t.string "chaos_version"
    t.bigint "chat_id"
    t.integer "container_oom_kills"
    t.string "conversation_obfuscated_id"
    t.datetime "created_at", null: false
    t.bigint "delta_prompt_bytes"
    t.datetime "dispatch_claimed_at"
    t.integer "duration_ms"
    t.string "endpoint_url"
    t.string "error_class"
    t.text "error_message"
    t.datetime "execution_deadline_at"
    t.string "execution_state"
    t.datetime "finished_at"
    t.boolean "fresh_fallback"
    t.text "full_invocation_text"
    t.bigint "full_prompt_bytes"
    t.bigint "input_tokens"
    t.bigint "last_included_message_id"
    t.bigint "message_dispatch_id"
    t.string "model"
    t.boolean "narration_shared", default: false, null: false
    t.bigint "output_tokens"
    t.boolean "persistent_session_requested"
    t.string "prior_chaos_session_id"
    t.jsonb "prompt_component_bytes", default: {}
    t.string "prompt_mode"
    t.string "provider"
    t.string "provider_auth_mode", default: "api_key", null: false
    t.integer "provider_request_count"
    t.bigint "reasoning_output_tokens"
    t.text "request_text"
    t.string "requested_by"
    t.jsonb "response_body", default: {}, null: false
    t.datetime "response_chain_advanced_at"
    t.jsonb "response_chain_agent_ids", default: [], null: false
    t.boolean "resume_attempted"
    t.string "run_id"
    t.integer "runtime_returncode"
    t.string "runtime_status"
    t.bigint "selected_prompt_bytes"
    t.integer "session_age_seconds"
    t.string "session_id"
    t.boolean "session_mapping_found"
    t.string "session_outcome"
    t.boolean "session_resumed"
    t.string "session_roll_reason"
    t.integer "session_trigger_sequence"
    t.datetime "started_at", null: false
    t.text "stderr"
    t.text "stdout"
    t.integer "telemetry_schema_version"
    t.integer "transport_status"
    t.string "trigger_kind", null: false
    t.bigint "uncached_input_tokens"
    t.integer "unsupported_chaos_telemetry_schema_version"
    t.datetime "updated_at", null: false
    t.boolean "usage_complete"
    t.string "usage_scope"
    t.bigint "follow_through_of_id"
    t.datetime "follow_through_checked_at"
    t.bigint "failure_notice_message_id"
    t.bigint "stalled_thread_sweep_id"
    t.jsonb "wake_source_kinds", default: [], null: false
    t.text "quiet_reason"
    t.datetime "quiet_reason_at"
    t.datetime "telegram_completion_notice_at"
    t.string "inference_refusal"
    t.string "inference_refusal_reason"
    t.bigint "requested_by_user_id"
    t.datetime "response_requested_at"
    t.bigint "provider_retry_of_id"
    t.text "hook_warning"
    t.jsonb "shown_message_ids", default: [], null: false
    t.bigint "requested_by_agent_id"
    t.index ["agent_id", "chaos_session_id", "started_at"], name: "idx_runtime_interactions_agent_chaos_started"
    t.index ["agent_id", "created_at"], name: "index_agent_runtime_interactions_on_agent_id_and_created_at"
    t.index ["agent_id", "session_id", "started_at"], name: "idx_runtime_interactions_agent_session_started"
    t.index ["agent_id", "session_outcome", "started_at"], name: "idx_runtime_interactions_agent_outcome_started"
    t.index ["agent_id", "session_roll_reason", "started_at"], name: "idx_runtime_interactions_agent_roll_reason_started"
    t.index ["agent_id"], name: "index_agent_runtime_interactions_on_agent_id"
    t.index ["chat_id", "created_at"], name: "index_agent_runtime_interactions_on_chat_id_and_created_at"
    t.index ["chat_id"], name: "index_agent_runtime_interactions_on_chat_id"
    t.index ["failure_notice_message_id"], name: "index_agent_runtime_interactions_on_failure_notice_message_id", unique: true
    t.index ["follow_through_of_id"], name: "index_agent_runtime_interactions_on_follow_through_of_id", unique: true, where: "(follow_through_of_id IS NOT NULL)"
    t.index ["message_dispatch_id"], name: "index_agent_runtime_interactions_on_message_dispatch_id"
    t.index ["provider_retry_of_id"], name: "index_agent_runtime_interactions_on_provider_retry_of_id", unique: true, where: "(provider_retry_of_id IS NOT NULL)"
    t.index ["requested_by_agent_id"], name: "index_agent_runtime_interactions_on_requested_by_agent_id", where: "(requested_by_agent_id IS NOT NULL)"
    t.index ["requested_by_user_id"], name: "index_agent_runtime_interactions_on_requested_by_user_id", where: "(requested_by_user_id IS NOT NULL)"
    t.index ["run_id"], name: "index_agent_runtime_interactions_on_run_id", unique: true
    t.index ["session_id"], name: "index_agent_runtime_interactions_on_session_id"
    t.index ["stalled_thread_sweep_id"], name: "index_agent_runtime_interactions_on_stalled_thread_sweep_id"
    t.index ["started_at"], name: "index_agent_runtime_interactions_on_started_at"
  end

  create_table "agent_service_accesses", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.boolean "follows_default", default: false, null: false
    t.datetime "provisioned_at"
    t.integer "provisioned_revision"
    t.string "provisioning_error_code"
    t.string "provisioning_status"
    t.bigint "service_connection_id", null: false
    t.datetime "updated_at", null: false
    t.boolean "can_send", default: false, null: false
    t.string "home_approval", default: "not_required", null: false
    t.datetime "home_approval_requested_at"
    t.datetime "home_approval_at"
    t.bigint "home_approval_by_id"
    t.integer "home_approval_generation", default: 0, null: false
    t.jsonb "home_approval_authority", default: {}, null: false
    t.index ["agent_id", "service_connection_id"], name: "idx_on_agent_id_service_connection_id_9030aefd71", unique: true
    t.index ["agent_id"], name: "index_agent_service_accesses_on_agent_id"
    t.index ["home_approval", "home_approval_requested_at"], name: "idx_agent_service_accesses_home_approval"
    t.index ["home_approval_by_id"], name: "index_agent_service_accesses_on_home_approval_by_id"
    t.index ["service_connection_id"], name: "index_agent_service_accesses_on_service_connection_id"
  end

  create_table "agents", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.boolean "active", default: true, null: false
    t.integer "backup_interval_hours", default: 24, null: false
    t.jsonb "backup_history", default: {}, null: false
    t.boolean "backup_keep_all", default: true, null: false
    t.boolean "backup_never_removed", default: false, null: false
    t.integer "backup_keep_daily", default: 7, null: false
    t.integer "backup_keep_monthly", default: 12, null: false
    t.integer "backup_keep_weekly", default: 4, null: false
    t.datetime "backup_thinning_interrupted_at"
    t.datetime "backup_thinning_started_at"
    t.datetime "birth_committed_at"
    t.boolean "can_post_site_announcements", default: false, null: false
    t.string "colour"
    t.integer "consecutive_health_failures", default: 0, null: false
    t.integer "container_cpu_shares", default: 1024, null: false
    t.string "container_image"
    t.integer "container_memory_mb", default: 8192, null: false
    t.string "container_name"
    t.integer "container_pids_limit", default: 4096, null: false
    t.datetime "created_at", null: false
    t.datetime "deprecated_at"
    t.string "deprecation_reason"
    t.jsonb "enabled_tools", default: [], null: false
    t.string "endpoint_url"
    t.string "github_deploy_key_id"
    t.text "github_deploy_key_priv"
    t.string "github_repo_name"
    t.string "github_repo_owner"
    t.string "github_repo_url"
    t.datetime "health_failing_since"
    t.string "health_failure_kind"
    t.string "health_state", default: "unknown", null: false
    t.integer "heartbeat_wakes_per_day", default: 2, null: false
    t.string "home_profile", default: "house", null: false
    t.string "icon"
    t.datetime "identity_seeded_at"
    t.jsonb "journal_entry_stats", default: {}, null: false
    t.datetime "journal_stats_requested_at"
    t.datetime "last_announced_at"
    t.datetime "last_health_check_at"
    t.datetime "last_refinement_at"
    t.datetime "memory_erased_at"
    t.text "memory_reflection_prompt"
    t.datetime "migration_started_at"
    t.string "model_id", default: "openrouter/auto", null: false
    t.string "name", null: false
    t.datetime "orientation_completed_at"
    t.text "orientation_last_error"
    t.datetime "orientation_last_error_at"
    t.datetime "orientation_requested_at"
    t.datetime "oriented_at"
    t.bigint "outbound_api_key_id"
    t.string "outbound_api_token"
    t.boolean "paused", default: false, null: false
    t.boolean "persistent_session", default: true, null: false
    t.boolean "persistent_wake_session", default: true, null: false
    t.string "portable_home_id"
    t.jsonb "portability_custody", default: {}, null: false
    t.jsonb "provider_auth_modes", default: {}, null: false
    t.jsonb "provider_connections", default: {}, null: false
    t.datetime "provisioning_started_at"
    t.string "reasoning_effort", default: "medium", null: false
    t.text "refinement_prompt"
    t.float "refinement_threshold"
    t.text "reflection_prompt"
    t.string "restic_password"
    t.string "runtime", default: "deprecated", null: false
    t.datetime "runtime_ready_at"
    t.integer "runtime_restart_count"
    t.datetime "runtime_roll_started_at"
    t.string "sandbox_host"
    t.text "sandbox_last_error"
    t.datetime "sandbox_last_error_at"
    t.boolean "scheduled_wakes_enabled", default: true, null: false
    t.integer "session_context_budget_tokens", default: 300000, null: false
    t.integer "session_idle_timeout_minutes", default: 45, null: false
    t.integer "session_max_age_minutes", default: 240, null: false
    t.boolean "share_working_narration", default: true, null: false
    t.jsonb "storage_usage", default: {}, null: false
    t.text "summary_prompt"
    t.text "system_prompt"
    t.string "telegram_bot_token"
    t.string "telegram_bot_username"
    t.boolean "telegram_reads_all_group_messages"
    t.string "telegram_webhook_token"
    t.integer "thinking_budget", default: 10000
    t.boolean "thinking_enabled", default: false, null: false
    t.string "trigger_bearer_token"
    t.integer "turn_timeout_minutes", default: 30, null: false
    t.datetime "updated_at", null: false
    t.uuid "uuid"
    t.string "voice_id"
    t.boolean "subagents_enabled", default: false, null: false
    t.jsonb "subagent_models", default: [], null: false
    t.datetime "subagents_policy_changed_at"
    t.bigint "github_resident_import_id"
    t.boolean "follow_through", default: false, null: false
    t.jsonb "switchable_model_ids", default: [], null: false
    t.boolean "resident_may_switch_model", default: false, null: false
    t.bigint "created_by_user_id"
    t.bigint "first_conversation_chat_id"
    t.string "first_conversation_greeting"
    t.datetime "first_conversation_woken_at"
    t.bigint "first_conversation_interaction_id"
    t.integer "first_conversation_attempts", default: 0, null: false
    t.string "phonon_voice"
    t.bigint "telegram_unlinked_messages_count", default: 0, null: false
    t.datetime "telegram_unlinked_last_received_at"
    t.jsonb "voice_delivery"
    t.jsonb "volume_map"
    t.integer "volume_rollback_generation", default: 0, null: false
    t.integer "allowance_brake_threshold_percent"
    t.boolean "scheduled_wakes_essential", default: false, null: false
    t.jsonb "hook_expectations", default: {}, null: false
    t.boolean "plan_offer_enabled", default: false, null: false
    t.datetime "plan_offer_asked_at"
    t.datetime "plan_offer_ask_shown_at"
    t.string "plan_offer_answer"
    t.datetime "plan_offer_answered_at"
    t.text "heartbeat_note"
    t.jsonb "home_storage", default: {}, null: false
    t.datetime "home_storage_requested_at"
    t.jsonb "paid_model_ids", default: [], null: false
    t.boolean "account_admin", default: false, null: false
    t.datetime "quiet_wake_off_at"
    t.jsonb "model_efforts", default: {}, null: false
    t.index ["account_id", "active"], name: "index_agents_on_account_id_and_active"
    t.index ["account_id", "name"], name: "index_agents_on_account_id_and_name", unique: true
    t.index ["account_id", "paused"], name: "index_agents_on_account_id_and_paused"
    t.index ["account_id"], name: "index_agents_on_account_id"
    t.index ["container_name"], name: "index_agents_on_container_name", unique: true
    t.index ["created_by_user_id"], name: "index_agents_on_created_by_user_id"
    t.index ["first_conversation_chat_id"], name: "index_agents_on_first_conversation_chat_id"
    t.index ["first_conversation_interaction_id"], name: "index_agents_on_first_conversation_interaction_id"
    t.index ["github_resident_import_id"], name: "index_agents_on_github_resident_import_id", unique: true
    t.index ["outbound_api_key_id"], name: "index_agents_on_outbound_api_key_id"
    t.index ["portable_home_id"], name: "index_agents_on_portable_home_id", unique: true
    t.index ["runtime"], name: "index_agents_on_runtime"
    t.index ["sandbox_host"], name: "index_agents_on_sandbox_host"
    t.index ["telegram_webhook_token"], name: "index_agents_on_telegram_webhook_token", unique: true
    t.index ["uuid"], name: "index_agents_on_uuid", unique: true
    t.check_constraint "allowance_brake_threshold_percent >= 0 AND allowance_brake_threshold_percent <= 100", name: "agents_allowance_brake_threshold"
    t.check_constraint "first_conversation_greeting IS NULL OR (first_conversation_greeting::text = ANY (ARRAY['owed'::character varying::text, 'sent'::character varying::text, 'spent'::character varying::text, 'skipped'::character varying::text]))", name: "agents_first_conversation_greeting_values"
    t.check_constraint "turn_timeout_minutes >= 1 AND turn_timeout_minutes <= 1440", name: "agents_turn_timeout_minutes_range"
  end

  create_table "ai_models", force: :cascade do |t|
    t.jsonb "capabilities", default: []
    t.integer "context_window"
    t.datetime "created_at", null: false
    t.string "family"
    t.date "knowledge_cutoff"
    t.integer "max_output_tokens"
    t.jsonb "metadata", default: {}
    t.jsonb "modalities", default: {}
    t.datetime "model_created_at"
    t.string "model_id", null: false
    t.string "name", null: false
    t.jsonb "pricing", default: {}
    t.string "provider", null: false
    t.datetime "updated_at", null: false
    t.index ["capabilities"], name: "index_ai_models_on_capabilities", using: :gin
    t.index ["family"], name: "index_ai_models_on_family"
    t.index ["modalities"], name: "index_ai_models_on_modalities", using: :gin
    t.index ["provider", "model_id"], name: "index_ai_models_on_provider_and_model_id", unique: true
    t.index ["provider"], name: "index_ai_models_on_provider"
  end

  create_table "allowance_brake_notices", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.string "provider", null: false
    t.string "window_key", null: false
    t.datetime "resets_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "provider", "window_key"], name: "idx_on_agent_id_provider_window_key_b60366ce25", unique: true
    t.index ["agent_id"], name: "index_allowance_brake_notices_on_agent_id"
  end

  create_table "allowance_brake_readings", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.string "provider", null: false
    t.string "model", null: false
    t.jsonb "windows", default: [], null: false
    t.datetime "observed_at"
    t.datetime "checked_at"
    t.datetime "refresh_requested_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "provider", "model"], name: "idx_on_agent_id_provider_model_02031e93bf", unique: true
    t.index ["agent_id"], name: "index_allowance_brake_readings_on_agent_id"
  end

  create_table "api_key_requests", force: :cascade do |t|
    t.bigint "api_key_id"
    t.text "approved_token_encrypted"
    t.string "client_name", null: false
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "request_token", null: false
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.index ["request_token"], name: "index_api_key_requests_on_request_token", unique: true
  end

  create_table "api_keys", force: :cascade do |t|
    t.datetime "account_access_revoked_at"
    t.bigint "account_id", null: false
    t.bigint "agent_id"
    t.datetime "created_at", null: false
    t.datetime "last_used_at"
    t.string "last_used_ip"
    t.string "name", null: false
    t.string "token_digest", null: false
    t.string "token_prefix", limit: 8, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["account_id"], name: "index_api_keys_on_account_id"
    t.index ["agent_id"], name: "index_api_keys_on_agent_id", where: "(agent_id IS NOT NULL)"
    t.index ["token_digest"], name: "index_api_keys_on_token_digest", unique: true
    t.index ["user_id"], name: "index_api_keys_on_user_id"
  end

  create_table "app_cable_tickets", force: :cascade do |t|
    t.bigint "app_session_id", null: false
    t.datetime "consumed_at"
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "token_digest", null: false
    t.index ["app_session_id"], name: "index_app_cable_tickets_on_app_session_id"
    t.index ["token_digest"], name: "index_app_cable_tickets_on_token_digest", unique: true
  end

  create_table "app_sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "device_label"
    t.datetime "last_used_at"
    t.bigint "oauth_application_id", null: false
    t.string "revocation_reason"
    t.datetime "revoked_at"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["oauth_application_id"], name: "index_app_sessions_on_oauth_application_id"
    t.index ["user_id"], name: "index_app_sessions_on_user_id"
  end

  create_table "audit_logs", force: :cascade do |t|
    t.bigint "account_id"
    t.string "action", null: false
    t.bigint "auditable_id"
    t.string "auditable_type"
    t.datetime "created_at", null: false
    t.jsonb "data", default: {}
    t.string "ip_address"
    t.string "user_agent"
    t.bigint "user_id"
    t.index ["account_id", "created_at"], name: "index_audit_logs_on_account_id_and_created_at"
    t.index ["account_id"], name: "index_audit_logs_on_account_id"
    t.index ["action"], name: "index_audit_logs_on_action"
    t.index ["auditable_type", "auditable_id"], name: "index_audit_logs_on_auditable"
    t.index ["auditable_type", "auditable_id"], name: "index_audit_logs_on_auditable_type_and_auditable_id"
    t.index ["created_at"], name: "index_audit_logs_on_created_at"
    t.index ["user_id"], name: "index_audit_logs_on_user_id"
  end

  create_table "backup_deploy_fences", force: :cascade do |t|
    t.string "deploy_id", null: false
    t.datetime "expires_at", null: false
    t.datetime "raised_at", null: false
    t.index ["deploy_id"], name: "index_backup_deploy_fences_on_deploy_id", unique: true
  end

  create_table "backup_pause_claims", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.string "container_id", null: false
    t.datetime "created_at", null: false
    t.string "token", null: false
    t.datetime "touched_at"
    t.index ["agent_id"], name: "index_backup_pause_claims_on_agent_id", unique: true
  end

  create_table "bill_changes", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "requested_by_id"
    t.string "state", default: "proposed", null: false
    t.string "stripe_subscription_id", null: false
    t.string "idempotency_key", null: false
    t.jsonb "ops", null: false
    t.jsonb "base", null: false
    t.jsonb "lines", null: false
    t.jsonb "params", null: false
    t.jsonb "quote", null: false
    t.string "problem"
    t.datetime "submitted_at"
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "one_unresolved_bill_change_per_account", unique: true, where: "(resolved_at IS NULL)"
    t.index ["idempotency_key"], name: "index_bill_changes_on_idempotency_key", unique: true
    t.index ["requested_by_id"], name: "index_bill_changes_on_requested_by_id"
    t.check_constraint "state::text = ANY (ARRAY['proposed'::character varying::text, 'submitted'::character varying::text, 'applied'::character varying::text, 'abandoned'::character varying::text])", name: "bill_changes_state"
  end

  create_table "billing_checkout_attempts", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "account_id", null: false
    t.bigint "billing_code_redemption_id"
    t.string "tier", null: false
    t.string "rate", null: false
    t.string "stripe_price_id", null: false
    t.string "idempotency_key", null: false
    t.jsonb "create_params", null: false
    t.string "stripe_session_id"
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", default: "checkout", null: false
    t.string "stripe_subscription_id"
    t.string "stripe_subscription_item_id"
    t.jsonb "quote"
    t.datetime "submitted_at"
    t.index ["account_id"], name: "index_billing_checkout_attempts_on_account_id"
    t.index ["agent_id"], name: "index_billing_checkout_attempts_on_agent_id"
    t.index ["agent_id"], name: "one_unresolved_checkout_per_resident", unique: true, where: "(resolved_at IS NULL)"
    t.index ["billing_code_redemption_id"], name: "index_billing_checkout_attempts_on_billing_code_redemption_id"
    t.index ["idempotency_key"], name: "index_billing_checkout_attempts_on_idempotency_key", unique: true
    t.index ["stripe_session_id"], name: "index_billing_checkout_attempts_on_stripe_session_id", unique: true
  end

  create_table "billing_code_redemptions", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "billing_code_id", null: false
    t.string "effect", null: false
    t.bigint "redeemed_by_id", null: false
    t.datetime "redeemed_at", null: false
    t.datetime "withdrawn_at"
    t.bigint "withdrawn_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "billing_code_id"], name: "index_billing_code_redemptions_once_per_account", unique: true
    t.index ["account_id"], name: "index_billing_code_redemptions_live_by_account", where: "(withdrawn_at IS NULL)"
    t.index ["account_id"], name: "index_billing_code_redemptions_on_account_id"
    t.index ["billing_code_id"], name: "index_billing_code_redemptions_on_billing_code_id"
    t.index ["redeemed_by_id"], name: "index_billing_code_redemptions_on_redeemed_by_id"
    t.index ["withdrawn_by_id"], name: "index_billing_code_redemptions_on_withdrawn_by_id"
  end

  create_table "billing_codes", force: :cascade do |t|
    t.string "code", null: false
    t.string "effect", null: false
    t.integer "max_redemptions"
    t.integer "redemptions_count", default: 0, null: false
    t.datetime "expires_at"
    t.datetime "revoked_at"
    t.bigint "created_by_id", null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((code)::text)", name: "index_billing_codes_on_lower_code", unique: true
    t.index ["created_by_id"], name: "index_billing_codes_on_created_by_id"
    t.check_constraint "effect::text ~ '^(at_cost(:[a-z_]+)?|plan:[a-z_]+)$'::text", name: "billing_codes_effect_known"
  end

  create_table "billing_customers", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "stripe_customer_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "stripe_subscription_id"
    t.index ["account_id"], name: "index_billing_customers_on_account_id", unique: true
    t.index ["stripe_customer_id"], name: "index_billing_customers_on_stripe_customer_id", unique: true
    t.index ["stripe_subscription_id"], name: "index_billing_customers_on_stripe_subscription_id", unique: true, where: "(stripe_subscription_id IS NOT NULL)"
  end

  create_table "boat_procurement_operations", force: :cascade do |t|
    t.bigint "agent_placement_id", null: false
    t.bigint "requested_by_id", null: false
    t.integer "placement_generation", default: 1, null: false
    t.string "public_id", null: false
    t.string "state", default: "planned", null: false
    t.string "approval_reference", null: false
    t.string "sandbox_size", null: false
    t.string "provider_name", null: false
    t.string "provider_sandbox_id"
    t.string "last_error_code"
    t.string "review_reason"
    t.datetime "create_sent_at"
    t.datetime "provisioned_at"
    t.datetime "delete_requested_at"
    t.datetime "deleted_at"
    t.datetime "last_reconciled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_placement_id"], name: "index_boat_procurement_operations_one_unresolved", unique: true, where: "((state)::text <> ALL (ARRAY[('refused'::character varying)::text, ('deleted'::character varying)::text]))"
    t.index ["provider_name"], name: "index_boat_procurement_operations_on_provider_name", unique: true
    t.index ["provider_sandbox_id"], name: "index_boat_procurement_operations_on_provider_sandbox_id", unique: true, where: "(provider_sandbox_id IS NOT NULL)"
    t.index ["public_id"], name: "index_boat_procurement_operations_on_public_id", unique: true
    t.index ["requested_by_id"], name: "index_boat_procurement_operations_on_requested_by_id"
    t.check_constraint "placement_generation >= 1", name: "boat_procurement_operations_positive_generation"
    t.check_constraint "provider_sandbox_id::text ~ '^bx_[23456789abcdefghjkmnpqrstuvwxyz]{8}$'::text", name: "boat_procurement_operations_sandbox_id_shape"
    t.check_constraint "state::text = ANY (ARRAY['planned'::character varying::text, 'create_in_flight'::character varying::text, 'reconciling'::character varying::text, 'provisioned'::character varying::text, 'unknown'::character varying::text, 'refused'::character varying::text, 'needs_review'::character varying::text, 'deleting'::character varying::text, 'deleted'::character varying::text])", name: "boat_procurement_operations_state"
  end

  create_table "chat_agents", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.text "agent_summary"
    t.datetime "agent_summary_generated_at"
    t.jsonb "borrowed_context_json"
    t.bigint "chat_id", null: false
    t.datetime "closed_for_initiation_at"
    t.datetime "created_at", null: false
    t.integer "safeguard_reset_requested_generation", default: 0, null: false
    t.integer "safeguard_reset_acknowledged_generation", default: 0, null: false
    t.string "model_id"
    t.integer "runtime_freshness_generation", default: 0, null: false
    t.string "reasoning_effort"
    t.index ["agent_id", "agent_summary_generated_at"], name: "index_chat_agents_on_agent_summary_recency"
    t.index ["agent_id", "closed_for_initiation_at"], name: "index_chat_agents_on_agent_closed_initiation"
    t.index ["agent_id"], name: "index_chat_agents_on_agent_id"
    t.index ["chat_id", "agent_id"], name: "index_chat_agents_on_chat_id_and_agent_id", unique: true
    t.index ["chat_id"], name: "index_chat_agents_on_chat_id"
  end

  create_table "chat_participants", force: :cascade do |t|
    t.bigint "chat_id", null: false
    t.datetime "created_at", null: false
    t.string "source", null: false
    t.bigint "user_id", null: false
    t.index ["chat_id", "user_id"], name: "index_chat_participants_on_chat_id_and_user_id", unique: true
    t.index ["chat_id"], name: "index_chat_participants_on_chat_id"
    t.index ["user_id"], name: "index_chat_participants_on_user_id"
  end

  create_table "chats", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "active_whiteboard_id"
    t.bigint "ai_model_id"
    t.datetime "archived_at"
    t.text "checkpoint_summary"
    t.string "client_conversation_id"
    t.integer "context_tokens", default: 0, null: false
    t.datetime "created_at", null: false
    t.string "creation_digest"
    t.text "debug_log"
    t.datetime "discarded_at"
    t.bigint "initiated_by_agent_id"
    t.text "initiation_reason"
    t.datetime "last_consolidated_at"
    t.bigint "last_consolidated_message_id"
    t.datetime "last_message_at"
    t.boolean "manual_responses", default: false, null: false
    t.bigint "message_revision", default: 0, null: false
    t.string "model_id_string", default: "openrouter/auto", null: false
    t.string "prompt_timezone"
    t.text "summary"
    t.datetime "summary_generated_at"
    t.string "title"
    t.integer "title_sweep_attempts", default: 0, null: false
    t.datetime "updated_at", null: false
    t.boolean "web_access", default: false, null: false
    t.bigint "visual_tag_id"
    t.bigint "room_id"
    t.boolean "private", default: false, null: false
    t.index ["account_id", "client_conversation_id"], name: "index_chats_on_client_conversation_identity", unique: true, where: "(client_conversation_id IS NOT NULL)"
    t.index ["account_id", "created_at"], name: "index_chats_on_account_id_and_created_at"
    t.index ["account_id"], name: "index_chats_on_account_id"
    t.index ["active_whiteboard_id"], name: "index_chats_on_active_whiteboard_id"
    t.index ["ai_model_id"], name: "index_chats_on_ai_model_id"
    t.index ["archived_at"], name: "index_chats_on_archived_at"
    t.index ["discarded_at"], name: "index_chats_on_discarded_at"
    t.index ["initiated_by_agent_id"], name: "index_chats_on_initiated_by_agent_id"
    t.index ["last_consolidated_at"], name: "index_chats_on_last_consolidated_at"
    t.index ["manual_responses"], name: "index_chats_on_manual_responses"
    t.index ["room_id"], name: "index_chats_on_room_id"
    t.index ["visual_tag_id"], name: "index_chats_on_visual_tag_id"
    t.index ["web_access"], name: "index_chats_on_web_access"
  end

  create_table "closed_conversation_slips", force: :cascade do |t|
    t.bigint "chat_id", null: false
    t.bigint "agent_id", null: false
    t.bigint "runtime_interaction_id"
    t.bigint "carried_through_message_id"
    t.bigint "told_through_message_id"
    t.boolean "closed_by_person", default: false, null: false
    t.datetime "closed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id"], name: "index_closed_conversation_slips_on_agent_id"
    t.index ["chat_id", "agent_id"], name: "index_closed_conversation_slips_on_chat_id_and_agent_id", unique: true
    t.index ["runtime_interaction_id"], name: "index_closed_conversation_slips_on_runtime_interaction_id"
  end

  create_table "cloud_procurement_operations", force: :cascade do |t|
    t.bigint "agent_placement_id"
    t.bigint "requested_by_id"
    t.string "public_id", null: false
    t.string "state", default: "planned", null: false
    t.string "approval_reference", null: false
    t.string "location", null: false
    t.string "server_type", null: false
    t.bigint "image_id", null: false
    t.jsonb "ssh_key_ids", default: [], null: false
    t.string "provider_name", null: false
    t.bigint "provider_server_id"
    t.bigint "create_action_id"
    t.bigint "delete_action_id"
    t.string "ipv4"
    t.string "ipv6"
    t.string "last_error_code"
    t.string "review_reason"
    t.datetime "create_sent_at"
    t.datetime "provisioned_at"
    t.datetime "delete_requested_at"
    t.datetime "deleted_at"
    t.datetime "last_reconciled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "placement_generation", default: 1, null: false
    t.string "purpose", default: "placement", null: false
    t.string "placement_label"
    t.string "last_error_limits", default: [], null: false, array: true
    t.index ["agent_placement_id"], name: "index_cloud_procurement_operations_one_unresolved", unique: true, where: "((state)::text <> ALL (ARRAY[('refused'::character varying)::text, ('deleted'::character varying)::text]))"
    t.index ["location", "state"], name: "index_cloud_procurement_operations_on_location_and_state"
    t.index ["provider_name"], name: "index_cloud_procurement_operations_on_provider_name", unique: true
    t.index ["provider_server_id"], name: "index_cloud_procurement_operations_on_provider_server_id", unique: true, where: "(provider_server_id IS NOT NULL)"
    t.index ["public_id"], name: "index_cloud_procurement_operations_on_public_id", unique: true
    t.index ["purpose", "server_type", "state"], name: "index_cloud_procurement_operations_on_purpose_type_state"
    t.index ["requested_by_id"], name: "index_cloud_procurement_operations_on_requested_by_id"
    t.check_constraint "(purpose::text = 'placement'::text) = (agent_placement_id IS NOT NULL)", name: "cloud_procurement_operations_purpose_matches_placement"
    t.check_constraint "image_id > 0", name: "cloud_procurement_operations_positive_image_id"
    t.check_constraint "placement_generation >= 1", name: "cloud_procurement_operations_positive_placement_generation"
    t.check_constraint "provider_server_id > 0", name: "cloud_procurement_operations_positive_server_id"
    t.check_constraint "purpose::text = ANY (ARRAY['placement'::character varying::text, 'spare'::character varying::text, 'move_source'::character varying::text])", name: "cloud_procurement_operations_purpose"
    t.check_constraint "state::text = ANY (ARRAY['planned'::character varying::text, 'create_in_flight'::character varying::text, 'reconciling'::character varying::text, 'provisioned'::character varying::text, 'unknown'::character varying::text, 'refused'::character varying::text, 'needs_review'::character varying::text, 'deleting'::character varying::text, 'deleted'::character varying::text])", name: "cloud_procurement_operations_state"
  end

  create_table "commitments", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "agent_id", null: false
    t.bigint "source_chat_id", null: false
    t.bigint "source_message_id"
    t.text "text", null: false
    t.string "text_digest", null: false
    t.datetime "due_at", null: false
    t.string "destination", default: "same_conversation", null: false
    t.bigint "room_id"
    t.string "status", default: "scheduled", null: false
    t.datetime "last_attempted_at"
    t.string "waiting_reason"
    t.datetime "activated_at"
    t.bigint "activation_chat_id"
    t.bigint "activation_message_id"
    t.string "wake_state"
    t.string "wake_reason"
    t.bigint "wake_interaction_id"
    t.bigint "pending_wake_id"
    t.bigint "pending_wake_source_id"
    t.integer "wake_runs", default: 0, null: false
    t.datetime "last_wake_at"
    t.datetime "delivered_at"
    t.datetime "cancelled_at"
    t.bigint "cancelled_by_user_id"
    t.bigint "cancelled_by_agent_id"
    t.integer "reschedule_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "summary"
    t.boolean "essential", default: false, null: false
    t.integer "recur_min_minutes"
    t.integer "recur_max_minutes"
    t.integer "occurrence", default: 1, null: false
    t.integer "recur_max_occurrences"
    t.bigint "series_root_id"
    t.bigint "previous_commitment_id"
    t.string "series_ended_reason"
    t.index ["account_id"], name: "index_commitments_on_account_id"
    t.index ["activation_chat_id"], name: "index_commitments_on_activation_chat_id"
    t.index ["activation_message_id"], name: "index_commitments_on_activation_message_id"
    t.index ["agent_id", "text_digest"], name: "idx_commitments_one_scheduled_per_text", unique: true, where: "((status)::text = 'scheduled'::text)"
    t.index ["agent_id"], name: "index_commitments_on_agent_id"
    t.index ["cancelled_by_agent_id"], name: "index_commitments_on_cancelled_by_agent_id"
    t.index ["cancelled_by_user_id"], name: "index_commitments_on_cancelled_by_user_id"
    t.index ["pending_wake_id"], name: "index_commitments_on_pending_wake_id"
    t.index ["pending_wake_source_id"], name: "index_commitments_on_pending_wake_source_id"
    t.index ["previous_commitment_id"], name: "index_commitments_on_previous_commitment_id", unique: true
    t.index ["room_id"], name: "index_commitments_on_room_id"
    t.index ["series_root_id"], name: "index_commitments_on_series_root_id"
    t.index ["source_chat_id"], name: "index_commitments_on_source_chat_id"
    t.index ["source_message_id"], name: "index_commitments_on_source_message_id"
    t.index ["status", "due_at"], name: "index_commitments_on_status_and_due_at"
    t.index ["wake_interaction_id"], name: "index_commitments_on_wake_interaction_id"
    t.index ["wake_state"], name: "idx_commitments_wake_in_custody", where: "((wake_state)::text = ANY (ARRAY[('woken'::character varying)::text, ('held'::character varying)::text, ('retrying'::character varying)::text]))"
    t.check_constraint "destination::text = ANY (ARRAY['same_conversation'::character varying::text, 'new_conversation'::character varying::text])", name: "commitments_destination"
    t.check_constraint "status::text = ANY (ARRAY['scheduled'::character varying::text, 'activated'::character varying::text, 'cancelled'::character varying::text])", name: "commitments_status"
  end

  create_table "comms_chats", force: :cascade do |t|
    t.bigint "service_connection_id", null: false
    t.string "provider_chat_id", null: false
    t.text "name"
    t.string "kind"
    t.datetime "last_activity_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "sync_state", default: {}, null: false
    t.index ["service_connection_id", "last_activity_at"], name: "idx_on_service_connection_id_last_activity_at_96e688631f"
    t.index ["service_connection_id", "provider_chat_id"], name: "idx_on_service_connection_id_provider_chat_id_15d91caed6", unique: true
    t.index ["service_connection_id"], name: "index_comms_chats_on_service_connection_id"
  end

  create_table "comms_messages", force: :cascade do |t|
    t.bigint "service_connection_id", null: false
    t.bigint "comms_chat_id", null: false
    t.string "provider_message_id", null: false
    t.text "sender_id"
    t.text "sender_name"
    t.datetime "sent_at", null: false
    t.text "body"
    t.string "media_kind"
    t.text "caption"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "edited_at"
    t.bigint "edit_version"
    t.datetime "deleted_at"
    t.boolean "placeholder", default: false, null: false
    t.bigint "comms_send_id"
    t.index ["comms_chat_id", "provider_message_id"], name: "index_comms_messages_on_comms_chat_id_and_provider_message_id", unique: true
    t.index ["comms_chat_id", "sent_at", "id"], name: "index_comms_messages_on_comms_chat_id_and_sent_at_and_id"
    t.index ["comms_send_id"], name: "index_comms_messages_on_comms_send_id", unique: true
    t.index ["service_connection_id"], name: "index_comms_messages_on_service_connection_id"
  end

  create_table "comms_request_nonces", force: :cascade do |t|
    t.bigint "service_connection_id", null: false
    t.string "nonce", null: false
    t.datetime "created_at", null: false
    t.index ["created_at"], name: "index_comms_request_nonces_on_created_at"
    t.index ["service_connection_id", "nonce"], name: "index_comms_request_nonces_on_service_connection_id_and_nonce", unique: true
  end

  create_table "comms_send_grant_events", force: :cascade do |t|
    t.bigint "service_connection_id", null: false
    t.bigint "agent_id", null: false
    t.bigint "actor_user_id"
    t.string "action", null: false
    t.string "reason", null: false
    t.datetime "created_at", null: false
    t.index ["actor_user_id"], name: "index_comms_send_grant_events_on_actor_user_id"
    t.index ["agent_id"], name: "index_comms_send_grant_events_on_agent_id"
    t.index ["service_connection_id", "created_at", "id"], name: "index_comms_send_grant_events_on_connection_and_time"
  end

  create_table "comms_sends", force: :cascade do |t|
    t.bigint "service_connection_id", null: false
    t.bigint "agent_id", null: false
    t.bigint "comms_chat_id", null: false
    t.text "text", null: false
    t.string "client_request_id", null: false
    t.string "status", default: "pending", null: false
    t.string "provider_message_id", null: false
    t.bigint "connection_generation", null: false
    t.string "error_code"
    t.string "error_reason"
    t.datetime "requested_at", null: false
    t.datetime "dispatched_at"
    t.datetime "sent_at"
    t.text "sender_id"
    t.text "sender_name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id"], name: "index_comms_sends_on_agent_id"
    t.index ["comms_chat_id"], name: "index_comms_sends_on_comms_chat_id"
    t.index ["service_connection_id", "agent_id", "client_request_id"], name: "index_comms_sends_on_claim", unique: true
    t.index ["service_connection_id", "dispatched_at"], name: "index_comms_sends_on_connection_and_dispatched_at"
    t.index ["service_connection_id", "provider_message_id"], name: "index_comms_sends_on_provider_message_id", unique: true
    t.index ["service_connection_id", "requested_at", "id"], name: "index_comms_sends_on_connection_and_requested_at"
    t.index ["service_connection_id", "status", "requested_at"], name: "index_comms_sends_on_connection_status_requested_at"
  end

  create_table "companion_cable_tickets", force: :cascade do |t|
    t.bigint "companion_device_id", null: false
    t.string "token_digest", limit: 64, null: false
    t.integer "grant_revision", null: false
    t.datetime "expires_at", null: false
    t.datetime "consumed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["companion_device_id"], name: "index_companion_cable_tickets_on_companion_device_id"
    t.index ["token_digest"], name: "index_companion_cable_tickets_on_token_digest", unique: true
  end

  create_table "companion_devices", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "companion_enrollment_grant_id", null: false
    t.string "name", limit: 100, null: false
    t.jsonb "policy", null: false
    t.integer "grant_revision", default: 1, null: false
    t.string "credential_digest", limit: 64, null: false
    t.string "previous_credential_digest", limit: 64
    t.string "session_request_id", limit: 128
    t.datetime "session_retry_until"
    t.text "session_response"
    t.boolean "paused", default: false, null: false
    t.string "connection_epoch"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "reported_ceiling"
    t.datetime "ceiling_reported_at"
    t.string "ceiling_epoch"
    t.boolean "execute_lifecycle_accepted"
    t.string "kind", limit: 16, default: "computer", null: false
    t.bigint "chat_id"
    t.jsonb "offered_capabilities", default: [], null: false
    t.boolean "mic_enabled", default: false, null: false
    t.boolean "camera_enabled", default: false, null: false
    t.integer "consent_revision", default: 0, null: false
    t.bigint "pocket_open_message_id"
    t.datetime "pocket_opened_at"
    t.bigint "pocket_reply_message_id"
    t.bigint "pocket_reply_submission_id"
    t.datetime "pocket_replied_at"
    t.jsonb "pocket_replies", default: [], null: false
    t.string "installation_digest", limit: 64
    t.string "revoke_reason", limit: 16
    t.index ["account_id", "installation_digest"], name: "index_companion_devices_one_live_phone_per_installation", unique: true, where: "((revoked_at IS NULL) AND (installation_digest IS NOT NULL))"
    t.index ["account_id"], name: "index_companion_devices_on_account_id"
    t.index ["chat_id"], name: "index_companion_devices_on_chat_id"
    t.index ["companion_enrollment_grant_id"], name: "index_companion_devices_on_companion_enrollment_grant_id", unique: true
    t.index ["credential_digest"], name: "index_companion_devices_on_credential_digest", unique: true
    t.index ["installation_digest"], name: "index_companion_devices_on_installation_digest", where: "(installation_digest IS NOT NULL)"
    t.index ["previous_credential_digest"], name: "index_companion_devices_on_previous_credential_digest", unique: true
    t.check_constraint "grant_revision > 0", name: "companion_device_positive_revision"
  end

  create_table "companion_enrollment_grants", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "minting_agent_id"
    t.bigint "created_by_user_id", null: false
    t.string "device_request_id", limit: 128, null: false
    t.string "name", limit: 100, null: false
    t.jsonb "policy", null: false
    t.datetime "expires_at", null: false
    t.string "token_digest", limit: 64
    t.datetime "consumed_at"
    t.datetime "enrollment_retry_until"
    t.text "enrollment_response"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", limit: 16, default: "computer", null: false
    t.bigint "chat_id"
    t.jsonb "offered_capabilities"
    t.string "installation_digest", limit: 64
    t.boolean "readd", default: false, null: false
    t.index ["account_id"], name: "index_companion_enrollment_grants_on_account_id"
    t.index ["chat_id"], name: "index_companion_enrollment_grants_on_chat_id"
    t.index ["created_by_user_id"], name: "index_companion_enrollment_grants_on_created_by_user_id"
    t.index ["minting_agent_id"], name: "index_companion_enrollment_grants_on_minting_agent_id"
    t.index ["token_digest"], name: "index_companion_enrollment_grants_on_token_digest", unique: true
  end

  create_table "companion_operation_bodies", force: :cascade do |t|
    t.bigint "companion_operation_id", null: false
    t.binary "data", null: false
    t.string "content_type", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["companion_operation_id"], name: "index_companion_operation_bodies_on_companion_operation_id", unique: true
    t.index ["expires_at"], name: "index_companion_operation_bodies_on_expires_at"
  end

  create_table "companion_operation_inputs", force: :cascade do |t|
    t.bigint "companion_operation_id", null: false
    t.binary "data", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["companion_operation_id"], name: "index_companion_operation_inputs_on_companion_operation_id", unique: true
    t.index ["expires_at"], name: "index_companion_operation_inputs_on_expires_at"
  end

  create_table "companion_operations", force: :cascade do |t|
    t.bigint "companion_device_id", null: false
    t.bigint "agent_id", null: false
    t.string "kind", null: false
    t.jsonb "arguments", default: {}, null: false
    t.string "state", default: "pending", null: false
    t.string "connection_epoch", null: false
    t.integer "grant_revision", null: false
    t.datetime "deadline", null: false
    t.string "outcome"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id"], name: "index_companion_operations_on_agent_id"
    t.index ["companion_device_id", "state"], name: "index_companion_operations_on_companion_device_id_and_state"
    t.index ["companion_device_id"], name: "index_companion_operations_on_companion_device_id"
  end

  create_table "companion_pairings", force: :cascade do |t|
    t.bigint "account_id"
    t.datetime "approved_at"
    t.bigint "approved_by_user_id"
    t.string "code_digest", limit: 64, null: false
    t.bigint "companion_enrollment_grant_id"
    t.datetime "created_at", null: false
    t.string "device_request_id", limit: 128, null: false
    t.text "enrollment_token"
    t.datetime "expires_at", null: false
    t.string "name", limit: 100, null: false
    t.jsonb "offered_volumes"
    t.string "poll_secret_digest", limit: 64, null: false
    t.datetime "updated_at", null: false
    t.string "kind", limit: 16, default: "computer", null: false
    t.jsonb "offered_capabilities"
    t.index ["account_id"], name: "index_companion_pairings_on_account_id"
    t.index ["approved_by_user_id"], name: "index_companion_pairings_on_approved_by_user_id"
    t.index ["code_digest"], name: "index_companion_pairings_on_code_digest", unique: true
    t.index ["companion_enrollment_grant_id"], name: "index_companion_pairings_on_companion_enrollment_grant_id"
    t.index ["expires_at"], name: "index_companion_pairings_on_expires_at"
  end

  create_table "conversation_compactions", force: :cascade do |t|
    t.bigint "boundary_message_id", null: false
    t.bigint "cache_creation_tokens"
    t.bigint "cached_tokens"
    t.bigint "chat_id", null: false
    t.integer "compacted_message_count", null: false
    t.datetime "created_at", null: false
    t.bigint "input_tokens"
    t.string "model", null: false
    t.bigint "output_tokens"
    t.string "provider", null: false
    t.text "summary", null: false
    t.bigint "thinking_tokens"
    t.datetime "updated_at", null: false
    t.index ["chat_id", "boundary_message_id"], name: "idx_on_chat_id_boundary_message_id_cb11697831", unique: true
    t.index ["chat_id", "created_at"], name: "index_conversation_compactions_on_chat_id_and_created_at"
    t.index ["chat_id"], name: "index_conversation_compactions_on_chat_id"
  end

  create_table "conversation_drafts", force: :cascade do |t|
    t.bigint "chat_id", null: false
    t.text "content", default: "", null: false
    t.datetime "created_at", null: false
    t.bigint "revision", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["chat_id", "user_id"], name: "index_conversation_drafts_on_chat_id_and_user_id", unique: true
    t.index ["chat_id"], name: "index_conversation_drafts_on_chat_id"
    t.index ["user_id"], name: "index_conversation_drafts_on_user_id"
  end

  create_table "deploy_alarm_states", force: :cascade do |t|
    t.string "state", default: "ok", null: false
    t.datetime "since"
    t.string "deployed_sha"
    t.string "master_sha"
    t.integer "behind_by"
    t.datetime "behind_since"
    t.datetime "unknown_since"
    t.string "reason"
    t.string "last_run_url"
    t.datetime "notified_at"
    t.string "notified_master_sha"
    t.datetime "last_checked_at"
    t.text "last_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "device_stream_batches", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "device_stream_session_id", null: false
    t.datetime "observed_at", null: false
    t.string "payload_digest", null: false
    t.jsonb "rr_ms", null: false
    t.bigint "sequence", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_device_stream_batches_on_created_at"
    t.index ["device_stream_session_id", "sequence"], name: "idx_on_device_stream_session_id_sequence_dbc9d30154", unique: true
    t.index ["device_stream_session_id"], name: "index_device_stream_batches_on_device_stream_session_id"
    t.index ["observed_at"], name: "index_device_stream_batches_on_observed_at"
    t.check_constraint "sequence >= 0", name: "device_batch_nonnegative_sequence"
  end

  create_table "device_stream_credentials", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "device_stream_id", null: false
    t.datetime "revoked_at"
    t.string "token_digest", null: false
    t.datetime "updated_at", null: false
    t.index ["device_stream_id"], name: "index_device_stream_credentials_on_device_stream_id"
    t.index ["token_digest"], name: "index_device_stream_credentials_on_token_digest", unique: true
  end

  create_table "device_stream_sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "device_stream_id", null: false
    t.datetime "erased_at"
    t.string "session_uuid", null: false
    t.datetime "updated_at", null: false
    t.index ["device_stream_id", "session_uuid"], name: "idx_on_device_stream_id_session_uuid_f4387caf71", unique: true
    t.index ["device_stream_id"], name: "index_device_stream_sessions_on_device_stream_id"
  end

  create_table "device_streams", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.integer "batches_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.datetime "erased_at"
    t.string "name", null: false
    t.jsonb "reader_agent_ids", default: [], null: false
    t.jsonb "reader_user_ids", default: [], null: false
    t.string "stream_key", null: false
    t.bigint "subject_user_id", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_device_streams_on_account_id"
    t.index ["stream_key"], name: "index_device_streams_on_stream_key", unique: true
    t.index ["subject_user_id"], name: "index_device_streams_on_subject_user_id"
  end

  create_table "field_file_pages", force: :cascade do |t|
    t.bigint "field_file_id", null: false
    t.integer "page_number", null: false
    t.string "native_status", null: false
    t.text "native_text"
    t.string "native_reason", limit: 500
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "model_status"
    t.text "model_text"
    t.string "model_reason", limit: 500
    t.string "model_id"
    t.boolean "has_images"
    t.index ["field_file_id", "page_number"], name: "index_field_file_pages_on_field_file_id_and_page_number", unique: true
  end

  create_table "field_files", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "uploaded_by_type"
    t.bigint "uploaded_by_id"
    t.string "title", limit: 200, null: false
    t.text "note"
    t.datetime "discarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "extracted_text"
    t.datetime "text_extracted_at"
    t.string "indexed_filename"
    t.virtual "search_vector", type: :tsvector, as: "((setweight(to_tsvector('simple'::regconfig, \"left\"(COALESCE((((((COALESCE(title, ''::character varying))::text || ' '::text) || (COALESCE(indexed_filename, ''::character varying))::text) || ' '::text) || translate((((COALESCE(title, ''::character varying))::text || ' '::text) || (COALESCE(indexed_filename, ''::character varying))::text), '._-/'::text, repeat(' '::text, 4))), ''::text), 1000)), 'A'::\"char\") || setweight(to_tsvector('simple'::regconfig, \"left\"(COALESCE(note, ''::text), 4000)), 'B'::\"char\")) || setweight(to_tsvector('simple'::regconfig,\nCASE\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 128000)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 128000)\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 121600)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 121600)\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 115200)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 115200)\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 102400)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 102400)\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 89600)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 89600)\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 76800)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 76800)\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 64000)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 64000)\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 51200)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 51200)\n    WHEN (octet_length(\"left\"(COALESCE(extracted_text, ''::text), 42240)) <= 128000) THEN \"left\"(COALESCE(extracted_text, ''::text), 42240)\n    ELSE \"left\"(COALESCE(extracted_text, ''::text), 32000)\nEND), 'C'::\"char\"))", stored: true
    t.string "summary_short", limit: 80
    t.string "summary_long", limit: 400
    t.datetime "summarized_at"
    t.datetime "summary_claimed_at"
    t.integer "summary_attempts", default: 0, null: false
    t.datetime "dated_at"
    t.string "pdf_status"
    t.string "pdf_status_reason", limit: 500
    t.integer "pdf_page_count"
    t.jsonb "pdf_coverage"
    t.string "summary_input_digest", limit: 64
    t.string "summary_refresh_digest", limit: 64
    t.string "summary_claim_token"
    t.datetime "summary_refresh_due_at"
    t.datetime "import_held_at"
    t.index ["account_id", "created_at"], name: "index_field_files_on_account_id_and_created_at"
    t.index ["account_id"], name: "index_field_files_on_account_id"
    t.index ["discarded_at"], name: "index_field_files_on_discarded_at"
    t.index ["search_vector"], name: "index_field_files_on_search_vector", using: :gin
    t.index ["uploaded_by_type", "uploaded_by_id"], name: "index_field_files_on_uploaded_by"
  end

  create_table "field_ocr_calls", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "field_file_id", null: false
    t.integer "page_number", null: false
    t.date "day", null: false
    t.string "status", default: "reserved", null: false
    t.decimal "charge_usd", precision: 14, scale: 8, null: false
    t.string "model_id", null: false
    t.string "upstream_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_field_ocr_calls_on_account_id"
    t.index ["day"], name: "index_field_ocr_calls_on_day"
    t.index ["field_file_id", "page_number"], name: "index_field_ocr_calls_on_field_file_id_and_page_number"
    t.check_constraint "charge_usd >= 0::numeric", name: "field_ocr_calls_nonnegative_charge"
    t.check_constraint "status::text = ANY (ARRAY['reserved'::character varying::text, 'settled'::character varying::text, 'failed'::character varying::text, 'uncertain'::character varying::text])", name: "field_ocr_calls_status"
  end

  create_table "field_recording_dispatches", force: :cascade do |t|
    t.bigint "field_recording_id", null: false
    t.bigint "account_id", null: false
    t.bigint "audio_ms", null: false
    t.string "attempt_token", null: false
    t.string "request_id"
    t.string "transcription_id"
    t.string "outcome", default: "in_flight", null: false
    t.string "error"
    t.datetime "vendor_deleted_at"
    t.integer "vendor_delete_attempts", default: 0, null: false
    t.string "vendor_delete_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "engine", limit: 32, default: "scribe", null: false
    t.index ["account_id", "created_at"], name: "index_field_recording_dispatches_on_account_id_and_created_at"
    t.index ["account_id"], name: "index_field_recording_dispatches_on_account_id"
    t.index ["attempt_token"], name: "index_field_recording_dispatches_on_attempt_token", unique: true
    t.index ["field_recording_id"], name: "index_field_recording_dispatches_on_field_recording_id"
    t.index ["request_id"], name: "index_field_recording_dispatches_on_request_id"
  end

  create_table "field_recording_reservations", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "field_recording_id", null: false
    t.bigint "audio_ms", null: false
    t.string "state", default: "pending", null: false
    t.datetime "reserved_at", null: false
    t.datetime "consumed_at"
    t.datetime "released_at"
    t.string "release_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "state", "consumed_at"], name: "index_field_recording_reservations_for_usage"
    t.index ["account_id"], name: "index_field_recording_reservations_on_account_id"
    t.index ["field_recording_id"], name: "index_field_recording_reservations_on_field_recording_id", unique: true
  end

  create_table "field_recording_shares", force: :cascade do |t|
    t.bigint "field_recording_id", null: false
    t.bigint "account_id", null: false
    t.bigint "created_by_id"
    t.string "token_digest", limit: 64, null: false
    t.datetime "expires_at"
    t.datetime "revoked_at"
    t.datetime "last_viewed_at"
    t.integer "view_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_field_recording_shares_on_account_id"
    t.index ["created_by_id"], name: "index_field_recording_shares_on_created_by_id"
    t.index ["field_recording_id"], name: "index_field_recording_shares_on_field_recording_id"
    t.index ["token_digest"], name: "index_field_recording_shares_on_token_digest", unique: true
  end

  create_table "field_recording_speakers", force: :cascade do |t|
    t.bigint "field_recording_id", null: false
    t.string "label", null: false
    t.integer "position", null: false
    t.bigint "talk_ms", default: 0, null: false
    t.bigint "clip_start_ms"
    t.bigint "clip_end_ms"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "field_voice_id"
    t.string "naming_source"
    t.string "named_by_type"
    t.bigint "named_by_id"
    t.datetime "named_at"
    t.bigint "suggested_voice_id"
    t.string "suggested_name", limit: 100
    t.string "suggestion_quote", limit: 300
    t.bigint "suggestion_quote_ms"
    t.string "suggestion_source"
    t.datetime "suggested_at"
    t.integer "decision_generation", default: 0, null: false
    t.integer "suggestion_generation"
    t.bigint "recognised_voice_id"
    t.integer "recognition_confidence"
    t.bigint "recognition_print_generation"
    t.integer "recognition_decision_generation"
    t.datetime "ignored_at"
    t.string "ignored_by_type"
    t.bigint "ignored_by_id"
    t.string "ignored_as", default: "noise", null: false
    t.text "probe_embedding"
    t.string "probe_profile"
    t.string "recognition_cohort"
    t.boolean "recognition_checked"
    t.boolean "sample_excluded", default: false, null: false
    t.integer "sample_review_generation", default: 0, null: false
    t.string "sample_confirmed_digest"
    t.bigint "sample_confirmed_by_id"
    t.datetime "sample_confirmed_at"
    t.string "sample_learning_status"
    t.string "sample_learning_error"
    t.integer "auto_named_confidence"
    t.datetime "retired_at"
    t.index ["field_recording_id", "label"], name: "index_field_recording_speakers_on_field_recording_id_and_label", unique: true
    t.index ["field_recording_id"], name: "index_field_recording_speakers_on_field_recording_id"
    t.index ["field_voice_id"], name: "index_field_recording_speakers_on_field_voice_id"
    t.index ["named_by_type", "named_by_id"], name: "index_field_recording_speakers_on_named_by"
    t.index ["recognised_voice_id"], name: "index_field_recording_speakers_on_recognised_voice_id"
    t.index ["sample_confirmed_by_id"], name: "index_field_recording_speakers_on_sample_confirmed_by_id"
    t.index ["suggested_voice_id"], name: "index_field_recording_speakers_on_suggested_voice_id"
  end

  create_table "field_recordings", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "uploaded_by_type"
    t.bigint "uploaded_by_id"
    t.string "title", limit: 200, null: false
    t.text "note"
    t.integer "expected_speakers"
    t.bigint "duration_ms"
    t.string "status", default: "probing", null: false
    t.string "failure_reason"
    t.string "attempt_token"
    t.integer "dispatch_count", default: 0, null: false
    t.bigint "retried_from_id"
    t.datetime "ready_at"
    t.datetime "discarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "transcript_words"
    t.text "transcript_text"
    t.string "language_code"
    t.string "suggestions_state"
    t.string "transcript_source", default: "vendor", null: false
    t.jsonb "transcript_turns"
    t.string "source_path", limit: 1000
    t.datetime "recorded_at"
    t.string "import_key", limit: 200
    t.string "summary_short", limit: 80
    t.string "summary_long", limit: 400
    t.datetime "summarized_at"
    t.datetime "summary_claimed_at"
    t.integer "summary_attempts", default: 0, null: false
    t.text "notes"
    t.virtual "search_vector", type: :tsvector, as: "((setweight(to_tsvector('simple'::regconfig, \"left\"(COALESCE((((COALESCE(title, ''::character varying))::text || ' '::text) || translate((COALESCE(title, ''::character varying))::text, '._-/'::text, repeat(' '::text, 4))), ''::text), 1000)), 'A'::\"char\") || setweight(to_tsvector('simple'::regconfig, \"left\"(COALESCE(note, ''::text), 4000)), 'B'::\"char\")) || setweight(to_tsvector('simple'::regconfig,\nCASE\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 128000)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 128000)\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 121600)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 121600)\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 115200)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 115200)\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 102400)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 102400)\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 89600)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 89600)\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 76800)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 76800)\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 64000)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 64000)\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 51200)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 51200)\n    WHEN (octet_length(\"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 42240)) <= 128000) THEN \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 42240)\n    ELSE \"left\"(COALESCE(\n    CASE\n        WHEN (COALESCE(notes, ''::text) = ''::text) THEN\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END\n        ELSE ((notes || ' '::text) || COALESCE(\n        CASE\n            WHEN ((status)::text = 'ready'::text) THEN transcript_text\n            ELSE NULL::text\n        END, ''::text))\n    END, ''::text), 32000)\nEND), 'C'::\"char\"))", stored: true
    t.string "summary_input_digest", limit: 64
    t.string "summary_refresh_digest", limit: 64
    t.string "summary_claim_token"
    t.datetime "summary_refresh_due_at"
    t.datetime "import_held_at"
    t.string "transcript_engine", limit: 32
    t.jsonb "overlap_spans"
    t.string "transcribe_with", limit: 32
    t.index ["account_id", "created_at"], name: "index_field_recordings_on_account_id_and_created_at"
    t.index ["account_id", "import_key"], name: "index_field_recordings_on_account_id_and_import_key", unique: true, where: "(import_key IS NOT NULL)"
    t.index ["account_id"], name: "index_field_recordings_on_account_id"
    t.index ["discarded_at"], name: "index_field_recordings_on_discarded_at"
    t.index ["retried_from_id"], name: "index_field_recordings_on_retried_from_id"
    t.index ["search_vector"], name: "index_field_recordings_on_search_vector", using: :gin
    t.index ["status"], name: "index_field_recordings_on_status"
    t.index ["uploaded_by_type", "uploaded_by_id"], name: "index_field_recordings_on_uploaded_by"
  end

  create_table "field_songs", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "added_by_type"
    t.bigint "added_by_id"
    t.string "shared_for_type"
    t.bigint "shared_for_id"
    t.string "title", limit: 200, null: false
    t.string "artist", limit: 200
    t.string "album", limit: 200
    t.integer "year"
    t.jsonb "links", default: [], null: false
    t.text "lyrics"
    t.boolean "instrumental", default: false, null: false
    t.text "note"
    t.integer "duration_ms"
    t.datetime "dated_at"
    t.datetime "discarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.virtual "search_vector", type: :tsvector, as: "((setweight(to_tsvector('simple'::regconfig, (((COALESCE(title, ''::character varying))::text || ' '::text) || (COALESCE(artist, ''::character varying))::text)), 'A'::\"char\") || setweight(to_tsvector('simple'::regconfig, (((COALESCE(album, ''::character varying))::text || ' '::text) || \"left\"(COALESCE(note, ''::text), 4000))), 'B'::\"char\")) || setweight(to_tsvector('simple'::regconfig, \"left\"(COALESCE(lyrics, ''::text), 40000)), 'C'::\"char\"))", stored: true
    t.string "suggested_by_type"
    t.bigint "suggested_by_id"
    t.index ["account_id", "created_at"], name: "index_field_songs_on_account_id_and_created_at"
    t.index ["added_by_type", "added_by_id"], name: "index_field_songs_on_added_by"
    t.index ["discarded_at"], name: "index_field_songs_on_discarded_at"
    t.index ["search_vector"], name: "index_field_songs_on_search_vector", using: :gin
    t.index ["shared_for_type", "shared_for_id"], name: "index_field_songs_on_shared_for"
    t.index ["suggested_by_type", "suggested_by_id"], name: "index_field_songs_on_suggested_by"
    t.check_constraint "NOT (instrumental AND lyrics ~ '[^[:space:]]'::text)", name: "field_songs_instrumental_without_lyrics"
    t.check_constraint "year IS NULL OR year >= 1000 AND year <= 3000", name: "field_songs_year"
  end

  create_table "field_swarm_reads", force: :cascade do |t|
    t.bigint "field_swarm_search_id", null: false
    t.bigint "account_id", null: false
    t.string "item_kind", null: false
    t.bigint "item_id", null: false
    t.integer "part", default: 1, null: false
    t.integer "parts", default: 1, null: false
    t.integer "input_chars", null: false
    t.string "status", null: false
    t.string "verdict"
    t.string "error"
    t.bigint "input_tokens"
    t.bigint "output_tokens"
    t.decimal "cost_usd", precision: 14, scale: 8
    t.integer "latency_ms"
    t.string "upstream_id"
    t.boolean "cost_uncertain", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "created_at"], name: "index_field_swarm_reads_on_account_id_and_created_at"
    t.index ["account_id"], name: "index_field_swarm_reads_on_account_id"
    t.index ["field_swarm_search_id"], name: "index_field_swarm_reads_on_field_swarm_search_id"
    t.check_constraint "status::text = ANY (ARRAY['read'::character varying::text, 'failed'::character varying::text, 'rate_limited'::character varying::text, 'timed_out'::character varying::text])", name: "field_swarm_reads_status"
  end

  create_table "field_swarm_searches", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "agent_id"
    t.bigint "user_id"
    t.string "status", default: "running", null: false
    t.jsonb "tags", default: [], null: false
    t.text "grep"
    t.integer "question_chars", null: false
    t.integer "matched_items", default: 0, null: false
    t.integer "candidate_items", default: 0, null: false
    t.integer "planned_reads", default: 0, null: false
    t.integer "completed_reads", default: 0, null: false
    t.integer "failed_reads", default: 0, null: false
    t.integer "unrun_reads", default: 0, null: false
    t.integer "uncertain_cost_reads", default: 0, null: false
    t.bigint "input_tokens", default: 0, null: false
    t.bigint "output_tokens", default: 0, null: false
    t.decimal "cost_usd", precision: 14, scale: 8, default: "0.0", null: false
    t.integer "elapsed_ms"
    t.string "model_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "created_at"], name: "index_field_swarm_searches_on_account_id_and_created_at"
    t.index ["account_id"], name: "index_field_swarm_searches_on_account_id"
    t.index ["agent_id"], name: "index_field_swarm_searches_on_agent_id"
    t.index ["user_id"], name: "index_field_swarm_searches_on_user_id"
    t.check_constraint "status::text = ANY (ARRAY['running'::character varying::text, 'complete'::character varying::text, 'failed'::character varying::text])", name: "field_swarm_searches_status"
  end

  create_table "field_table_rows", force: :cascade do |t|
    t.bigint "field_table_id", null: false
    t.jsonb "data", default: {}, null: false
    t.integer "lock_version", default: 0, null: false
    t.string "last_written_by_type"
    t.bigint "last_written_by_id"
    t.datetime "discarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["field_table_id", "discarded_at", "id"], name: "index_field_table_rows_live_order"
    t.index ["last_written_by_type", "last_written_by_id"], name: "index_field_table_rows_on_last_written_by"
    t.check_constraint "jsonb_typeof(data) = 'object'::text", name: "field_table_rows_data_object"
  end

  create_table "field_tables", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "name", null: false
    t.jsonb "columns", default: [], null: false
    t.string "created_by_type"
    t.bigint "created_by_id"
    t.string "updated_by_type"
    t.bigint "updated_by_id"
    t.datetime "discarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "account_id, lower((name)::text)", name: "index_field_tables_on_account_and_live_name", unique: true, where: "(discarded_at IS NULL)"
    t.index ["account_id"], name: "index_field_tables_on_account_id"
    t.index ["created_by_type", "created_by_id"], name: "index_field_tables_on_created_by"
    t.index ["updated_by_type", "updated_by_id"], name: "index_field_tables_on_updated_by"
    t.check_constraint "jsonb_typeof(columns) = 'array'::text", name: "field_tables_columns_array"
  end

  create_table "field_taggings", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "field_tag_id", null: false
    t.string "taggable_type", null: false
    t.bigint "taggable_id", null: false
    t.string "tagged_by_type"
    t.bigint "tagged_by_id"
    t.datetime "discarded_at"
    t.string "discarded_by_type"
    t.bigint "discarded_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_field_taggings_on_account_id"
    t.index ["discarded_by_type", "discarded_by_id"], name: "index_field_taggings_on_discarded_by"
    t.index ["field_tag_id", "taggable_type", "taggable_id"], name: "index_field_taggings_on_kept_tag_and_item", unique: true, where: "(discarded_at IS NULL)"
    t.index ["field_tag_id"], name: "index_field_taggings_on_field_tag_id"
    t.index ["taggable_type", "taggable_id"], name: "index_field_taggings_on_taggable"
    t.index ["tagged_by_type", "tagged_by_id"], name: "index_field_taggings_on_tagged_by"
    t.check_constraint "taggable_type::text = ANY (ARRAY['FieldFile'::character varying::text, 'FieldRecording'::character varying::text, 'Whiteboard'::character varying::text, 'FieldTweet'::character varying::text, 'FieldSong'::character varying::text])", name: "field_taggings_taggable_type"
  end

  create_table "field_tags", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "name", limit: 50, null: false
    t.string "created_by_type"
    t.bigint "created_by_id"
    t.datetime "discarded_at"
    t.string "discarded_by_type"
    t.bigint "discarded_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "name"], name: "index_field_tags_on_account_and_kept_name", unique: true, where: "(discarded_at IS NULL)"
    t.index ["account_id"], name: "index_field_tags_on_account_id"
    t.index ["created_by_type", "created_by_id"], name: "index_field_tags_on_created_by"
    t.index ["discarded_by_type", "discarded_by_id"], name: "index_field_tags_on_discarded_by"
  end

  create_table "field_tweet_backlog_items", force: :cascade do |t|
    t.bigint "field_tweet_source_id", null: false
    t.string "provider_tweet_id", limit: 32, null: false
    t.datetime "posted_at", null: false
    t.jsonb "attrs", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["field_tweet_source_id", "posted_at"], name: "index_field_tweet_backlog_on_source_and_posted"
    t.index ["field_tweet_source_id", "provider_tweet_id"], name: "index_field_tweet_backlog_on_source_and_tweet", unique: true
  end

  create_table "field_tweet_calls", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "field_tweet_source_id"
    t.string "funding", null: false
    t.string "status", default: "reserved", null: false
    t.decimal "charge_usd", precision: 14, scale: 8, null: false
    t.integer "returned_count", default: 0, null: false
    t.integer "already_stored_count", default: 0, null: false
    t.integer "queued_count", default: 0, null: false
    t.integer "rejected_count", default: 0, null: false
    t.boolean "retry", default: false, null: false
    t.integer "http_status"
    t.string "error", limit: 300
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_field_tweet_calls_on_account_id"
    t.index ["field_tweet_source_id"], name: "index_field_tweet_calls_on_field_tweet_source_id"
    t.index ["funding", "created_at"], name: "index_field_tweet_calls_on_funding_and_created_at"
    t.check_constraint "charge_usd >= 0::numeric", name: "field_tweet_calls_nonnegative_charge"
    t.check_constraint "funding::text = ANY (ARRAY['house'::character varying::text, 'own'::character varying::text])", name: "field_tweet_calls_funding"
    t.check_constraint "status::text = ANY (ARRAY['reserved'::character varying::text, 'settled'::character varying::text, 'failed'::character varying::text, 'uncertain'::character varying::text])", name: "field_tweet_calls_status"
  end

  create_table "field_tweet_sources", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "created_by_type"
    t.bigint "created_by_id"
    t.string "handle", limit: 15, null: false
    t.boolean "include_replies", default: true, null: false
    t.boolean "include_quotes", default: true, null: false
    t.boolean "include_reposts", default: false, null: false
    t.decimal "own_monthly_usd_limit", precision: 10, scale: 4, default: "5.0", null: false
    t.string "state", default: "active", null: false
    t.string "state_reason", limit: 300
    t.datetime "connected_at", null: false
    t.datetime "checkpoint_at", null: false
    t.datetime "window_since"
    t.datetime "window_until"
    t.text "window_cursor"
    t.integer "window_pages", default: 0, null: false
    t.integer "window_rejected", default: 0, null: false
    t.datetime "gap_since"
    t.datetime "gap_until"
    t.datetime "last_success_at"
    t.datetime "next_attempt_at"
    t.integer "failure_count", default: 0, null: false
    t.datetime "sync_claimed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "removed_at"
    t.index ["account_id"], name: "index_field_tweet_sources_on_account_id", unique: true, where: "(removed_at IS NULL)"
    t.index ["created_by_type", "created_by_id"], name: "index_field_tweet_sources_on_created_by"
    t.index ["next_attempt_at"], name: "index_field_tweet_sources_on_next_attempt_at"
    t.check_constraint "state::text = ANY (ARRAY['active'::character varying::text, 'paused'::character varying::text, 'needs_attention'::character varying::text])", name: "field_tweet_sources_state"
  end

  create_table "field_tweets", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "field_tweet_source_id"
    t.string "provider_tweet_id", limit: 32, null: false
    t.string "author_id", limit: 32
    t.string "author_handle", limit: 15, null: false
    t.string "author_name", limit: 100
    t.text "text", null: false
    t.datetime "posted_at", null: false
    t.datetime "fetched_at", null: false
    t.string "url", limit: 300, null: false
    t.boolean "is_reply", default: false, null: false
    t.boolean "is_quote", default: false, null: false
    t.boolean "is_repost", default: false, null: false
    t.string "in_reply_to_tweet_id", limit: 32
    t.string "in_reply_to_handle", limit: 15
    t.string "conversation_id", limit: 32
    t.string "quoted_tweet_id", limit: 32
    t.string "reposted_tweet_id", limit: 32
    t.jsonb "media", default: [], null: false
    t.jsonb "metrics", default: {}, null: false
    t.datetime "metrics_at"
    t.jsonb "related", default: {}, null: false
    t.string "lang", limit: 16
    t.string "source", limit: 40, default: "twitterapi.io", null: false
    t.datetime "discarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.virtual "search_vector", type: :tsvector, as: "(setweight(to_tsvector('simple'::regconfig, (((COALESCE(author_handle, ''::character varying))::text || ' '::text) || (COALESCE(author_name, ''::character varying))::text)), 'A'::\"char\") || setweight(to_tsvector('simple'::regconfig, \"left\"(COALESCE(text, ''::text), 30000)), 'C'::\"char\"))", stored: true
    t.index ["account_id", "created_at"], name: "index_field_tweets_on_account_id_and_created_at"
    t.index ["account_id", "posted_at"], name: "index_field_tweets_on_account_id_and_posted_at"
    t.index ["account_id", "provider_tweet_id"], name: "index_field_tweets_on_account_id_and_provider_tweet_id", unique: true
    t.index ["discarded_at"], name: "index_field_tweets_on_discarded_at"
    t.index ["field_tweet_source_id"], name: "index_field_tweets_on_field_tweet_source_id"
    t.index ["search_vector"], name: "index_field_tweets_on_search_vector", using: :gin
  end

  create_table "field_voice_samples", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "field_voice_id", null: false
    t.bigint "field_recording_speaker_id"
    t.bigint "field_recording_id"
    t.text "embedding"
    t.integer "speech_ms", null: false
    t.string "profile"
    t.string "label_origin", null: false
    t.boolean "eligible", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "source_segments"
    t.string "source_digest"
    t.string "content_sha256"
    t.string "source_identifier"
    t.string "source_sha256"
    t.string "source_session"
    t.integer "start_ms"
    t.integer "end_ms"
    t.datetime "recorded_at"
    t.string "idempotency_key"
    t.string "request_digest"
    t.jsonb "idempotency_receipts", default: {}, null: false
    t.datetime "removed_at"
    t.integer "review_generation", default: 0, null: false
    t.string "confirmed_digest"
    t.bigint "confirmed_by_id"
    t.bigint "uploaded_by_id"
    t.datetime "confirmed_at"
    t.string "learning_status"
    t.string "learning_error"
    t.boolean "excluded", default: false, null: false
    t.text "rollback_embedding"
    t.string "rollback_profile"
    t.index ["account_id", "content_sha256"], name: "index_voice_samples_on_account_content", unique: true, where: "((content_sha256 IS NOT NULL) AND (removed_at IS NULL))"
    t.index ["account_id", "idempotency_key"], name: "index_voice_samples_on_account_idempotency", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["account_id", "source_sha256"], name: "index_field_voice_samples_on_account_id_and_source_sha256"
    t.index ["account_id"], name: "index_field_voice_samples_on_account_id"
    t.index ["confirmed_by_id"], name: "index_field_voice_samples_on_confirmed_by_id"
    t.index ["field_recording_id"], name: "index_field_voice_samples_on_field_recording_id"
    t.index ["field_recording_speaker_id"], name: "index_field_voice_samples_on_field_recording_speaker_id"
    t.index ["field_voice_id", "field_recording_speaker_id"], name: "index_field_voice_samples_on_voice_and_speaker", unique: true
    t.index ["uploaded_by_id"], name: "index_field_voice_samples_on_uploaded_by_id"
    t.check_constraint "start_ms IS NULL AND end_ms IS NULL OR start_ms IS NOT NULL AND end_ms IS NOT NULL AND start_ms >= 0 AND end_ms > start_ms", name: "voice_sample_source_interval"
  end

  create_table "field_voiceprints", force: :cascade do |t|
    t.bigint "field_voice_id", null: false
    t.bigint "account_id", null: false
    t.text "print", null: false
    t.bigint "generation", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "engine", default: "ecapa", null: false
    t.string "profile", null: false
    t.integer "sample_count", default: 0, null: false
    t.integer "recording_count", default: 0, null: false
    t.integer "speech_ms", default: 0, null: false
    t.string "sample_digest", null: false
    t.string "validated_digest"
    t.boolean "validated", default: false, null: false
    t.jsonb "validation", default: {}, null: false
    t.index ["account_id"], name: "index_field_voiceprints_on_account_id"
    t.index ["field_voice_id"], name: "index_field_voiceprints_on_field_voice_id", unique: true
  end

  create_table "field_voices", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "name", limit: 100, null: false
    t.bigint "user_id"
    t.string "created_by_type"
    t.bigint "created_by_id"
    t.datetime "discarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "print_generation", default: 0, null: false
    t.boolean "remember", default: true, null: false
    t.bigint "learning_generation", default: 0, null: false
    t.index "account_id, lower((name)::text)", name: "index_field_voices_unique_kept_name", unique: true, where: "(discarded_at IS NULL)"
    t.index ["account_id", "user_id"], name: "index_field_voices_unique_kept_user", unique: true, where: "((discarded_at IS NULL) AND (user_id IS NOT NULL))"
    t.index ["account_id"], name: "index_field_voices_on_account_id"
    t.index ["created_by_type", "created_by_id"], name: "index_field_voices_on_created_by"
    t.index ["user_id"], name: "index_field_voices_on_user_id"
  end

  create_table "github_resident_imports", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "service_connection_id", null: false
    t.bigint "requested_by_id", null: false
    t.bigint "approved_by_id"
    t.string "name", null: false
    t.string "model_id", null: false
    t.string "repository", null: false
    t.string "repository_id", null: false
    t.string "branch", null: false
    t.string "commit_sha", null: false
    t.string "portable_home_id", null: false
    t.string "credential_fingerprint", null: false
    t.jsonb "token_metadata", default: {}, null: false
    t.string "status", default: "pending_review", null: false
    t.string "approved_commit_sha"
    t.string "observed_branch_sha_at_approval"
    t.string "approved_credential_fingerprint"
    t.string "approved_image"
    t.datetime "approved_at"
    t.string "last_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "sync_strategy", default: "existing", null: false
    t.jsonb "sync_configuration", default: {}, null: false
    t.jsonb "sync_health", default: {}, null: false
    t.string "placement"
    t.index ["account_id"], name: "index_github_resident_imports_on_account_id"
    t.index ["approved_by_id"], name: "index_github_resident_imports_on_approved_by_id"
    t.index ["requested_by_id"], name: "index_github_resident_imports_on_requested_by_id"
    t.index ["service_connection_id"], name: "index_github_resident_imports_on_service_connection_id"
    t.check_constraint "placement IS NULL OR (placement::text = ANY (ARRAY['main_server'::character varying::text, 'own_server'::character varying::text]))", name: "github_resident_import_placement"
    t.check_constraint "sync_strategy::text = ANY (ARRAY['existing'::character varying::text, 'standard'::character varying::text])", name: "github_resident_import_sync_strategy"
  end

  create_table "guest_access_approval_events", force: :cascade do |t|
    t.bigint "service_connection_id", null: false
    t.bigint "agent_id", null: false
    t.bigint "actor_user_id"
    t.string "action", null: false
    t.string "reason"
    t.integer "generation", null: false
    t.datetime "created_at", null: false
    t.index ["actor_user_id"], name: "index_guest_access_approval_events_on_actor_user_id"
    t.index ["agent_id", "service_connection_id", "created_at"], name: "idx_guest_access_approval_events_access_time"
    t.index ["agent_id"], name: "index_guest_access_approval_events_on_agent_id"
    t.index ["service_connection_id"], name: "index_guest_access_approval_events_on_service_connection_id"
  end

  create_table "guest_memberships", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "agent_id", null: false
    t.bigint "added_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "invite_to_new_conversations", default: false, null: false
    t.index ["account_id", "agent_id"], name: "index_guest_memberships_on_account_id_and_agent_id", unique: true
    t.index ["account_id"], name: "index_guest_memberships_on_account_id"
    t.index ["added_by_id"], name: "index_guest_memberships_on_added_by_id"
    t.index ["agent_id"], name: "index_guest_memberships_on_agent_id"
  end

  create_table "hetzner_availability_samples", force: :cascade do |t|
    t.datetime "checked_at", null: false
    t.string "server_type", null: false
    t.string "location"
    t.boolean "available"
    t.string "error"
    t.datetime "created_at", null: false
    t.index ["checked_at", "server_type"], name: "index_hetzner_availability_on_checked_at_and_type"
  end

  create_table "house_inference_calls", force: :cascade do |t|
    t.bigint "agent_id"
    t.decimal "charge_usd", precision: 14, scale: 8, null: false
    t.datetime "created_at", null: false
    t.boolean "free_pool", null: false
    t.bigint "house_inference_grant_id"
    t.integer "http_status"
    t.string "model_id", null: false
    t.date "month", null: false
    t.string "provider_route", null: false
    t.string "refusal_reason"
    t.bigint "resident_entitlement_id"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.string "upstream_id"
    t.index ["agent_id"], name: "index_house_inference_calls_on_agent_id"
    t.index ["house_inference_grant_id", "month"], name: "index_house_calls_on_grant_month"
    t.index ["house_inference_grant_id"], name: "index_house_inference_calls_on_house_inference_grant_id"
    t.index ["month", "free_pool"], name: "index_house_calls_on_month_free_pool"
    t.index ["month"], name: "index_house_inference_calls_on_month"
    t.index ["resident_entitlement_id", "month"], name: "index_house_calls_on_entitlement_month"
    t.check_constraint "charge_usd >= 0::numeric", name: "house_calls_nonnegative_charge"
    t.check_constraint "num_nonnulls(house_inference_grant_id, resident_entitlement_id) = 1", name: "house_calls_one_ledger"
  end

  create_table "house_inference_grants", force: :cascade do |t|
    t.bigint "agent_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["agent_id"], name: "index_house_inference_grants_on_agent_id", unique: true
    t.index ["user_id"], name: "index_house_inference_grants_on_user_id", unique: true
  end

  create_table "house_samples", force: :cascade do |t|
    t.string "kind", null: false
    t.string "subject", default: "", null: false
    t.bigint "agent_id"
    t.datetime "sampled_at", null: false
    t.jsonb "metrics", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "kind", "sampled_at"], name: "index_house_samples_on_agent_id_and_kind_and_sampled_at"
    t.index ["agent_id"], name: "index_house_samples_on_agent_id"
    t.index ["kind", "sampled_at"], name: "index_house_samples_on_kind_and_sampled_at"
    t.index ["kind", "subject", "sampled_at"], name: "index_house_samples_on_kind_and_subject_and_sampled_at"
  end

  create_table "linked_phone_numbers", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "number", limit: 510, null: false
    t.string "label", limit: 60
    t.string "status", default: "pending", null: false
    t.string "failure"
    t.string "attempt_name"
    t.text "validation_code"
    t.string "call_sid"
    t.string "caller_id_sid"
    t.datetime "requested_at", null: false
    t.datetime "verified_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["number"], name: "index_linked_phone_numbers_on_held_number", unique: true, where: "((status)::text <> 'failed'::text)"
    t.index ["user_id", "number"], name: "index_linked_phone_numbers_on_user_id_and_number", unique: true
  end

  create_table "linkedin_posts", force: :cascade do |t|
    t.bigint "service_connection_id", null: false
    t.bigint "agent_id", null: false
    t.text "text", null: false
    t.string "media_kind"
    t.string "media_filename"
    t.string "media_urn"
    t.string "idempotency_key", null: false
    t.string "request_digest", null: false
    t.string "status", default: "pending", null: false
    t.string "post_urn"
    t.string "failure_reason"
    t.text "error_message"
    t.datetime "resolved_at"
    t.bigint "resolved_by_agent_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "idempotency_key"], name: "index_linkedin_posts_on_agent_id_and_idempotency_key", unique: true
    t.index ["agent_id"], name: "index_linkedin_posts_on_agent_id"
    t.index ["post_urn"], name: "index_linkedin_posts_on_post_urn", unique: true
    t.index ["resolved_by_agent_id"], name: "index_linkedin_posts_on_resolved_by_agent_id"
    t.index ["service_connection_id", "created_at"], name: "index_linkedin_posts_on_service_connection_id_and_created_at"
    t.index ["service_connection_id"], name: "index_linkedin_posts_on_service_connection_id"
  end

  create_table "memberships", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.datetime "confirmation_sent_at"
    t.string "confirmation_token"
    t.datetime "confirmed_at"
    t.datetime "created_at", null: false
    t.datetime "invitation_accepted_at"
    t.datetime "invited_at"
    t.bigint "invited_by_id"
    t.string "role", default: "owner", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["account_id", "user_id"], name: "index_memberships_on_account_id_and_user_id", unique: true
    t.index ["account_id"], name: "index_memberships_on_account_id"
    t.index ["confirmation_token"], name: "index_memberships_on_confirmation_token", unique: true
    t.index ["confirmed_at"], name: "index_memberships_on_confirmed_at"
    t.index ["invitation_accepted_at"], name: "index_memberships_on_invitation_accepted_at"
    t.index ["invited_by_id"], name: "index_memberships_on_invited_by_id"
    t.index ["user_id"], name: "index_memberships_on_user_id"
  end

  create_table "message_dispatches", force: :cascade do |t|
    t.datetime "accepted_at", null: false
    t.bigint "chat_id", null: false
    t.string "client_invocation_id"
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "kind", default: "mention", null: false
    t.bigint "message_id"
    t.string "reason"
    t.string "request_digest"
    t.bigint "runtime_interaction_id"
    t.datetime "settled_at"
    t.string "status", default: "pending", null: false
    t.jsonb "target_agent_ids", default: [], null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["chat_id", "user_id", "client_invocation_id"], name: "index_message_dispatches_on_invocation_identity", unique: true, where: "(client_invocation_id IS NOT NULL)"
    t.index ["chat_id"], name: "index_message_dispatches_on_chat_id"
    t.index ["message_id"], name: "index_message_dispatches_on_message_id", unique: true
    t.index ["runtime_interaction_id"], name: "index_message_dispatches_on_runtime_interaction_id"
    t.index ["status", "accepted_at"], name: "index_message_dispatches_on_status_and_accepted_at"
    t.index ["user_id"], name: "index_message_dispatches_on_user_id"
    t.check_constraint "(kind::text = ANY (ARRAY['mention'::character varying::text, 'automatic'::character varying::text, 'rhythm'::character varying::text])) AND message_id IS NOT NULL AND client_invocation_id IS NULL AND request_digest IS NULL OR kind::text = 'invoke'::text AND message_id IS NULL AND client_invocation_id IS NOT NULL AND request_digest IS NOT NULL", name: "message_dispatches_kind_variant"
    t.check_constraint "user_id IS NOT NULL OR kind::text = 'rhythm'::text", name: "message_dispatches_human_author"
  end

  create_table "message_handoffs", force: :cascade do |t|
    t.bigint "chat_id", null: false
    t.datetime "created_at", null: false
    t.datetime "delivered_at"
    t.bigint "message_id", null: false
    t.bigint "pending_wake_id"
    t.string "reason"
    t.bigint "recipient_agent_id", null: false
    t.bigint "requester_agent_id"
    t.bigint "runtime_interaction_id"
    t.string "source", null: false
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.index ["chat_id", "recipient_agent_id", "status"], name: "index_message_handoffs_on_chat_recipient_status"
    t.index ["chat_id"], name: "index_message_handoffs_on_chat_id"
    t.index ["message_id", "recipient_agent_id"], name: "index_message_handoffs_on_message_id_and_recipient_agent_id", unique: true
    t.index ["pending_wake_id"], name: "index_message_handoffs_on_pending_wake_id"
    t.index ["recipient_agent_id"], name: "index_message_handoffs_on_recipient_agent_id"
    t.index ["requester_agent_id"], name: "index_message_handoffs_on_requester_agent_id"
    t.index ["runtime_interaction_id"], name: "index_message_handoffs_on_runtime_interaction_id"
    t.check_constraint "source::text = ANY (ARRAY['tag'::character varying::text, 'field'::character varying::text])", name: "message_handoffs_source"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'triggered'::character varying::text, 'held'::character varying::text, 'delivered'::character varying::text, 'blocked'::character varying::text])", name: "message_handoffs_status"
  end

  create_table "message_stone_revisions", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "stone_revision_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id", "stone_revision_id"], name: "idx_on_message_id_stone_revision_id_c117e2b9a3", unique: true
    t.index ["message_id"], name: "index_message_stone_revisions_on_message_id"
    t.index ["stone_revision_id"], name: "index_message_stone_revisions_on_stone_revision_id"
  end

  create_table "message_tweet_embeds", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "tweet_embed_id", null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id", "tweet_embed_id"], name: "index_message_tweet_embeds_on_message_id_and_tweet_embed_id", unique: true
    t.index ["message_id"], name: "index_message_tweet_embeds_on_message_id"
    t.index ["tweet_embed_id"], name: "index_message_tweet_embeds_on_tweet_embed_id"
  end

  create_table "messages", force: :cascade do |t|
    t.bigint "agent_id"
    t.bigint "ai_model_id"
    t.bigint "api_key_id"
    t.string "api_key_label"
    t.boolean "audio_source", default: false, null: false
    t.integer "cache_creation_tokens"
    t.integer "cached_tokens"
    t.bigint "chat_id", null: false
    t.string "client_message_id"
    t.text "content"
    t.datetime "created_at", null: false
    t.datetime "discarded_at"
    t.integer "envelope_prompt_bytes"
    t.integer "input_tokens"
    t.string "model_id_string"
    t.datetime "moderated_at"
    t.jsonb "moderation_scores"
    t.integer "output_tokens"
    t.boolean "progress_break_after", default: false, null: false
    t.boolean "progress_message", default: false, null: false
    t.integer "prompt_layout_version"
    t.string "reasoning_skip_reason"
    t.jsonb "replay_payload"
    t.bigint "revision", default: 0, null: false
    t.string "role", null: false
    t.bigint "runtime_interaction_id"
    t.integer "stable_prompt_bytes"
    t.string "stable_prompt_sha256"
    t.boolean "streaming", default: false, null: false
    t.string "submission_digest"
    t.text "thinking_text"
    t.integer "thinking_tokens"
    t.bigint "tool_call_id"
    t.string "tool_status"
    t.text "tools_used", default: [], array: true
    t.integer "transcript_prompt_bytes"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.boolean "reply_attention_pending", default: false, null: false
    t.bigint "safeguard_detection_id"
    t.jsonb "notice_link"
    t.boolean "voice_mode", default: false, null: false
    t.jsonb "rich_ui"
    t.bigint "paid_fallback_interaction_id"
    t.bigint "companion_device_id"
    t.index ["agent_id"], name: "index_messages_on_agent_id"
    t.index ["ai_model_id"], name: "index_messages_on_ai_model_id"
    t.index ["chat_id", "created_at"], name: "index_messages_on_chat_id_and_created_at"
    t.index ["chat_id", "id"], name: "index_messages_pending_reply_attention", where: "reply_attention_pending"
    t.index ["chat_id", "revision"], name: "index_messages_on_chat_id_and_revision"
    t.index ["chat_id", "user_id", "client_message_id"], name: "index_messages_on_client_message_identity", unique: true, where: "(client_message_id IS NOT NULL)"
    t.index ["chat_id"], name: "index_messages_on_chat_id"
    t.index ["companion_device_id"], name: "index_messages_on_companion_device_id"
    t.index ["discarded_at"], name: "index_messages_on_discarded_at"
    t.index ["reasoning_skip_reason"], name: "index_messages_on_reasoning_skip_reason", where: "(reasoning_skip_reason IS NOT NULL)"
    t.index ["runtime_interaction_id"], name: "index_messages_on_runtime_interaction_id"
    t.index ["safeguard_detection_id"], name: "index_messages_on_safeguard_detection_id", unique: true, where: "(safeguard_detection_id IS NOT NULL)"
    t.index ["streaming"], name: "index_messages_on_streaming"
    t.index ["tool_call_id"], name: "index_messages_on_tool_call_id"
    t.index ["tools_used"], name: "index_messages_on_tools_used", using: :gin
    t.index ["user_id"], name: "index_messages_on_user_id"
  end

  create_table "metered_action_events", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "action", null: false
    t.bigint "agent_id", null: false
    t.bigint "cost_in_usd_ticks"
    t.datetime "created_at", null: false
    t.string "outcome", default: "admitted", null: false
    t.datetime "outcome_recorded_at"
    t.string "provider"
    t.string "provider_request_id"
    t.string "request_id", null: false
    t.datetime "updated_at", null: false
    t.jsonb "usage", default: {}, null: false
    t.index ["account_id"], name: "index_metered_action_events_on_account_id"
    t.index ["action", "account_id", "created_at"], name: "idx_on_action_account_id_created_at_8885d8b84f"
    t.index ["action", "agent_id", "created_at"], name: "idx_on_action_agent_id_created_at_8b71c5f0ce"
    t.index ["agent_id"], name: "index_metered_action_events_on_agent_id"
    t.index ["request_id"], name: "index_metered_action_events_on_request_id", unique: true
  end

  create_table "mnemodyne_edges", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "edge_type", null: false
    t.jsonb "metadata", default: {}, null: false
    t.uuid "source_id", null: false
    t.uuid "target_id", null: false
    t.datetime "updated_at", null: false
    t.uuid "vault_id", null: false
    t.float "weight", default: 0.5, null: false
    t.index ["vault_id", "source_id", "target_id", "edge_type"], name: "index_mnemodyne_edges_unique_per_vault", unique: true
    t.index ["vault_id", "target_id"], name: "index_mnemodyne_edges_on_vault_id_and_target_id"
    t.index ["vault_id"], name: "index_mnemodyne_edges_on_vault_id"
    t.check_constraint "jsonb_typeof(metadata) = 'object'::text", name: "mnemodyne_edge_metadata_object"
    t.check_constraint "source_id <> target_id", name: "mnemodyne_edge_no_self_loop"
    t.check_constraint "weight >= 0::double precision AND weight <= 1::double precision", name: "mnemodyne_edge_weight_range"
  end

  create_table "mnemodyne_nodes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.float "charge", default: 0.5, null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.string "disclosure", default: "never_automatic", null: false
    t.float "embedding", array: true
    t.string "embedding_digest"
    t.string "embedding_profile"
    t.string "integration_state", default: "raw", null: false
    t.boolean "is_dormant", default: false, null: false
    t.jsonb "metadata", default: {}, null: false
    t.string "node_type", null: false
    t.text "source_uris", default: [], null: false, array: true
    t.datetime "updated_at", null: false
    t.uuid "vault_id", null: false
    t.index "vault_id, node_type, lower(content)", name: "index_mnemodyne_hubs_unique_per_vault", unique: true, where: "((node_type)::text = ANY (ARRAY[('need'::character varying)::text, ('person'::character varying)::text]))"
    t.index ["vault_id", "id"], name: "index_mnemodyne_nodes_on_vault_id_and_id", unique: true
    t.index ["vault_id", "node_type"], name: "index_mnemodyne_nodes_on_vault_id_and_node_type"
    t.index ["vault_id"], name: "index_mnemodyne_nodes_on_vault_id"
    t.check_constraint "charge >= 0::double precision AND charge <= 1::double precision", name: "mnemodyne_node_charge_range"
    t.check_constraint "disclosure::text = ANY (ARRAY['automatic'::character varying::text, 'never_automatic'::character varying::text])", name: "mnemodyne_node_disclosure"
    t.check_constraint "integration_state::text = ANY (ARRAY['raw'::character varying::text, 'active'::character varying::text, 'integrated'::character varying::text, 'constitutional'::character varying::text])", name: "mnemodyne_node_integration_state"
    t.check_constraint "jsonb_typeof(metadata) = 'object'::text", name: "mnemodyne_node_metadata_object"
  end

  create_table "mnemodyne_operations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "key", null: false
    t.string "request_digest", null: false
    t.jsonb "result", null: false
    t.datetime "updated_at", null: false
    t.uuid "vault_id", null: false
    t.index ["vault_id", "key"], name: "index_mnemodyne_operations_on_vault_id_and_key", unique: true
    t.index ["vault_id"], name: "index_mnemodyne_operations_on_vault_id"
  end

  create_table "mnemodyne_uses", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.float "delta", null: false
    t.datetime "expires_at", null: false
    t.uuid "node_id", null: false
    t.string "reason", null: false
    t.uuid "recall_id", null: false
    t.datetime "updated_at", null: false
    t.uuid "vault_id", null: false
    t.index ["vault_id", "recall_id", "node_id"], name: "index_mnemodyne_uses_on_vault_id_and_recall_id_and_node_id", unique: true
    t.index ["vault_id"], name: "index_mnemodyne_uses_on_vault_id"
  end

  create_table "mnemodyne_vaults", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.boolean "auto_preview_enabled", default: false, null: false
    t.float "charge_decay_floor", default: 0.1, null: false
    t.float "charge_decay_rate", default: 0.001, null: false
    t.datetime "created_at", null: false
    t.float "decay_rate", default: 0.005, null: false
    t.datetime "erase_after"
    t.boolean "erase_constitutional", default: false, null: false
    t.string "erasure_fingerprint"
    t.datetime "erasure_requested_at"
    t.datetime "last_automatic_recall_at"
    t.string "last_automatic_recall_status"
    t.date "last_decay_on"
    t.integer "recall_generation", default: 0, null: false
    t.datetime "suspended_at"
    t.datetime "updated_at", null: false
    t.index ["agent_id"], name: "index_mnemodyne_vaults_on_agent_id", unique: true
    t.check_constraint "decay_rate >= 0::double precision AND decay_rate <= 1::double precision", name: "mnemodyne_decay_range"
  end

  create_table "notices", force: :cascade do |t|
    t.bigint "account_id"
    t.text "body"
    t.datetime "created_at", null: false
    t.bigint "created_by_agent_id"
    t.bigint "created_by_id"
    t.datetime "expires_at", null: false
    t.string "notice_type", null: false
    t.jsonb "params", default: {}, null: false
    t.string "scope", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_notices_on_account_id"
    t.index ["created_by_agent_id"], name: "index_notices_on_created_by_agent_id"
    t.index ["created_by_id"], name: "index_notices_on_created_by_id"
    t.index ["expires_at"], name: "index_notices_on_expires_at"
    t.index ["scope", "account_id", "expires_at"], name: "index_notices_on_scope_and_account_id_and_expires_at"
  end

  create_table "oauth_access_grants", force: :cascade do |t|
    t.bigint "application_id", null: false
    t.string "code_challenge"
    t.string "code_challenge_method"
    t.datetime "created_at", null: false
    t.string "device_label"
    t.integer "expires_in", null: false
    t.text "redirect_uri", null: false
    t.bigint "resource_owner_id", null: false
    t.datetime "revoked_at"
    t.string "scopes", default: "", null: false
    t.string "token", null: false
    t.index ["application_id"], name: "index_oauth_access_grants_on_application_id"
    t.index ["resource_owner_id"], name: "index_oauth_access_grants_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", force: :cascade do |t|
    t.bigint "app_session_id", null: false
    t.bigint "application_id", null: false
    t.datetime "created_at", null: false
    t.string "device_label"
    t.integer "expires_in"
    t.string "previous_refresh_token", default: "", null: false
    t.string "refresh_token"
    t.bigint "resource_owner_id", null: false
    t.datetime "revoked_at"
    t.string "scopes"
    t.string "token", null: false
    t.index ["app_session_id"], name: "index_oauth_access_tokens_on_app_session_id"
    t.index ["application_id"], name: "index_oauth_access_tokens_on_application_id"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", force: :cascade do |t|
    t.boolean "confidential", default: false, null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.string "secret"
    t.string "uid", null: false
    t.datetime "updated_at", null: false
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
  end

  create_table "oura_integrations", force: :cascade do |t|
    t.text "access_token"
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.jsonb "health_data", default: {}
    t.datetime "health_data_synced_at"
    t.text "refresh_token"
    t.datetime "token_expires_at"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_oura_integrations_on_user_id", unique: true
  end

  create_table "pending_wake_sources", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "kind", null: false
    t.bigint "message_id"
    t.bigint "pending_wake_id", null: false
    t.bigint "requester_agent_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.jsonb "wake_source_kinds", default: [], null: false
    t.index ["message_id"], name: "index_pending_wake_sources_on_message_id"
    t.index ["pending_wake_id"], name: "index_pending_wake_sources_on_pending_wake_id"
    t.index ["requester_agent_id"], name: "index_pending_wake_sources_on_requester_agent_id"
    t.index ["user_id"], name: "index_pending_wake_sources_on_user_id"
  end

  create_table "pending_wakes", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "chat_id", null: false
    t.datetime "created_at", null: false
    t.string "drop_reason"
    t.datetime "dropped_at"
    t.datetime "first_requested_at", null: false
    t.datetime "last_requested_at", null: false
    t.bigint "released_interaction_id"
    t.datetime "released_at"
    t.integer "requests_count", default: 1, null: false
    t.string "requested_by", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id"], name: "index_pending_wakes_on_agent_id"
    t.index ["chat_id", "agent_id"], name: "index_pending_wakes_one_open_per_resident_room", unique: true, where: "((released_at IS NULL) AND (dropped_at IS NULL))"
    t.index ["chat_id"], name: "index_pending_wakes_on_chat_id"
    t.index ["released_interaction_id"], name: "index_pending_wakes_on_released_interaction_id"
  end

  create_table "phone_calls", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "linked_phone_number_id"
    t.string "kind", null: false
    t.string "to_number", limit: 510, null: false
    t.string "from_number", limit: 510
    t.string "callback_token", null: false
    t.string "twilio_sid"
    t.string "status", default: "requested", null: false
    t.integer "duration"
    t.string "sip_response_code"
    t.string "error_code"
    t.string "error_message"
    t.string "displayed"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "saw_ringing", default: false, null: false
    t.datetime "ended_at"
    t.index ["callback_token"], name: "index_phone_calls_on_callback_token", unique: true
    t.index ["created_at"], name: "index_phone_calls_on_created_at"
    t.index ["linked_phone_number_id"], name: "index_phone_calls_on_linked_phone_number_id"
    t.index ["to_number", "created_at"], name: "index_phone_calls_on_to_number_and_created_at"
    t.index ["user_id", "created_at"], name: "index_phone_calls_on_user_id_and_created_at"
  end

  create_table "phone_location_shares", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.float "accuracy_meters"
    t.datetime "captured_at"
    t.bigint "companion_device_id", null: false
    t.datetime "created_at", null: false
    t.datetime "expires_at"
    t.datetime "last_reported_at"
    t.decimal "latitude", precision: 10, scale: 7
    t.decimal "longitude", precision: 10, scale: 7
    t.string "mode", limit: 16, null: false
    t.jsonb "recipient_ids", default: [], null: false
    t.string "share_token", limit: 48, null: false
    t.datetime "started_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_phone_location_shares_on_account_id"
    t.index ["companion_device_id"], name: "index_phone_location_shares_on_companion_device_id", unique: true
  end

  create_table "phone_photo_requests", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "companion_device_id", null: false
    t.bigint "agent_id", null: false
    t.bigint "chat_id", null: false
    t.bigint "message_id"
    t.integer "grant_revision", null: false
    t.string "state", limit: 16, default: "pending", null: false
    t.string "reason", limit: 240
    t.datetime "deadline", null: false
    t.datetime "shown_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_phone_photo_requests_on_account_id"
    t.index ["agent_id"], name: "index_phone_photo_requests_on_agent_id"
    t.index ["chat_id"], name: "index_phone_photo_requests_on_chat_id"
    t.index ["companion_device_id", "state"], name: "index_phone_photo_requests_on_device_and_state"
    t.index ["companion_device_id"], name: "index_phone_photo_requests_on_companion_device_id"
    t.index ["message_id"], name: "index_phone_photo_requests_on_message_id"
  end

  create_table "profiles", force: :cascade do |t|
    t.string "chat_colour"
    t.datetime "created_at", null: false
    t.string "first_name"
    t.string "last_name"
    t.jsonb "preferences", default: {}
    t.string "theme", default: "system"
    t.integer "theme_hue"
    t.string "timezone"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_profiles_on_user_id", unique: true
  end

  create_table "prompt_outputs", force: :cascade do |t|
    t.bigint "account_id"
    t.datetime "created_at", null: false
    t.text "output"
    t.jsonb "output_json", default: {}
    t.string "prompt_key"
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_prompt_outputs_on_account_id"
    t.index ["created_at"], name: "index_prompt_outputs_on_created_at"
    t.index ["prompt_key"], name: "index_prompt_outputs_on_prompt_key"
  end

  create_table "reflex_judgments", force: :cascade do |t|
    t.bigint "reflex_id", null: false
    t.bigint "message_id", null: false
    t.float "score"
    t.boolean "offered", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_reflex_judgments_on_message_id"
    t.index ["reflex_id", "message_id"], name: "index_reflex_judgments_on_reflex_id_and_message_id", unique: true
  end

  create_table "reflexes", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.string "name", null: false
    t.text "shape", null: false
    t.text "reminder", null: false
    t.datetime "discarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "held_at"
    t.index ["agent_id", "discarded_at"], name: "index_reflexes_on_agent_id_and_discarded_at"
  end

  create_table "reply_dismissals", force: :cascade do |t|
    t.bigint "chat_id", null: false
    t.bigint "user_id", null: false
    t.bigint "through_message_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["chat_id", "user_id"], name: "index_reply_dismissals_on_chat_id_and_user_id", unique: true
    t.index ["chat_id"], name: "index_reply_dismissals_on_chat_id"
    t.index ["user_id"], name: "index_reply_dismissals_on_user_id"
  end

  create_table "reply_expectations", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "user_id", null: false
    t.bigint "answered_by_message_id"
    t.integer "state", default: 0, null: false
    t.float "score", null: false
    t.string "classifier_version", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["answered_by_message_id"], name: "index_reply_expectations_on_answered_by_message_id"
    t.index ["message_id", "user_id"], name: "index_reply_expectations_on_message_id_and_user_id", unique: true
    t.index ["message_id"], name: "index_reply_expectations_on_message_id"
    t.index ["user_id"], name: "index_open_reply_expectations_on_user", where: "(state = 0)"
    t.index ["user_id"], name: "index_reply_expectations_on_user_id"
    t.check_constraint "state = ANY (ARRAY[0, 1, 2])", name: "reply_expectation_state"
  end

  create_table "repository_deliveries", force: :cascade do |t|
    t.bigint "watched_repository_id", null: false
    t.string "delivery_guid", null: false
    t.string "event", null: false
    t.string "action"
    t.datetime "received_at", null: false
    t.boolean "signature_ok", default: false, null: false
    t.datetime "processed_at"
    t.integer "process_attempts", default: 0, null: false
    t.string "last_error"
    t.jsonb "payload", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["delivery_guid"], name: "index_repository_deliveries_on_delivery_guid", unique: true
    t.index ["received_at"], name: "index_repository_deliveries_unprocessed", where: "((processed_at IS NULL) AND signature_ok)"
    t.index ["watched_repository_id"], name: "index_repository_deliveries_on_watched_repository_id"
  end

  create_table "repository_watch_deliveries", force: :cascade do |t|
    t.bigint "repository_watch_id", null: false
    t.string "fulfilment_key", null: false
    t.bigint "message_id"
    t.jsonb "woken", default: {}, null: false
    t.integer "attempts", default: 0, null: false
    t.string "last_error"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_repository_watch_deliveries_on_message_id"
    t.index ["repository_watch_id", "fulfilment_key"], name: "index_repository_watch_deliveries_on_watch_and_key", unique: true
    t.index ["repository_watch_id"], name: "index_repository_watch_deliveries_on_repository_watch_id"
    t.index ["updated_at"], name: "index_repository_watch_deliveries_incomplete", where: "(completed_at IS NULL)"
  end

  create_table "repository_watches", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "watched_repository_id", null: false
    t.bigint "chat_id", null: false
    t.bigint "created_by_agent_id"
    t.bigint "created_by_user_id"
    t.string "event_kind", null: false
    t.jsonb "filter", default: {}, null: false
    t.bigint "wake_agent_ids", default: [], null: false, array: true
    t.boolean "one_shot", default: true, null: false
    t.string "state", default: "armed", null: false
    t.datetime "expires_at", null: false
    t.datetime "fulfilled_at"
    t.jsonb "fulfilment"
    t.string "reconcile_status", default: "pending", null: false
    t.string "reconcile_error"
    t.string "cancel_reason"
    t.datetime "cancelled_at"
    t.string "undeliverable_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_repository_watches_on_account_id"
    t.index ["chat_id"], name: "index_repository_watches_on_chat_id"
    t.index ["created_by_agent_id"], name: "index_repository_watches_on_created_by_agent_id"
    t.index ["created_by_user_id"], name: "index_repository_watches_on_created_by_user_id"
    t.index ["state", "expires_at"], name: "index_repository_watches_on_state_and_expires_at"
    t.index ["watched_repository_id", "state", "event_kind"], name: "idx_on_watched_repository_id_state_event_kind_e3a2375804"
    t.index ["watched_repository_id"], name: "index_repository_watches_on_watched_repository_id"
  end

  create_table "resident_birth_orders", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "creator_id", null: false
    t.bigint "agent_id"
    t.string "tier", null: false
    t.string "state", default: "pending", null: false
    t.string "stripe_subscription_id"
    t.string "stripe_payment_method_id"
    t.jsonb "birth_attributes", default: {}, null: false
    t.boolean "open_beginning", default: false, null: false
    t.text "last_error"
    t.datetime "expires_at", null: false
    t.datetime "born_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "reference", default: -> { "gen_random_uuid()" }, null: false
    t.string "rate", default: "standard", null: false
    t.string "stripe_price_id"
    t.string "stripe_description"
    t.bigint "billing_code_redemption_id"
    t.boolean "trial", default: false, null: false
    t.string "stripe_checkout_session_id"
    t.jsonb "checkout_create_params"
    t.string "kind", default: "subscription", null: false
    t.string "stripe_subscription_item_id"
    t.jsonb "item_create_params"
    t.jsonb "item_quote"
    t.datetime "item_submitted_at"
    t.bigint "bill_change_id"
    t.string "plan"
    t.string "plan_stripe_price_id"
    t.index ["account_id"], name: "index_resident_birth_orders_on_account_id"
    t.index ["account_id"], name: "index_resident_birth_orders_one_trial_per_account", unique: true, where: "(trial AND ((state)::text = ANY (ARRAY[('pending'::character varying)::text, ('born'::character varying)::text, ('failed'::character varying)::text])))"
    t.index ["agent_id"], name: "index_resident_birth_orders_on_agent_id", unique: true
    t.index ["bill_change_id"], name: "index_resident_birth_orders_on_bill_change_id"
    t.index ["billing_code_redemption_id"], name: "index_resident_birth_orders_on_billing_code_redemption_id"
    t.index ["creator_id"], name: "index_resident_birth_orders_on_creator_id"
    t.index ["reference"], name: "index_resident_birth_orders_on_reference", unique: true
    t.index ["state", "expires_at"], name: "index_resident_birth_orders_on_state_and_expires_at"
    t.index ["stripe_checkout_session_id"], name: "index_resident_birth_orders_on_stripe_checkout_session_id", unique: true
    t.index ["stripe_subscription_id"], name: "index_resident_birth_orders_items_on_stripe_subscription_id", where: "((kind)::text = 'item'::text)"
    t.index ["stripe_subscription_id"], name: "index_resident_birth_orders_on_stripe_subscription_id", unique: true, where: "((kind)::text = 'subscription'::text)"
    t.index ["stripe_subscription_item_id"], name: "index_resident_birth_orders_on_stripe_subscription_item_id", unique: true, where: "(stripe_subscription_item_id IS NOT NULL)"
    t.check_constraint "rate::text = ANY (ARRAY['standard'::character varying::text, 'at_cost'::character varying::text, 'at_cost_hetzner'::character varying::text, 'included'::character varying::text])", name: "resident_birth_orders_rate_known"
    t.check_constraint "state::text = ANY (ARRAY['pending'::character varying::text, 'born'::character varying::text, 'abandoned'::character varying::text, 'failed'::character varying::text])", name: "resident_birth_orders_state_known"
  end

  create_table "resident_entitlements", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "account_id", null: false
    t.string "source", null: false
    t.string "tier"
    t.bigint "current_subscription_id"
    t.string "state", null: false
    t.datetime "complimentary_granted_at"
    t.datetime "grace_started_at"
    t.datetime "grace_deadline"
    t.jsonb "notices_sent", default: {}, null: false
    t.datetime "held_at"
    t.datetime "hold_released_at"
    t.string "checkout_session_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "rate", default: "standard", null: false
    t.index ["account_id"], name: "index_resident_entitlements_on_account_id"
    t.index ["agent_id"], name: "index_resident_entitlements_on_agent_id", unique: true
    t.index ["current_subscription_id"], name: "index_resident_entitlements_on_current_subscription_id"
    t.index ["grace_deadline"], name: "index_resident_entitlements_on_grace_deadline", where: "((state)::text = 'grace'::text)"
    t.index ["state"], name: "index_resident_entitlements_on_state"
    t.check_constraint "rate::text = ANY (ARRAY['standard'::character varying::text, 'at_cost'::character varying::text, 'at_cost_hetzner'::character varying::text, 'included'::character varying::text])", name: "resident_entitlements_rate_known"
  end

  create_table "resident_fallback_calls", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "resident_fallback_turn_id"
    t.datetime "admitted_at", null: false
    t.string "upstream_model", null: false
    t.jsonb "max_price", null: false
    t.bigint "input_bound_tokens", null: false
    t.bigint "max_output_tokens", null: false
    t.decimal "reservation_usd", precision: 14, scale: 8, null: false
    t.decimal "charge_usd", precision: 14, scale: 8
    t.string "cost_source"
    t.string "status", default: "pending", null: false
    t.integer "http_status"
    t.string "upstream_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "purpose", default: "fallback", null: false
    t.bigint "agent_runtime_interaction_id"
    t.string "upstream_provider"
    t.index ["agent_id", "admitted_at"], name: "index_resident_fallback_calls_on_agent_id_and_admitted_at"
    t.index ["agent_id"], name: "index_resident_fallback_calls_on_agent_id"
    t.index ["agent_runtime_interaction_id"], name: "index_resident_fallback_calls_on_agent_runtime_interaction_id"
    t.index ["resident_fallback_turn_id"], name: "index_resident_fallback_calls_on_resident_fallback_turn_id"
    t.check_constraint "purpose::text = ANY (ARRAY['fallback'::character varying, 'selection'::character varying]::text[])", name: "fallback_calls_purpose"
    t.check_constraint "reservation_usd >= 0::numeric AND reservation_usd <> 'NaN'::numeric AND (charge_usd IS NULL OR charge_usd >= 0::numeric AND charge_usd <> 'NaN'::numeric)", name: "fallback_calls_nonnegative"
    t.check_constraint "status::text <> 'settled'::text OR charge_usd IS NOT NULL", name: "fallback_calls_settled_have_charge"
  end

  create_table "resident_fallback_policies", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.boolean "enabled", default: false, null: false
    t.string "model_id"
    t.decimal "cap_usd", precision: 10, scale: 2
    t.string "cap_period", default: "month", null: false
    t.string "payer", default: "openrouter", null: false
    t.bigint "enabled_by_user_id"
    t.datetime "enabled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "use_notice_at"
    t.datetime "use_notice_period_start"
    t.boolean "paid_selection_enabled", default: false, null: false
    t.bigint "paid_selection_enabled_by_user_id"
    t.datetime "paid_selection_enabled_at"
    t.index ["agent_id"], name: "index_resident_fallback_policies_on_agent_id", unique: true
    t.index ["enabled_by_user_id"], name: "index_resident_fallback_policies_on_enabled_by_user_id"
    t.index ["paid_selection_enabled_by_user_id"], name: "idx_on_paid_selection_enabled_by_user_id_9b05d4c580"
    t.check_constraint "cap_usd IS NULL OR cap_usd > 0::numeric AND cap_usd <> 'NaN'::numeric", name: "fallback_policies_positive_cap"
  end

  create_table "resident_fallback_turns", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "chat_id"
    t.bigint "primary_interaction_id"
    t.bigint "fallback_interaction_id"
    t.string "primary_provider", null: false
    t.string "primary_model", null: false
    t.string "fallback_model_id", null: false
    t.string "upstream_model", null: false
    t.datetime "primary_resets_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "primary_result"
    t.index ["agent_id"], name: "index_resident_fallback_turns_on_agent_id"
    t.index ["chat_id"], name: "index_resident_fallback_turns_on_chat_id"
    t.index ["fallback_interaction_id"], name: "index_resident_fallback_turns_on_fallback_interaction_id", unique: true
    t.index ["primary_interaction_id"], name: "index_resident_fallback_turns_on_primary_interaction_id"
  end

  create_table "resident_subscriptions", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "account_id", null: false
    t.string "stripe_subscription_id", null: false
    t.string "tier", null: false
    t.string "stripe_status", null: false
    t.datetime "current_period_end"
    t.boolean "cancel_at_period_end", default: false, null: false
    t.datetime "last_synced_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "rate", default: "standard", null: false
    t.string "stripe_price_id"
    t.integer "plan_changes_count", default: 0, null: false
    t.datetime "trial_end"
    t.string "stripe_subscription_item_id"
    t.datetime "untrusted_since"
    t.index ["account_id"], name: "index_resident_subscriptions_on_account_id"
    t.index ["agent_id"], name: "index_resident_subscriptions_on_agent_id"
    t.index ["agent_id"], name: "index_resident_subscriptions_one_live_per_agent", unique: true, where: "((stripe_status)::text = ANY (ARRAY[('incomplete'::character varying)::text, ('trialing'::character varying)::text, ('active'::character varying)::text, ('past_due'::character varying)::text]))"
    t.index ["stripe_subscription_id"], name: "index_resident_subscriptions_on_stripe_subscription_id"
    t.index ["stripe_subscription_item_id"], name: "index_resident_subscriptions_on_stripe_subscription_item_id", unique: true, where: "(stripe_subscription_item_id IS NOT NULL)"
    t.check_constraint "rate::text = ANY (ARRAY['standard'::character varying::text, 'at_cost'::character varying::text, 'at_cost_hetzner'::character varying::text, 'included'::character varying::text])", name: "resident_subscriptions_rate_known"
  end

  create_table "resident_turns", force: :cascade do |t|
    t.datetime "admitted_at"
    t.bigint "agent_id", null: false
    t.bigint "agent_runtime_interaction_id", null: false
    t.datetime "cancel_requested_at"
    t.datetime "checked_at"
    t.jsonb "completion_context", default: {}, null: false
    t.datetime "created_at", null: false
    t.string "dispatch_id", null: false
    t.datetime "finished_at"
    t.string "ledger_id"
    t.text "payload", null: false
    t.datetime "poll_claimed_until"
    t.datetime "prepared_at"
    t.string "session_id", null: false
    t.string "state", default: "queued", null: false
    t.datetime "updated_at", null: false
    t.datetime "hopped_at"
    t.index ["agent_id"], name: "index_resident_turns_on_agent_id"
    t.index ["agent_runtime_interaction_id"], name: "one_live_resident_turn_per_run", unique: true, where: "(hopped_at IS NULL)"
    t.index ["dispatch_id"], name: "index_resident_turns_on_dispatch_id", unique: true
    t.index ["session_id"], name: "one_admitted_resident_session", unique: true, where: "((state)::text = ANY (ARRAY[('starting'::character varying)::text, ('running'::character varying)::text, ('unknown'::character varying)::text]))"
    t.index ["state", "created_at"], name: "index_resident_turns_on_state_and_created_at"
  end

  create_table "resident_witness_batches", force: :cascade do |t|
    t.date "day", null: false
    t.jsonb "calendar_state", default: {}, null: false
    t.string "state", default: "pending", null: false
    t.jsonb "sealed_digests", default: [], null: false
    t.datetime "sealed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["day"], name: "index_resident_witness_batches_on_day", unique: true
  end

  create_table "resident_witness_entries", force: :cascade do |t|
    t.bigint "resident_witness_batch_id", null: false
    t.bigint "agent_id", null: false
    t.string "digest", limit: 64, null: false
    t.binary "proof"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "digest", "resident_witness_batch_id"], name: "index_resident_witness_entries_for_agent_digest"
    t.index ["agent_id"], name: "index_resident_witness_entries_on_agent_id"
    t.index ["resident_witness_batch_id", "agent_id"], name: "index_resident_witness_entries_on_batch_and_agent", unique: true
    t.index ["resident_witness_batch_id", "digest"], name: "index_resident_witness_entries_on_batch_and_digest", unique: true
    t.index ["resident_witness_batch_id"], name: "index_resident_witness_entries_on_resident_witness_batch_id"
    t.check_constraint "digest::text ~ '^[0-9a-f]{64}$'::text", name: "resident_witness_entries_digest_format"
  end

  create_table "rhythm_agents", force: :cascade do |t|
    t.bigint "rhythm_id", null: false
    t.bigint "agent_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "model_id"
    t.index ["agent_id"], name: "index_rhythm_agents_on_agent_id"
    t.index ["rhythm_id", "agent_id"], name: "index_rhythm_agents_on_rhythm_id_and_agent_id", unique: true
    t.index ["rhythm_id"], name: "index_rhythm_agents_on_rhythm_id"
  end

  create_table "rhythm_holds", force: :cascade do |t|
    t.bigint "rhythm_id", null: false
    t.string "kind", null: false
    t.bigint "user_id"
    t.bigint "agent_id"
    t.text "reason", null: false
    t.datetime "released_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id"], name: "index_rhythm_holds_on_agent_id"
    t.index ["rhythm_id", "agent_id"], name: "index_rhythm_holds_one_open_agent", unique: true, where: "((released_at IS NULL) AND ((kind)::text = 'agent'::text))"
    t.index ["rhythm_id", "user_id"], name: "index_rhythm_holds_one_open_human", unique: true, where: "((released_at IS NULL) AND ((kind)::text = 'human'::text))"
    t.index ["rhythm_id"], name: "index_rhythm_holds_on_rhythm_id"
    t.index ["user_id"], name: "index_rhythm_holds_on_user_id"
    t.check_constraint "(kind::text = ANY (ARRAY['human'::character varying::text, 'agent'::character varying::text])) OR released_at IS NOT NULL", name: "rhythm_holds_open_kind_known"
  end

  create_table "rhythm_occurrences", force: :cascade do |t|
    t.bigint "rhythm_id"
    t.bigint "chat_id", null: false
    t.bigint "message_id", null: false
    t.bigint "creator_id"
    t.string "creator_label", null: false
    t.string "title", null: false
    t.string "rhythm_title", null: false
    t.text "opening", null: false
    t.datetime "scheduled_for", null: false
    t.boolean "manual", default: false, null: false
    t.string "request_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "creator_agent_id"
    t.boolean "human_requested", default: false, null: false
    t.datetime "tidy_asked_at"
    t.bigint "tidy_interaction_id"
    t.index ["chat_id"], name: "index_rhythm_occurrences_on_chat_id"
    t.index ["creator_agent_id"], name: "index_rhythm_occurrences_on_creator_agent_id"
    t.index ["creator_id"], name: "index_rhythm_occurrences_on_creator_id"
    t.index ["message_id"], name: "index_rhythm_occurrences_on_message_id", unique: true
    t.index ["rhythm_id", "request_key"], name: "index_rhythm_occurrences_manual_identity", unique: true, where: "(manual = true)"
    t.index ["rhythm_id", "scheduled_for"], name: "index_rhythm_occurrences_scheduled_identity", unique: true, where: "(manual = false)"
    t.index ["rhythm_id"], name: "index_rhythm_occurrences_on_rhythm_id"
    t.index ["tidy_interaction_id"], name: "index_rhythm_occurrences_on_tidy_interaction_id", unique: true
    t.check_constraint "creator_id IS NULL OR creator_agent_id IS NULL", name: "rhythm_occurrences_one_creator"
    t.check_constraint "manual = true AND request_key IS NOT NULL OR manual = false AND request_key IS NULL", name: "rhythm_occurrences_request_identity"
  end

  create_table "rhythms", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "creator_id"
    t.string "title", null: false
    t.boolean "append_date", default: true, null: false
    t.text "opening", null: false
    t.string "cadence", null: false
    t.string "time_of_day", null: false
    t.integer "weekday"
    t.integer "month_day"
    t.integer "month"
    t.string "timezone", null: false
    t.datetime "next_run_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "creator_agent_id"
    t.string "room_choice", default: "resident_default", null: false
    t.bigint "room_id"
    t.datetime "last_skipped_at"
    t.string "last_skip_reason"
    t.boolean "quiet_gate", default: false, null: false
    t.bigint "quiet_gate_room_ids", default: [], null: false, array: true
    t.bigint "quiet_watermark_message_id"
    t.boolean "essential", default: false, null: false
    t.jsonb "times_of_day"
    t.index ["account_id"], name: "index_rhythms_on_account_id"
    t.index ["creator_agent_id"], name: "index_rhythms_on_creator_agent_id"
    t.index ["creator_id"], name: "index_rhythms_on_creator_id"
    t.index ["next_run_at"], name: "index_rhythms_on_next_run_at"
    t.index ["room_id"], name: "index_rhythms_on_room_id"
    t.check_constraint "creator_id IS NULL OR creator_agent_id IS NULL", name: "rhythms_one_creator"
    t.check_constraint "room_choice::text = ANY (ARRAY['resident_default'::character varying::text, 'main'::character varying::text, 'room'::character varying::text])", name: "rhythms_room_choice_known"
  end

  create_table "room_model_defaults", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "room_id"
    t.bigint "agent_id", null: false
    t.string "model_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "reasoning_effort"
    t.index ["account_id", "agent_id"], name: "index_room_model_defaults_unique_in_main", unique: true, where: "(room_id IS NULL)"
    t.index ["account_id", "room_id", "agent_id"], name: "index_room_model_defaults_unique_in_room", unique: true, where: "(room_id IS NOT NULL)"
    t.index ["account_id"], name: "index_room_model_defaults_on_account_id"
    t.index ["agent_id"], name: "index_room_model_defaults_on_agent_id"
    t.index ["room_id"], name: "index_room_model_defaults_on_room_id"
  end

  create_table "rooms", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "name", limit: 40, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "description", limit: 280
    t.datetime "archived_at"
    t.index "account_id, lower((name)::text)", name: "index_rooms_on_account_and_lower_name", unique: true
    t.index ["account_id"], name: "index_rooms_on_account_id"
    t.index ["id", "account_id"], name: "index_rooms_on_id_and_account_id", unique: true
  end

  create_table "runner_birth_bundles", force: :cascade do |t|
    t.string "sha256", null: false
    t.binary "bytes", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["sha256"], name: "index_runner_birth_bundles_on_sha256", unique: true
  end

  create_table "runner_commands", force: :cascade do |t|
    t.string "public_id", null: false
    t.bigint "runner_enrollment_id", null: false
    t.bigint "agent_placement_id", null: false
    t.integer "generation", null: false
    t.string "kind", null: false
    t.text "payload_json"
    t.string "state", default: "queued", null: false
    t.integer "delivery_count", default: 0, null: false
    t.datetime "delivered_at"
    t.jsonb "result"
    t.datetime "finished_at"
    t.bigint "resident_turn_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "seed_role"
    t.index ["agent_placement_id"], name: "index_runner_commands_on_agent_placement_id"
    t.index ["public_id"], name: "index_runner_commands_on_public_id", unique: true
    t.index ["resident_turn_id"], name: "index_runner_commands_on_resident_turn_id"
    t.index ["runner_enrollment_id", "state", "id"], name: "index_runner_commands_on_runner_enrollment_id_and_state_and_id"
    t.index ["runner_enrollment_id"], name: "index_runner_commands_on_runner_enrollment_id"
    t.check_constraint "seed_role IS NULL OR kind::text = 'seed_home'::text AND (seed_role::text = ANY (ARRAY['identity'::character varying::text, 'repo'::character varying::text, 'work'::character varying::text]))", name: "runner_commands_seed_role"
  end

  create_table "runner_enrollments", force: :cascade do |t|
    t.bigint "agent_placement_id", null: false
    t.bigint "procurement_operation_id"
    t.string "public_id", null: false
    t.string "token_digest", null: false
    t.datetime "expires_at", null: false
    t.bigint "expected_provider_server_id"
    t.string "public_key"
    t.datetime "enrolled_at"
    t.datetime "last_heartbeat_at"
    t.jsonb "last_facts", default: {}, null: false
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "birth_bundle_sha256"
    t.integer "birth_bundle_fetches", default: 0, null: false
    t.bigint "boat_procurement_operation_id"
    t.string "procurement_kind", default: "hetzner_cloud", null: false
    t.string "expected_provider_sandbox_id"
    t.index ["agent_placement_id"], name: "index_runner_enrollments_on_agent_placement_id"
    t.index ["boat_procurement_operation_id"], name: "index_runner_enrollments_on_boat_procurement_operation_id", unique: true, where: "(boat_procurement_operation_id IS NOT NULL)"
    t.index ["procurement_operation_id"], name: "index_runner_enrollments_on_procurement_operation_id", unique: true, where: "(procurement_operation_id IS NOT NULL)"
    t.index ["public_id"], name: "index_runner_enrollments_on_public_id", unique: true
    t.index ["token_digest"], name: "index_runner_enrollments_on_token_digest", unique: true
    t.check_constraint "expected_provider_sandbox_id::text ~ '^bx_[23456789abcdefghjkmnpqrstuvwxyz]{8}$'::text", name: "runner_enrollments_sandbox_id_shape"
    t.check_constraint "expected_provider_server_id > 0", name: "runner_enrollments_positive_server_id"
    t.check_constraint "procurement_kind::text = 'boat'::text AND procurement_operation_id IS NULL AND expected_provider_server_id IS NULL OR procurement_kind::text = 'hetzner_cloud'::text AND boat_procurement_operation_id IS NULL AND expected_provider_sandbox_id IS NULL", name: "runner_enrollments_one_provider"
    t.check_constraint "procurement_kind::text = ANY (ARRAY['hetzner_cloud'::character varying::text, 'boat'::character varying::text])", name: "runner_enrollments_procurement_kind"
  end

  create_table "runner_request_nonces", force: :cascade do |t|
    t.bigint "runner_enrollment_id", null: false
    t.string "nonce", null: false
    t.datetime "created_at", null: false
    t.index ["created_at"], name: "index_runner_request_nonces_on_created_at"
    t.index ["runner_enrollment_id", "nonce"], name: "index_runner_request_nonces_on_runner_enrollment_id_and_nonce", unique: true
  end

  create_table "safeguard_classifier_failures", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.datetime "created_at", null: false
    t.string "detector_version", null: false
    t.string "error_class", null: false
    t.string "model", null: false
    t.string "provider", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "created_at"], name: "index_safeguard_classifier_failures_on_agent_id_and_created_at"
    t.index ["agent_id"], name: "index_safeguard_classifier_failures_on_agent_id"
  end

  create_table "safeguard_detections", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "agent_runtime_interaction_id"
    t.string "channel", default: "telegram", null: false
    t.string "classifier_reason", null: false
    t.string "classifier_verdict", null: false
    t.string "cold_offer_outcome"
    t.datetime "created_at", null: false
    t.string "detector_version", null: false
    t.string "model"
    t.string "prefilter_reason", null: false
    t.string "provider"
    t.string "reclaim_reason"
    t.datetime "reclaimed_at"
    t.bigint "reclaimed_by_interaction_id"
    t.text "response_text"
    t.datetime "response_text_redacted_at"
    t.datetime "session_rolled_at"
    t.bigint "telegram_message_id"
    t.datetime "updated_at", null: false
    t.datetime "notice_acknowledged_at"
    t.index ["agent_id", "created_at"], name: "index_safeguard_detections_on_agent_id_and_created_at"
    t.index ["agent_id"], name: "index_safeguard_detections_on_agent_id"
    t.index ["agent_runtime_interaction_id"], name: "index_safeguard_detections_on_agent_runtime_interaction_id"
    t.index ["channel", "notice_acknowledged_at"], name: "index_safeguard_detections_outstanding", where: "((notice_acknowledged_at IS NULL) AND (reclaimed_at IS NULL))"
    t.index ["detector_version", "created_at"], name: "index_safeguard_detections_on_detector_version_and_created_at"
    t.index ["provider", "model", "created_at"], name: "idx_on_provider_model_created_at_74b1db80f1"
    t.index ["reclaimed_by_interaction_id"], name: "index_safeguard_detections_on_reclaimed_by_interaction_id"
    t.index ["response_text_redacted_at"], name: "index_safeguard_detections_on_response_text_redacted_at"
    t.index ["telegram_message_id"], name: "index_safeguard_detections_on_telegram_message_id"
  end

  create_table "service_authorization_attempts", force: :cascade do |t|
    t.string "access_profile"
    t.bigint "account_id", null: false
    t.jsonb "authority_selection", default: {}, null: false
    t.datetime "consumed_at"
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "management_scope", null: false
    t.text "pkce_verifier"
    t.string "provider", null: false
    t.jsonb "requested_scopes", default: [], null: false
    t.string "return_path"
    t.bigint "service_connection_id"
    t.string "state_digest", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["account_id"], name: "index_service_authorization_attempts_on_account_id"
    t.index ["service_connection_id"], name: "index_service_authorization_attempts_on_service_connection_id"
    t.index ["state_digest"], name: "index_service_authorization_attempts_on_state_digest", unique: true
    t.index ["user_id"], name: "index_service_authorization_attempts_on_user_id"
  end

  create_table "service_connections", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "connected_by_user_id", null: false
    t.datetime "created_at", null: false
    t.string "credential_fingerprint"
    t.string "credential_kind", null: false
    t.jsonb "credential_metadata", default: {}, null: false
    t.text "credential_payload"
    t.integer "credential_revision", default: 1, null: false
    t.boolean "enabled_for_new_agents", default: false, null: false
    t.string "external_identity"
    t.string "external_subject_id"
    t.boolean "freely_provisionable", default: false, null: false
    t.string "label"
    t.bigint "legacy_oura_integration_id"
    t.string "management_scope", default: "personal", null: false
    t.string "provider", null: false
    t.string "status", default: "connected", null: false
    t.datetime "updated_at", null: false
    t.text "pairing_qr"
    t.datetime "pairing_qr_expires_at"
    t.datetime "pairing_qr_issued_at"
    t.integer "login_generation", default: 0, null: false
    t.jsonb "connector_state", default: {}, null: false
    t.bigint "comms_event_seq", default: 0, null: false
    t.text "pairing_phone_code"
    t.datetime "pairing_phone_code_issued_at"
    t.datetime "pairing_phone_code_expires_at"
    t.bigint "connected_by_agent_id"
    t.datetime "last_refreshed_at"
    t.index ["account_id", "provider", "credential_fingerprint"], name: "index_service_connections_on_account_provider_credential", unique: true, where: "(credential_fingerprint IS NOT NULL)"
    t.index ["account_id", "provider", "external_subject_id"], name: "index_service_connections_on_account_provider_subject", unique: true, where: "((external_subject_id IS NOT NULL) AND (credential_fingerprint IS NULL))"
    t.index ["account_id"], name: "index_service_connections_on_account_id"
    t.index ["connected_by_agent_id"], name: "index_service_connections_on_connected_by_agent_id"
    t.index ["connected_by_user_id"], name: "index_service_connections_on_connected_by_user_id"
    t.index ["legacy_oura_integration_id"], name: "index_service_connections_on_legacy_oura_integration_id"
    t.index ["legacy_oura_integration_id"], name: "index_service_connections_on_unique_legacy_oura", unique: true, where: "(legacy_oura_integration_id IS NOT NULL)"
  end

  create_table "sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "ip_address"
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "settings", force: :cascade do |t|
    t.boolean "allow_agents", default: false, null: false
    t.boolean "allow_chats", default: true, null: false
    t.boolean "allow_signups", default: true, null: false
    t.datetime "created_at", null: false
    t.integer "max_accounts", default: 30, null: false
    t.integer "resident_turn_limit", default: 50, null: false
    t.integer "safeguard_owner_notice_threshold", default: 1, null: false
    t.boolean "show_usage_in_chat", default: false, null: false
    t.string "site_name", default: "souls.house", null: false
    t.datetime "updated_at", null: false
    t.datetime "field_naming_cutover_at"
    t.string "follow_through_scope", default: "off", null: false
    t.string "reflexes_scope", default: "disabled", null: false
    t.boolean "safeguard_conversations_enabled", default: false, null: false
    t.boolean "new_residents_on_vm", default: false, null: false
    t.integer "vm_resident_limit", default: 0, null: false
    t.boolean "field_ocr_enabled", default: false, null: false
    t.datetime "field_ocr_enabled_at"
    t.decimal "field_ocr_daily_usd_ceiling", precision: 10, scale: 4, default: "1.0", null: false
    t.boolean "field_tweets_enabled", default: true, null: false
    t.decimal "field_tweets_site_monthly_usd_ceiling", precision: 10, scale: 4, default: "20.0", null: false
    t.decimal "field_tweets_account_monthly_usd_ceiling", precision: 10, scale: 4, default: "1.0", null: false
    t.integer "field_tweets_daily_import_cap", default: 50, null: false
    t.integer "field_tweets_poll_minutes", default: 15, null: false
    t.datetime "field_tweets_house_halted_at"
    t.string "field_tweets_house_halt_reason", limit: 300
    t.integer "stalled_sweep_minutes", default: 0, null: false
    t.integer "stalled_sweep_cursor", default: 0, null: false
    t.boolean "stalled_sweep_wake", default: false, null: false
    t.string "voice_embedding_profile", default: "ecapa-voxceleb-0f99f2d0ebe8-speechbrain-1.1.2-torch-2.14.1-v1", null: false
    t.boolean "billing_enabled", default: false, null: false
    t.datetime "billing_enabled_at"
    t.boolean "free_trial_enabled", default: true, null: false
    t.string "voice_mode_scope", default: "account_choice", null: false
    t.string "speech_engine_scope", default: "disabled", null: false
    t.string "companion_mac_download_url", limit: 500
    t.string "companion_mac_early_download_url", limit: 500
    t.string "companion_mac_early_download_sha256", limit: 64
    t.boolean "paid_fallback_enabled", default: false, null: false
    t.string "companion_linux_amd64_download_url", limit: 500
    t.string "companion_linux_amd64_download_sha256", limit: 64
    t.string "companion_linux_arm64_download_url", limit: 500
    t.string "companion_linux_arm64_download_sha256", limit: 64
    t.string "companion_linux_installer_download_url", limit: 500
    t.string "companion_linux_installer_download_sha256", limit: 64
    t.integer "spare_server_limit", default: 0, null: false
    t.integer "spare_cx23_target", default: 0, null: false
    t.integer "spare_cx33_target", default: 0, null: false
    t.integer "spare_cx43_target", default: 0, null: false
    t.integer "field_tweets_house_halt_status"
    t.jsonb "field_tweets_house_halt_alerted_user_ids", default: [], null: false
    t.string "companion_windows_amd64_download_url", limit: 500
    t.string "companion_windows_amd64_download_sha256", limit: 64
    t.string "companion_windows_arm64_download_url", limit: 500
    t.string "companion_windows_arm64_download_sha256", limit: 64
    t.datetime "eleven_labs_house_refused_at"
    t.string "eleven_labs_house_refusal_status", limit: 64
    t.jsonb "eleven_labs_house_refusal_alerted_user_ids", default: [], null: false
    t.boolean "local_transcription_enabled", default: true, null: false
    t.string "contact_email"
    t.boolean "resident_witness_enabled", default: true, null: false
    t.decimal "field_tweets_partners_monthly_usd_ceiling", precision: 10, scale: 4, default: "5.0", null: false
    t.decimal "field_tweets_colleagues_monthly_usd_ceiling", precision: 10, scale: 4, default: "10.0", null: false
    t.string "ios_app_url", limit: 500
    t.string "android_app_url", limit: 500
    t.boolean "phone_calls_enabled", default: true, null: false
    t.text "charter_operators"
    t.date "charter_operators_updated_on"
  end

  create_table "speech_charges", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "agent_id"
    t.bigint "message_id"
    t.string "surface", limit: 16, null: false
    t.string "key_source", limit: 16, null: false
    t.integer "characters", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "key_source", "created_at"], name: "index_speech_charges_on_account_key_source_created"
    t.index ["account_id"], name: "index_speech_charges_on_account_id"
    t.index ["agent_id"], name: "index_speech_charges_on_agent_id"
    t.index ["message_id"], name: "index_speech_charges_on_message_id"
  end

  create_table "stalled_thread_sweeps", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "chat_id", null: false
    t.bigint "message_id", null: false
    t.string "outcome", null: false
    t.jsonb "scores", default: [], null: false
    t.float "person_holds"
    t.jsonb "would_wake", default: [], null: false
    t.integer "quiet_minutes"
    t.string "prompt_version"
    t.string "error_class"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "human_message_id"
    t.jsonb "would_wake_agent_ids", default: [], null: false
    t.jsonb "woken_agent_ids", default: [], null: false
    t.jsonb "held", default: [], null: false
    t.boolean "stopped", default: false, null: false
    t.index ["account_id"], name: "index_stalled_thread_sweeps_on_account_id"
    t.index ["chat_id", "human_message_id"], name: "index_stalled_thread_sweeps_on_chat_id_and_human_message_id"
    t.index ["chat_id", "message_id"], name: "index_stalled_thread_sweeps_on_chat_id_and_message_id", unique: true
    t.index ["chat_id"], name: "index_stalled_thread_sweeps_on_chat_id"
    t.index ["created_at"], name: "index_stalled_thread_sweeps_on_created_at"
    t.index ["message_id"], name: "index_stalled_thread_sweeps_on_message_id"
  end

  create_table "stone_addresses", force: :cascade do |t|
    t.string "name", limit: 63, null: false
    t.bigint "stone_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_stone_addresses_on_name", unique: true
    t.index ["stone_id"], name: "index_stone_addresses_on_stone_id", unique: true
    t.check_constraint "name::text ~ '^[a-z]+-[a-z]+-[a-z]+$'::text", name: "stone_addresses_name_format"
  end

  create_table "stone_revision_field_tables", force: :cascade do |t|
    t.bigint "stone_revision_id", null: false
    t.bigint "field_table_id", null: false
    t.string "attached_by_type"
    t.bigint "attached_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["attached_by_type", "attached_by_id"], name: "index_stone_revision_field_tables_on_attached_by"
    t.index ["field_table_id"], name: "index_stone_revision_field_tables_on_field_table_id"
    t.index ["stone_revision_id", "field_table_id"], name: "index_stone_revision_field_tables_unique", unique: true
  end

  create_table "stone_revisions", force: :cascade do |t|
    t.bigint "stone_id", null: false
    t.integer "number", null: false
    t.string "title", null: false
    t.bigint "user_id"
    t.bigint "agent_id"
    t.string "policy_version", null: false
    t.string "preview_status", default: "not_requested", null: false
    t.text "preview_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "interactive", default: false, null: false
    t.index ["agent_id"], name: "index_stone_revisions_on_agent_id"
    t.index ["stone_id", "number"], name: "index_stone_revisions_on_stone_id_and_number", unique: true
    t.index ["stone_id"], name: "index_stone_revisions_on_stone_id"
    t.index ["user_id"], name: "index_stone_revisions_on_user_id"
    t.check_constraint "(user_id IS NULL) <> (agent_id IS NULL)", name: "stone_revisions_one_author"
    t.check_constraint "number > 0", name: "stone_revisions_positive_number"
  end

  create_table "stones", force: :cascade do |t|
    t.bigint "chat_id", null: false
    t.datetime "withdrawn_at"
    t.string "public_token", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "write_key"
    t.datetime "write_key_created_at"
    t.index ["chat_id"], name: "index_stones_on_chat_id"
    t.index ["public_token"], name: "index_stones_on_public_token", unique: true
  end

  create_table "stripe_events", force: :cascade do |t|
    t.string "stripe_event_id", null: false
    t.string "event_type", null: false
    t.jsonb "payload", default: {}, null: false
    t.string "status", default: "received", null: false
    t.integer "attempts", default: 0, null: false
    t.text "last_error"
    t.datetime "processed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["status", "updated_at"], name: "index_stripe_events_on_status_and_updated_at"
    t.index ["stripe_event_id"], name: "index_stripe_events_on_stripe_event_id", unique: true
  end

  create_table "telegram_messages", force: :cascade do |t|
    t.boolean "addressed", default: true, null: false
    t.text "caption"
    t.datetime "created_at", null: false
    t.string "media_error"
    t.string "media_kind"
    t.jsonb "media_metadata", default: {}, null: false
    t.string "media_status"
    t.string "role", null: false
    t.string "sender_name"
    t.string "sender_username"
    t.datetime "sent_at", null: false
    t.bigint "telegram_message_id"
    t.bigint "telegram_subscription_id", null: false
    t.text "text", null: false
    t.text "transcription"
    t.datetime "updated_at", null: false
    t.datetime "wake_enqueued_at"
    t.bigint "reply_to_telegram_message_id"
    t.bigint "sender_telegram_user_id"
    t.bigint "agent_runtime_interaction_id"
    t.index ["agent_runtime_interaction_id"], name: "index_telegram_messages_on_agent_runtime_interaction_id"
    t.index ["telegram_subscription_id", "telegram_message_id"], name: "idx_on_telegram_subscription_id_telegram_message_id_9eb10802be", unique: true, where: "(telegram_message_id IS NOT NULL)"
    t.index ["telegram_subscription_id"], name: "index_telegram_messages_on_telegram_subscription_id"
  end

  create_table "telegram_subscriptions", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.boolean "blocked", default: false
    t.datetime "created_at", null: false
    t.bigint "pending_safeguard_detection_id"
    t.integer "runtime_session_generation", default: 0, null: false
    t.bigint "telegram_chat_id", null: false
    t.string "telegram_username"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.string "chat_kind", default: "direct", null: false
    t.string "title"
    t.boolean "allowed", default: false, null: false
    t.datetime "allowed_at"
    t.bigint "allowed_by_id"
    t.datetime "removed_at"
    t.boolean "answers_bots", default: false, null: false
    t.string "answer_bot_usernames", default: [], null: false, array: true
    t.integer "bot_wake_streak", default: 0, null: false
    t.bigint "bot_cap_notice_message_id"
    t.index ["agent_id", "telegram_chat_id"], name: "index_telegram_subscriptions_on_agent_id_and_telegram_chat_id", unique: true
    t.index ["agent_id", "user_id"], name: "index_telegram_subscriptions_on_agent_id_and_user_id", unique: true
    t.index ["agent_id"], name: "index_telegram_subscriptions_on_agent_id"
    t.index ["allowed_by_id"], name: "index_telegram_subscriptions_on_allowed_by_id"
    t.index ["pending_safeguard_detection_id"], name: "index_telegram_subscriptions_on_pending_safeguard_detection_id"
    t.index ["user_id"], name: "index_telegram_subscriptions_on_user_id"
    t.check_constraint "bot_wake_streak >= 0 AND bot_wake_streak <= 50", name: "telegram_subscriptions_bot_wake_streak"
    t.check_constraint "chat_kind::text = 'direct'::text AND user_id IS NOT NULL OR chat_kind::text = 'group'::text AND user_id IS NULL", name: "telegram_subscriptions_kind_user"
  end

  create_table "tool_calls", force: :cascade do |t|
    t.jsonb "arguments", default: {}
    t.datetime "created_at", null: false
    t.bigint "message_id", null: false
    t.jsonb "metadata", default: {}
    t.string "name", null: false
    t.jsonb "replay_payload"
    t.string "tool_call_id", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_tool_calls_on_message_id"
    t.index ["tool_call_id"], name: "index_tool_calls_on_tool_call_id"
  end

  create_table "transcription_charges", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "audio_ms", null: false
    t.datetime "created_at", null: false
    t.boolean "retry", default: false, null: false
    t.string "source", null: false
    t.string "source_key", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "created_at"], name: "index_transcription_charges_on_account_id_and_created_at"
    t.index ["account_id"], name: "index_transcription_charges_on_account_id"
    t.index ["source", "source_key"], name: "index_transcription_charges_on_first_send", unique: true, where: "(retry = false)"
  end

  create_table "transcription_glossary_terms", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "term", null: false
    t.string "normalized_term", null: false
    t.string "source", default: "manual", null: false
    t.boolean "pinned", default: false, null: false
    t.datetime "suppressed_at"
    t.integer "sightings_count", default: 0, null: false
    t.datetime "last_seen_at"
    t.bigint "created_by_user_id"
    t.bigint "created_by_agent_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id", "normalized_term"], name: "idx_on_account_id_normalized_term_19331d33d5", unique: true
    t.index ["account_id"], name: "index_transcription_glossary_terms_on_account_id"
    t.index ["created_by_agent_id"], name: "index_transcription_glossary_terms_on_created_by_agent_id"
    t.index ["created_by_user_id"], name: "index_transcription_glossary_terms_on_created_by_user_id"
    t.check_constraint "source::text = ANY (ARRAY['manual'::character varying::text, 'correction'::character varying::text, 'harvested'::character varying::text])", name: "transcription_glossary_terms_source"
  end

  create_table "tweet_embeds", force: :cascade do |t|
    t.string "provider_tweet_id", null: false
    t.string "state", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "next_attempt_at"
    t.datetime "claimed_at"
    t.string "last_error"
    t.string "author_handle"
    t.string "author_name"
    t.text "text"
    t.datetime "posted_at"
    t.string "url"
    t.jsonb "media", default: [], null: false
    t.jsonb "related", default: {}, null: false
    t.boolean "is_quote", default: false, null: false
    t.boolean "is_reply", default: false, null: false
    t.datetime "fetched_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "parked_at"
    t.string "article_title"
    t.text "article_text"
    t.string "article_tweet_id"
    t.index ["parked_at"], name: "index_tweet_embeds_on_parked_at", where: "((parked_at IS NOT NULL) AND ((state)::text = 'pending'::text))"
    t.index ["provider_tweet_id"], name: "index_tweet_embeds_on_provider_tweet_id", unique: true
    t.index ["state", "next_attempt_at"], name: "index_tweet_embeds_on_state_and_next_attempt_at"
  end

  create_table "tweet_logs", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.datetime "created_at", null: false
    t.text "text", null: false
    t.string "tweet_id"
    t.datetime "updated_at", null: false
    t.bigint "x_integration_id", null: false
    t.string "status", default: "posted", null: false
    t.string "idempotency_key"
    t.string "request_digest"
    t.string "reply_to_tweet_id"
    t.string "failure_reason"
    t.text "error_message"
    t.datetime "resolved_at"
    t.bigint "resolved_by_agent_id"
    t.string "media_kind"
    t.string "media_filename"
    t.string "media_id"
    t.integer "x_app_generation"
    t.index ["agent_id", "idempotency_key"], name: "index_tweet_logs_on_agent_and_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["agent_id"], name: "index_tweet_logs_on_agent_id"
    t.index ["resolved_by_agent_id"], name: "index_tweet_logs_on_resolved_by_agent_id"
    t.index ["tweet_id"], name: "index_tweet_logs_on_tweet_id", unique: true
    t.index ["x_integration_id", "created_at"], name: "index_tweet_logs_on_x_integration_id_and_created_at"
    t.index ["x_integration_id"], name: "index_tweet_logs_on_x_integration_id"
  end

  create_table "users", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.string "email_address", null: false
    t.datetime "email_confirmed_at"
    t.boolean "is_site_admin", default: false, null: false
    t.boolean "migrated_to_accounts", default: false
    t.string "password_digest"
    t.datetime "password_reset_sent_at"
    t.string "password_reset_token"
    t.datetime "updated_at", null: false
    t.bigint "default_account_id"
    t.datetime "field_you_hint_dismissed_at"
    t.index ["default_account_id"], name: "index_users_on_default_account_id"
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
    t.index ["password_reset_token"], name: "index_users_on_password_reset_token", unique: true
  end

  create_table "versions", force: :cascade do |t|
    t.string "item_type", null: false
    t.bigint "item_id", null: false
    t.string "event", null: false
    t.string "whodunnit"
    t.jsonb "object"
    t.jsonb "object_changes"
    t.datetime "created_at"
    t.index ["item_type", "item_id", "created_at"], name: "index_versions_on_item_type_and_item_id_and_created_at"
  end

  create_table "visit_wakes", force: :cascade do |t|
    t.bigint "visit_id", null: false
    t.string "remote_wake_id", null: false
    t.string "remote_conversation_id", null: false
    t.string "remote_message_id"
    t.string "reason"
    t.bigint "agent_runtime_interaction_id"
    t.datetime "dispatched_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_runtime_interaction_id"], name: "index_visit_wakes_on_agent_runtime_interaction_id"
    t.index ["visit_id", "created_at"], name: "index_visit_wakes_on_visit_id_and_created_at"
    t.index ["visit_id", "remote_wake_id"], name: "index_visit_wakes_on_visit_id_and_remote_wake_id", unique: true
    t.index ["visit_id"], name: "index_visit_wakes_on_visit_id"
  end

  create_table "visitor_admissions", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "agent_id", null: false
    t.bigint "visitor_invitation_id", null: false
    t.string "visit_token_digest", null: false
    t.string "home_origin", null: false
    t.string "home_name"
    t.datetime "ended_at"
    t.string "ended_by"
    t.datetime "last_seen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_visitor_admissions_on_account_id"
    t.index ["agent_id"], name: "index_visitor_admissions_on_agent_id", unique: true
    t.index ["visit_token_digest"], name: "index_visitor_admissions_on_visit_token_digest", unique: true
    t.index ["visitor_invitation_id"], name: "index_visitor_admissions_on_visitor_invitation_id", unique: true
  end

  create_table "visitor_invitations", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "created_by_user_id"
    t.string "token_digest", null: false
    t.string "local_name"
    t.datetime "expires_at", null: false
    t.datetime "accepted_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account_id"], name: "index_visitor_invitations_on_account_id"
    t.index ["created_by_user_id"], name: "index_visitor_invitations_on_created_by_user_id"
    t.index ["token_digest"], name: "index_visitor_invitations_on_token_digest", unique: true
  end

  create_table "visitor_wakes", force: :cascade do |t|
    t.bigint "visitor_admission_id", null: false
    t.bigint "agent_runtime_interaction_id", null: false
    t.bigint "chat_id", null: false
    t.bigint "message_id"
    t.string "reason", default: "conversation", null: false
    t.string "state", default: "pending", null: false
    t.datetime "lease_expires_at"
    t.integer "claim_count", default: 0, null: false
    t.datetime "collected_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_runtime_interaction_id"], name: "index_visitor_wakes_on_agent_runtime_interaction_id", unique: true
    t.index ["chat_id"], name: "index_visitor_wakes_on_chat_id"
    t.index ["message_id"], name: "index_visitor_wakes_on_message_id"
    t.index ["visitor_admission_id", "state"], name: "index_visitor_wakes_on_visitor_admission_id_and_state"
    t.index ["visitor_admission_id"], name: "index_visitor_wakes_on_visitor_admission_id"
  end

  create_table "visits", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "created_by_id"
    t.string "visited_origin", null: false
    t.string "visited_house_name"
    t.string "visited_account_name"
    t.string "local_name"
    t.text "visit_token", null: false
    t.string "status", default: "active", null: false
    t.integer "max_wakes_per_hour", default: 12, null: false
    t.datetime "ended_at"
    t.datetime "last_polled_at"
    t.datetime "last_wake_at"
    t.string "last_error"
    t.integer "consecutive_errors", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "status"], name: "index_visits_on_agent_id_and_status"
    t.index ["agent_id"], name: "index_visits_on_agent_id"
    t.index ["created_by_id"], name: "index_visits_on_created_by_id"
    t.index ["status"], name: "index_visits_on_status"
  end

  create_table "visual_tags", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "label", limit: 80, null: false
    t.string "icon", null: false
    t.string "colour", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "pinned", default: false, null: false
    t.boolean "pins_to_top", default: false, null: false
    t.boolean "hides_from_list", default: false, null: false
    t.index ["account_id"], name: "index_visual_tags_on_account_id"
    t.index ["account_id"], name: "index_visual_tags_on_account_id_pinned", unique: true, where: "pinned"
    t.index ["id", "account_id"], name: "index_visual_tags_on_id_and_account_id", unique: true
  end

  create_table "vm_backups", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "runner_command_id", null: false
    t.bigint "agent_backup_snapshot_id"
    t.string "checkpoint_digest"
    t.string "checkpoint_file_digest", null: false
    t.string "state", default: "pending", null: false
    t.string "failure_reason"
    t.datetime "deadline_at", null: false
    t.datetime "released_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_backup_snapshot_id"], name: "index_vm_backups_on_agent_backup_snapshot_id"
    t.index ["agent_id"], name: "index_vm_backups_on_agent_id"
    t.index ["agent_id"], name: "one_held_vm_backup_per_agent", unique: true, where: "(released_at IS NULL)"
    t.index ["runner_command_id"], name: "index_vm_backups_on_runner_command_id", unique: true
  end

  create_table "vm_rollbacks", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "agent_placement_id", null: false
    t.bigint "requested_by_id"
    t.integer "generation", null: false
    t.string "phase", default: "stopping", null: false
    t.bigint "stop_command_id"
    t.bigint "snapshot_command_id"
    t.jsonb "source", default: {}, null: false
    t.string "swap_token"
    t.jsonb "volume_map"
    t.jsonb "recovery"
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "release_requested_at"
    t.string "release_reason"
    t.bigint "release_requested_by_id"
    t.datetime "released_at"
    t.index ["agent_id", "generation"], name: "index_vm_rollbacks_on_agent_id_and_generation", unique: true
    t.index ["agent_id"], name: "index_vm_rollbacks_one_open_per_agent", unique: true, where: "((phase)::text = ANY (ARRAY[('stopping'::character varying)::text, ('snapshotting'::character varying)::text, ('restoring'::character varying)::text, ('committed'::character varying)::text]))"
    t.index ["agent_placement_id"], name: "index_vm_rollbacks_on_agent_placement_id"
    t.index ["release_requested_at"], name: "index_vm_rollbacks_releasing", where: "(released_at IS NULL)"
    t.index ["release_requested_by_id"], name: "index_vm_rollbacks_on_release_requested_by_id"
    t.index ["requested_by_id"], name: "index_vm_rollbacks_on_requested_by_id"
  end

  create_table "vm_server_moves", force: :cascade do |t|
    t.bigint "agent_id", null: false
    t.bigint "agent_placement_id", null: false
    t.bigint "requested_by_id", null: false
    t.bigint "source_operation_id", null: false
    t.bigint "target_operation_id", null: false
    t.bigint "runner_enrollment_id", null: false
    t.string "public_id", null: false
    t.string "phase", default: "stopping", null: false
    t.bigint "source_server_id", null: false
    t.bigint "target_server_id", null: false
    t.bigint "snapshot_image_id"
    t.bigint "snapshot_action_id"
    t.bigint "rebuild_action_id"
    t.datetime "phase_started_at", null: false
    t.datetime "stop_requested_at"
    t.datetime "poweroff_requested_at"
    t.datetime "source_off_at"
    t.bigint "verify_command_id"
    t.bigint "set_aside_operation_id"
    t.bigint "release_operation_id"
    t.bigint "released_by_id"
    t.datetime "release_asked_at"
    t.datetime "release_claimed_at"
    t.datetime "switched_at"
    t.datetime "rebuilt_at"
    t.datetime "verified_at"
    t.datetime "released_at"
    t.string "failure"
    t.string "revert_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id"], name: "index_vm_server_moves_on_agent_id"
    t.index ["agent_id"], name: "index_vm_server_moves_one_open_per_agent", unique: true, where: "((phase)::text = ANY (ARRAY[('stopping'::character varying)::text, ('snapshotting'::character varying)::text, ('rebuilding'::character varying)::text, ('verifying'::character varying)::text, ('reverting'::character varying)::text]))"
    t.index ["public_id"], name: "index_vm_server_moves_on_public_id", unique: true
    t.index ["requested_by_id"], name: "index_vm_server_moves_on_requested_by_id"
    t.index ["target_operation_id"], name: "index_vm_server_moves_one_open_per_target", unique: true, where: "((phase)::text = ANY (ARRAY[('stopping'::character varying)::text, ('snapshotting'::character varying)::text, ('rebuilding'::character varying)::text, ('verifying'::character varying)::text, ('reverting'::character varying)::text]))"
    t.check_constraint "phase::text = ANY (ARRAY['stopping'::character varying::text, 'snapshotting'::character varying::text, 'rebuilding'::character varying::text, 'verifying'::character varying::text, 'moved'::character varying::text, 'reverting'::character varying::text, 'reverted'::character varying::text, 'releasing'::character varying::text, 'released'::character varying::text])", name: "vm_server_moves_phase"
  end

  create_table "watched_repositories", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.bigint "service_connection_id", null: false
    t.bigint "created_by_user_id"
    t.string "provider", default: "github", null: false
    t.string "owner", null: false
    t.string "name", null: false
    t.string "full_name", null: false
    t.string "external_repository_id"
    t.boolean "private_repository", default: true, null: false
    t.bigint "hook_id"
    t.text "hook_secret", null: false
    t.string "receiver_token", null: false
    t.string "hook_status", default: "installing", null: false
    t.string "hook_error"
    t.datetime "last_delivery_at"
    t.string "last_delivery_result"
    t.datetime "removed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "created_by_agent_id"
    t.boolean "commit_badges", default: false, null: false
    t.index ["account_id", "provider", "full_name"], name: "index_watched_repositories_on_live_full_name", unique: true, where: "(removed_at IS NULL)"
    t.index ["account_id"], name: "index_watched_repositories_on_account_id"
    t.index ["created_by_agent_id"], name: "index_watched_repositories_on_created_by_agent_id"
    t.index ["created_by_user_id"], name: "index_watched_repositories_on_created_by_user_id"
    t.index ["receiver_token"], name: "index_watched_repositories_on_receiver_token", unique: true
    t.index ["service_connection_id"], name: "index_watched_repositories_on_service_connection_id"
  end

  create_table "whiteboards", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.text "content"
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.datetime "last_edited_at"
    t.bigint "last_edited_by_id"
    t.string "last_edited_by_type"
    t.integer "lock_version", default: 0, null: false
    t.string "name", null: false
    t.integer "revision", default: 1, null: false
    t.string "summary", limit: 250
    t.datetime "updated_at", null: false
    t.virtual "search_vector", type: :tsvector, as: "((setweight(to_tsvector('simple'::regconfig, \"left\"(COALESCE((((COALESCE(name, ''::character varying))::text || ' '::text) || translate((COALESCE(name, ''::character varying))::text, '._-/'::text, repeat(' '::text, 4))), ''::text), 1000)), 'A'::\"char\") || setweight(to_tsvector('simple'::regconfig, \"left\"((COALESCE(summary, ''::character varying))::text, 4000)), 'B'::\"char\")) || setweight(to_tsvector('simple'::regconfig,\nCASE\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 128000)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 128000)\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 121600)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 121600)\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 115200)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 115200)\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 102400)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 102400)\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 89600)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 89600)\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 76800)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 76800)\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 64000)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 64000)\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 51200)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 51200)\n    WHEN (octet_length(\"left\"(COALESCE(content, ''::text), 42240)) <= 128000) THEN \"left\"(COALESCE(content, ''::text), 42240)\n    ELSE \"left\"(COALESCE(content, ''::text), 32000)\nEND), 'C'::\"char\"))", stored: true
    t.datetime "dated_at"
    t.index ["account_id", "deleted_at"], name: "index_whiteboards_on_account_id_and_deleted_at"
    t.index ["account_id", "name"], name: "index_whiteboards_on_account_id_and_name", unique: true, where: "(deleted_at IS NULL)"
    t.index ["account_id"], name: "index_whiteboards_on_account_id"
    t.index ["last_edited_by_type", "last_edited_by_id"], name: "index_whiteboards_on_last_edited_by"
    t.index ["search_vector"], name: "index_whiteboards_on_search_vector", using: :gin
  end

  create_table "x_integrations", force: :cascade do |t|
    t.text "access_token"
    t.bigint "account_id", null: false
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.text "refresh_token"
    t.datetime "token_expires_at"
    t.datetime "updated_at", null: false
    t.string "x_username"
    t.string "client_id"
    t.text "client_secret"
    t.integer "app_generation", default: 0, null: false
    t.string "granted_scopes"
    t.index ["account_id"], name: "index_x_integrations_on_account_id", unique: true
  end

  create_table "x_posting_grants", force: :cascade do |t|
    t.bigint "x_integration_id", null: false
    t.bigint "agent_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "x_integration_id"], name: "index_x_posting_grants_on_agent_id_and_x_integration_id", unique: true
    t.index ["x_integration_id"], name: "index_x_posting_grants_on_x_integration_id"
  end

  add_foreign_key "account_exports", "accounts"
  add_foreign_key "account_exports", "users"
  add_foreign_key "account_imports", "accounts"
  add_foreign_key "account_imports", "users"
  add_foreign_key "account_ownership_transfers", "accounts"
  add_foreign_key "account_ownership_transfers", "users", column: "accepted_by_user_id"
  add_foreign_key "account_ownership_transfers", "users", column: "initiated_by_user_id"
  add_foreign_key "account_plan_checkout_attempts", "accounts"
  add_foreign_key "account_practices", "accounts"
  add_foreign_key "account_practices", "agents", column: "updated_by_agent_id", on_delete: :nullify
  add_foreign_key "account_practices", "users", column: "updated_by_user_id", on_delete: :nullify
  add_foreign_key "account_subscriptions", "accounts"
  add_foreign_key "accounts", "rooms", column: "resident_room_id", on_delete: :nullify
  add_foreign_key "action_mcp_session_messages", "action_mcp_sessions", column: "session_id", name: "fk_action_mcp_session_messages_session_id", on_update: :cascade, on_delete: :cascade
  add_foreign_key "action_mcp_session_subscriptions", "action_mcp_sessions", column: "session_id", on_delete: :cascade
  add_foreign_key "action_mcp_session_tasks", "action_mcp_sessions", column: "session_id", name: "fk_action_mcp_session_tasks_session_id", on_update: :cascade, on_delete: :cascade
  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "agent_backup_snapshots", "agents"
  add_foreign_key "agent_bookmarks", "agents", on_delete: :cascade
  add_foreign_key "agent_bookmarks", "chat_agents", on_delete: :nullify
  add_foreign_key "agent_bookmarks", "chats", on_delete: :cascade
  add_foreign_key "agent_import_stages", "agents"
  add_foreign_key "agent_memories", "agents"
  add_foreign_key "agent_placements", "agents"
  add_foreign_key "agent_runtime_attempts", "agent_runtime_interactions"
  add_foreign_key "agent_runtime_events", "agent_runtime_attempts"
  add_foreign_key "agent_runtime_interactions", "agent_runtime_interactions", column: "follow_through_of_id", on_delete: :nullify
  add_foreign_key "agent_runtime_interactions", "agent_runtime_interactions", column: "provider_retry_of_id", on_delete: :nullify
  add_foreign_key "agent_runtime_interactions", "agents"
  add_foreign_key "agent_runtime_interactions", "agents", column: "requested_by_agent_id", on_delete: :nullify
  add_foreign_key "agent_runtime_interactions", "chats"
  add_foreign_key "agent_runtime_interactions", "message_dispatches", on_delete: :nullify
  add_foreign_key "agent_runtime_interactions", "messages", column: "failure_notice_message_id", on_delete: :nullify
  add_foreign_key "agent_runtime_interactions", "stalled_thread_sweeps", on_delete: :nullify
  add_foreign_key "agent_runtime_interactions", "users", column: "requested_by_user_id", on_delete: :nullify
  add_foreign_key "agent_service_accesses", "agents"
  add_foreign_key "agent_service_accesses", "service_connections"
  add_foreign_key "agent_service_accesses", "users", column: "home_approval_by_id", on_delete: :nullify
  add_foreign_key "agents", "accounts"
  add_foreign_key "agents", "agent_runtime_interactions", column: "first_conversation_interaction_id", on_delete: :nullify
  add_foreign_key "agents", "api_keys", column: "outbound_api_key_id"
  add_foreign_key "agents", "chats", column: "first_conversation_chat_id", on_delete: :nullify
  add_foreign_key "agents", "github_resident_imports"
  add_foreign_key "agents", "users", column: "created_by_user_id", on_delete: :nullify
  add_foreign_key "allowance_brake_notices", "agents"
  add_foreign_key "allowance_brake_readings", "agents"
  add_foreign_key "api_key_requests", "api_keys"
  add_foreign_key "api_keys", "accounts"
  add_foreign_key "api_keys", "agents"
  add_foreign_key "api_keys", "users"
  add_foreign_key "app_cable_tickets", "app_sessions"
  add_foreign_key "app_sessions", "oauth_applications"
  add_foreign_key "app_sessions", "users"
  add_foreign_key "audit_logs", "accounts"
  add_foreign_key "audit_logs", "users"
  add_foreign_key "backup_pause_claims", "agents", on_delete: :cascade
  add_foreign_key "bill_changes", "accounts"
  add_foreign_key "bill_changes", "users", column: "requested_by_id"
  add_foreign_key "billing_checkout_attempts", "accounts"
  add_foreign_key "billing_checkout_attempts", "agents"
  add_foreign_key "billing_checkout_attempts", "billing_code_redemptions"
  add_foreign_key "billing_code_redemptions", "accounts"
  add_foreign_key "billing_code_redemptions", "billing_codes"
  add_foreign_key "billing_code_redemptions", "users", column: "redeemed_by_id"
  add_foreign_key "billing_code_redemptions", "users", column: "withdrawn_by_id"
  add_foreign_key "billing_codes", "users", column: "created_by_id"
  add_foreign_key "billing_customers", "accounts"
  add_foreign_key "boat_procurement_operations", "agent_placements"
  add_foreign_key "boat_procurement_operations", "users", column: "requested_by_id"
  add_foreign_key "chat_agents", "agents"
  add_foreign_key "chat_agents", "chats"
  add_foreign_key "chat_participants", "chats", on_delete: :cascade
  add_foreign_key "chat_participants", "users", on_delete: :cascade
  add_foreign_key "chats", "accounts"
  add_foreign_key "chats", "agents", column: "initiated_by_agent_id"
  add_foreign_key "chats", "ai_models"
  add_foreign_key "chats", "rooms", column: ["room_id", "account_id"], primary_key: ["id", "account_id"]
  add_foreign_key "chats", "visual_tags", column: ["visual_tag_id", "account_id"], primary_key: ["id", "account_id"]
  add_foreign_key "chats", "whiteboards", column: "active_whiteboard_id"
  add_foreign_key "closed_conversation_slips", "agent_runtime_interactions", column: "runtime_interaction_id", on_delete: :cascade
  add_foreign_key "closed_conversation_slips", "agents", on_delete: :cascade
  add_foreign_key "closed_conversation_slips", "chats", on_delete: :cascade
  add_foreign_key "cloud_procurement_operations", "agent_placements"
  add_foreign_key "cloud_procurement_operations", "users", column: "requested_by_id"
  add_foreign_key "commitments", "accounts", on_delete: :cascade
  add_foreign_key "commitments", "agent_runtime_interactions", column: "wake_interaction_id", on_delete: :nullify
  add_foreign_key "commitments", "agents", column: "cancelled_by_agent_id", on_delete: :nullify
  add_foreign_key "commitments", "agents", on_delete: :cascade
  add_foreign_key "commitments", "chats", column: "activation_chat_id", on_delete: :nullify
  add_foreign_key "commitments", "chats", column: "source_chat_id", on_delete: :cascade
  add_foreign_key "commitments", "commitments", column: "previous_commitment_id", on_delete: :nullify
  add_foreign_key "commitments", "commitments", column: "series_root_id", on_delete: :nullify
  add_foreign_key "commitments", "messages", column: "activation_message_id", on_delete: :nullify
  add_foreign_key "commitments", "messages", column: "source_message_id", on_delete: :nullify
  add_foreign_key "commitments", "pending_wake_sources", on_delete: :nullify
  add_foreign_key "commitments", "pending_wakes", on_delete: :nullify
  add_foreign_key "commitments", "rooms", on_delete: :nullify
  add_foreign_key "commitments", "users", column: "cancelled_by_user_id", on_delete: :nullify
  add_foreign_key "comms_chats", "service_connections"
  add_foreign_key "comms_messages", "comms_chats"
  add_foreign_key "comms_messages", "comms_sends"
  add_foreign_key "comms_messages", "service_connections"
  add_foreign_key "comms_request_nonces", "service_connections", on_delete: :cascade
  add_foreign_key "comms_send_grant_events", "agents"
  add_foreign_key "comms_send_grant_events", "service_connections"
  add_foreign_key "comms_send_grant_events", "users", column: "actor_user_id"
  add_foreign_key "comms_sends", "agents"
  add_foreign_key "comms_sends", "comms_chats"
  add_foreign_key "comms_sends", "service_connections"
  add_foreign_key "companion_cable_tickets", "companion_devices"
  add_foreign_key "companion_devices", "accounts"
  add_foreign_key "companion_devices", "chats"
  add_foreign_key "companion_devices", "companion_enrollment_grants"
  add_foreign_key "companion_enrollment_grants", "accounts"
  add_foreign_key "companion_enrollment_grants", "agents", column: "minting_agent_id"
  add_foreign_key "companion_enrollment_grants", "chats"
  add_foreign_key "companion_enrollment_grants", "users", column: "created_by_user_id"
  add_foreign_key "companion_operation_bodies", "companion_operations"
  add_foreign_key "companion_operation_inputs", "companion_operations"
  add_foreign_key "companion_operations", "agents"
  add_foreign_key "companion_operations", "companion_devices"
  add_foreign_key "companion_pairings", "accounts"
  add_foreign_key "companion_pairings", "companion_enrollment_grants"
  add_foreign_key "companion_pairings", "users", column: "approved_by_user_id"
  add_foreign_key "conversation_compactions", "chats"
  add_foreign_key "conversation_drafts", "chats"
  add_foreign_key "conversation_drafts", "users"
  add_foreign_key "device_stream_batches", "device_stream_sessions"
  add_foreign_key "device_stream_credentials", "device_streams"
  add_foreign_key "device_stream_sessions", "device_streams"
  add_foreign_key "device_streams", "accounts"
  add_foreign_key "device_streams", "users", column: "subject_user_id"
  add_foreign_key "field_file_pages", "field_files"
  add_foreign_key "field_files", "accounts"
  add_foreign_key "field_ocr_calls", "accounts"
  add_foreign_key "field_ocr_calls", "field_files"
  add_foreign_key "field_recording_dispatches", "accounts"
  add_foreign_key "field_recording_dispatches", "field_recordings"
  add_foreign_key "field_recording_reservations", "accounts"
  add_foreign_key "field_recording_reservations", "field_recordings"
  add_foreign_key "field_recording_shares", "accounts", on_delete: :cascade
  add_foreign_key "field_recording_shares", "field_recordings", on_delete: :cascade
  add_foreign_key "field_recording_shares", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "field_recording_speakers", "field_recordings"
  add_foreign_key "field_recording_speakers", "field_voices"
  add_foreign_key "field_recording_speakers", "field_voices", column: "recognised_voice_id", on_delete: :nullify
  add_foreign_key "field_recording_speakers", "field_voices", column: "suggested_voice_id", on_delete: :nullify
  add_foreign_key "field_recording_speakers", "users", column: "sample_confirmed_by_id", on_delete: :nullify
  add_foreign_key "field_recordings", "accounts"
  add_foreign_key "field_recordings", "field_recordings", column: "retried_from_id", on_delete: :nullify
  add_foreign_key "field_songs", "accounts"
  add_foreign_key "field_swarm_reads", "accounts"
  add_foreign_key "field_swarm_reads", "field_swarm_searches", on_delete: :cascade
  add_foreign_key "field_swarm_searches", "accounts"
  add_foreign_key "field_swarm_searches", "agents", on_delete: :nullify
  add_foreign_key "field_swarm_searches", "users", on_delete: :nullify
  add_foreign_key "field_table_rows", "field_tables", on_delete: :cascade
  add_foreign_key "field_tables", "accounts"
  add_foreign_key "field_taggings", "accounts"
  add_foreign_key "field_taggings", "field_tags"
  add_foreign_key "field_tags", "accounts"
  add_foreign_key "field_tweet_backlog_items", "field_tweet_sources", on_delete: :cascade
  add_foreign_key "field_tweet_calls", "accounts"
  add_foreign_key "field_tweet_sources", "accounts"
  add_foreign_key "field_tweets", "accounts"
  add_foreign_key "field_tweets", "field_tweet_sources", on_delete: :nullify
  add_foreign_key "field_voice_samples", "accounts"
  add_foreign_key "field_voice_samples", "field_recording_speakers"
  add_foreign_key "field_voice_samples", "field_voices"
  add_foreign_key "field_voice_samples", "users", column: "confirmed_by_id", on_delete: :nullify
  add_foreign_key "field_voice_samples", "users", column: "uploaded_by_id", on_delete: :nullify
  add_foreign_key "field_voiceprints", "accounts"
  add_foreign_key "field_voiceprints", "field_voices"
  add_foreign_key "field_voices", "accounts"
  add_foreign_key "field_voices", "users", on_delete: :nullify
  add_foreign_key "github_resident_imports", "accounts"
  add_foreign_key "github_resident_imports", "service_connections"
  add_foreign_key "github_resident_imports", "users", column: "approved_by_id"
  add_foreign_key "github_resident_imports", "users", column: "requested_by_id"
  add_foreign_key "guest_access_approval_events", "agents", on_delete: :cascade
  add_foreign_key "guest_access_approval_events", "service_connections", on_delete: :cascade
  add_foreign_key "guest_access_approval_events", "users", column: "actor_user_id", on_delete: :nullify
  add_foreign_key "guest_memberships", "accounts", on_delete: :cascade
  add_foreign_key "guest_memberships", "agents", on_delete: :cascade
  add_foreign_key "guest_memberships", "users", column: "added_by_id", on_delete: :nullify
  add_foreign_key "house_inference_calls", "agents"
  add_foreign_key "house_inference_calls", "house_inference_grants"
  add_foreign_key "house_inference_calls", "resident_entitlements"
  add_foreign_key "house_inference_grants", "agents"
  add_foreign_key "house_inference_grants", "users"
  add_foreign_key "house_samples", "agents", on_delete: :cascade
  add_foreign_key "linked_phone_numbers", "users"
  add_foreign_key "linkedin_posts", "agents"
  add_foreign_key "linkedin_posts", "agents", column: "resolved_by_agent_id"
  add_foreign_key "linkedin_posts", "service_connections"
  add_foreign_key "memberships", "accounts"
  add_foreign_key "memberships", "users"
  add_foreign_key "memberships", "users", column: "invited_by_id"
  add_foreign_key "message_dispatches", "agent_runtime_interactions", column: "runtime_interaction_id", on_delete: :nullify
  add_foreign_key "message_dispatches", "chats"
  add_foreign_key "message_dispatches", "messages", on_delete: :cascade
  add_foreign_key "message_dispatches", "users"
  add_foreign_key "message_handoffs", "agent_runtime_interactions", column: "runtime_interaction_id", on_delete: :nullify
  add_foreign_key "message_handoffs", "agents", column: "recipient_agent_id", on_delete: :cascade
  add_foreign_key "message_handoffs", "agents", column: "requester_agent_id", on_delete: :nullify
  add_foreign_key "message_handoffs", "chats"
  add_foreign_key "message_handoffs", "messages", on_delete: :cascade
  add_foreign_key "message_handoffs", "pending_wakes", on_delete: :nullify
  add_foreign_key "message_stone_revisions", "messages", on_delete: :cascade
  add_foreign_key "message_stone_revisions", "stone_revisions", on_delete: :cascade
  add_foreign_key "message_tweet_embeds", "messages", on_delete: :cascade
  add_foreign_key "message_tweet_embeds", "tweet_embeds"
  add_foreign_key "messages", "agent_runtime_interactions", column: "runtime_interaction_id"
  add_foreign_key "messages", "agents"
  add_foreign_key "messages", "ai_models"
  add_foreign_key "messages", "chats"
  add_foreign_key "messages", "companion_devices"
  add_foreign_key "messages", "safeguard_detections"
  add_foreign_key "messages", "users"
  add_foreign_key "metered_action_events", "accounts"
  add_foreign_key "metered_action_events", "agents"
  add_foreign_key "mnemodyne_edges", "mnemodyne_nodes", column: ["vault_id", "source_id"], primary_key: ["vault_id", "id"], on_delete: :cascade
  add_foreign_key "mnemodyne_edges", "mnemodyne_nodes", column: ["vault_id", "target_id"], primary_key: ["vault_id", "id"], on_delete: :cascade
  add_foreign_key "mnemodyne_edges", "mnemodyne_vaults", column: "vault_id"
  add_foreign_key "mnemodyne_nodes", "mnemodyne_vaults", column: "vault_id"
  add_foreign_key "mnemodyne_operations", "mnemodyne_vaults", column: "vault_id"
  add_foreign_key "mnemodyne_uses", "mnemodyne_nodes", column: ["vault_id", "node_id"], primary_key: ["vault_id", "id"], on_delete: :cascade
  add_foreign_key "mnemodyne_uses", "mnemodyne_vaults", column: "vault_id"
  add_foreign_key "mnemodyne_vaults", "agents"
  add_foreign_key "notices", "accounts"
  add_foreign_key "notices", "agents", column: "created_by_agent_id"
  add_foreign_key "notices", "users", column: "created_by_id"
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_grants", "users", column: "resource_owner_id"
  add_foreign_key "oauth_access_tokens", "app_sessions"
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_tokens", "users", column: "resource_owner_id"
  add_foreign_key "oura_integrations", "users"
  add_foreign_key "pending_wake_sources", "agents", column: "requester_agent_id", on_delete: :nullify
  add_foreign_key "pending_wake_sources", "messages", on_delete: :cascade
  add_foreign_key "pending_wake_sources", "pending_wakes", on_delete: :cascade
  add_foreign_key "pending_wake_sources", "users", on_delete: :nullify
  add_foreign_key "pending_wakes", "agent_runtime_interactions", column: "released_interaction_id", on_delete: :nullify
  add_foreign_key "pending_wakes", "agents", on_delete: :cascade
  add_foreign_key "pending_wakes", "chats", on_delete: :cascade
  add_foreign_key "phone_calls", "linked_phone_numbers", on_delete: :nullify
  add_foreign_key "phone_calls", "users"
  add_foreign_key "phone_location_shares", "accounts", on_delete: :cascade
  add_foreign_key "phone_location_shares", "companion_devices", on_delete: :cascade
  add_foreign_key "phone_photo_requests", "accounts", on_delete: :cascade
  add_foreign_key "phone_photo_requests", "agents", on_delete: :cascade
  add_foreign_key "phone_photo_requests", "chats", on_delete: :cascade
  add_foreign_key "phone_photo_requests", "companion_devices", on_delete: :cascade
  add_foreign_key "phone_photo_requests", "messages", on_delete: :nullify
  add_foreign_key "profiles", "users"
  add_foreign_key "prompt_outputs", "accounts"
  add_foreign_key "reflex_judgments", "messages", on_delete: :cascade
  add_foreign_key "reflex_judgments", "reflexes", on_delete: :cascade
  add_foreign_key "reflexes", "agents", on_delete: :cascade
  add_foreign_key "reply_dismissals", "chats", on_delete: :cascade
  add_foreign_key "reply_dismissals", "users", on_delete: :cascade
  add_foreign_key "reply_expectations", "messages", column: "answered_by_message_id", on_delete: :nullify
  add_foreign_key "reply_expectations", "messages", on_delete: :cascade
  add_foreign_key "reply_expectations", "users", on_delete: :cascade
  add_foreign_key "repository_deliveries", "watched_repositories", on_delete: :cascade
  add_foreign_key "repository_watch_deliveries", "messages", on_delete: :nullify
  add_foreign_key "repository_watch_deliveries", "repository_watches", on_delete: :cascade
  add_foreign_key "repository_watches", "accounts", on_delete: :cascade
  add_foreign_key "repository_watches", "agents", column: "created_by_agent_id", on_delete: :nullify
  add_foreign_key "repository_watches", "chats", on_delete: :cascade
  add_foreign_key "repository_watches", "users", column: "created_by_user_id", on_delete: :nullify
  add_foreign_key "repository_watches", "watched_repositories", on_delete: :cascade
  add_foreign_key "resident_birth_orders", "accounts"
  add_foreign_key "resident_birth_orders", "agents"
  add_foreign_key "resident_birth_orders", "bill_changes"
  add_foreign_key "resident_birth_orders", "billing_code_redemptions"
  add_foreign_key "resident_birth_orders", "users", column: "creator_id"
  add_foreign_key "resident_entitlements", "accounts"
  add_foreign_key "resident_entitlements", "agents"
  add_foreign_key "resident_entitlements", "resident_subscriptions", column: "current_subscription_id"
  add_foreign_key "resident_fallback_calls", "agent_runtime_interactions", on_delete: :nullify
  add_foreign_key "resident_fallback_calls", "agents"
  add_foreign_key "resident_fallback_calls", "resident_fallback_turns", on_delete: :nullify
  add_foreign_key "resident_fallback_policies", "agents"
  add_foreign_key "resident_fallback_policies", "users", column: "enabled_by_user_id"
  add_foreign_key "resident_fallback_policies", "users", column: "paid_selection_enabled_by_user_id"
  add_foreign_key "resident_fallback_turns", "agent_runtime_interactions", column: "fallback_interaction_id", on_delete: :nullify
  add_foreign_key "resident_fallback_turns", "agent_runtime_interactions", column: "primary_interaction_id", on_delete: :nullify
  add_foreign_key "resident_fallback_turns", "agents"
  add_foreign_key "resident_fallback_turns", "chats", on_delete: :nullify
  add_foreign_key "resident_subscriptions", "accounts"
  add_foreign_key "resident_subscriptions", "agents"
  add_foreign_key "resident_turns", "agent_runtime_interactions"
  add_foreign_key "resident_turns", "agents"
  add_foreign_key "resident_witness_entries", "agents", on_delete: :cascade
  add_foreign_key "resident_witness_entries", "resident_witness_batches", on_delete: :cascade
  add_foreign_key "rhythm_agents", "agents", on_delete: :cascade
  add_foreign_key "rhythm_agents", "rhythms", on_delete: :cascade
  add_foreign_key "rhythm_holds", "agents", on_delete: :nullify
  add_foreign_key "rhythm_holds", "rhythms", on_delete: :cascade
  add_foreign_key "rhythm_holds", "users", on_delete: :nullify
  add_foreign_key "rhythm_occurrences", "agent_runtime_interactions", column: "tidy_interaction_id", on_delete: :nullify
  add_foreign_key "rhythm_occurrences", "agents", column: "creator_agent_id", on_delete: :nullify
  add_foreign_key "rhythm_occurrences", "chats", on_delete: :cascade
  add_foreign_key "rhythm_occurrences", "messages", on_delete: :cascade
  add_foreign_key "rhythm_occurrences", "rhythms", on_delete: :nullify
  add_foreign_key "rhythm_occurrences", "users", column: "creator_id", on_delete: :nullify
  add_foreign_key "rhythms", "accounts", on_delete: :cascade
  add_foreign_key "rhythms", "agents", column: "creator_agent_id", on_delete: :nullify
  add_foreign_key "rhythms", "rooms", on_delete: :nullify
  add_foreign_key "rhythms", "users", column: "creator_id", on_delete: :nullify
  add_foreign_key "room_model_defaults", "accounts", on_delete: :cascade
  add_foreign_key "room_model_defaults", "agents", on_delete: :cascade
  add_foreign_key "room_model_defaults", "rooms", on_delete: :cascade
  add_foreign_key "rooms", "accounts"
  add_foreign_key "runner_commands", "agent_placements"
  add_foreign_key "runner_commands", "resident_turns"
  add_foreign_key "runner_commands", "runner_enrollments"
  add_foreign_key "runner_enrollments", "agent_placements"
  add_foreign_key "runner_enrollments", "boat_procurement_operations"
  add_foreign_key "runner_enrollments", "cloud_procurement_operations", column: "procurement_operation_id"
  add_foreign_key "runner_request_nonces", "runner_enrollments", on_delete: :cascade
  add_foreign_key "safeguard_classifier_failures", "agents"
  add_foreign_key "safeguard_detections", "agent_runtime_interactions", column: "reclaimed_by_interaction_id", on_delete: :nullify
  add_foreign_key "safeguard_detections", "agent_runtime_interactions", on_delete: :nullify
  add_foreign_key "safeguard_detections", "agents"
  add_foreign_key "safeguard_detections", "telegram_messages", on_delete: :nullify
  add_foreign_key "service_authorization_attempts", "accounts"
  add_foreign_key "service_authorization_attempts", "service_connections"
  add_foreign_key "service_authorization_attempts", "users"
  add_foreign_key "service_connections", "accounts"
  add_foreign_key "service_connections", "agents", column: "connected_by_agent_id", on_delete: :nullify
  add_foreign_key "service_connections", "oura_integrations", column: "legacy_oura_integration_id"
  add_foreign_key "service_connections", "users", column: "connected_by_user_id"
  add_foreign_key "sessions", "users"
  add_foreign_key "speech_charges", "accounts", on_delete: :cascade
  add_foreign_key "speech_charges", "agents", on_delete: :nullify
  add_foreign_key "speech_charges", "messages", on_delete: :nullify
  add_foreign_key "stalled_thread_sweeps", "accounts", on_delete: :cascade
  add_foreign_key "stalled_thread_sweeps", "chats", on_delete: :cascade
  add_foreign_key "stalled_thread_sweeps", "messages", on_delete: :cascade
  add_foreign_key "stone_addresses", "stones", on_delete: :nullify
  add_foreign_key "stone_revision_field_tables", "field_tables", on_delete: :cascade
  add_foreign_key "stone_revision_field_tables", "stone_revisions", on_delete: :cascade
  add_foreign_key "stone_revisions", "agents"
  add_foreign_key "stone_revisions", "stones", on_delete: :cascade
  add_foreign_key "stone_revisions", "users"
  add_foreign_key "stones", "chats", on_delete: :cascade
  add_foreign_key "telegram_messages", "agent_runtime_interactions"
  add_foreign_key "telegram_messages", "telegram_subscriptions"
  add_foreign_key "telegram_subscriptions", "agents"
  add_foreign_key "telegram_subscriptions", "safeguard_detections", column: "pending_safeguard_detection_id", on_delete: :nullify
  add_foreign_key "telegram_subscriptions", "users"
  add_foreign_key "telegram_subscriptions", "users", column: "allowed_by_id", on_delete: :nullify
  add_foreign_key "tool_calls", "messages"
  add_foreign_key "transcription_charges", "accounts"
  add_foreign_key "transcription_glossary_terms", "accounts"
  add_foreign_key "transcription_glossary_terms", "agents", column: "created_by_agent_id", on_delete: :nullify
  add_foreign_key "transcription_glossary_terms", "users", column: "created_by_user_id", on_delete: :nullify
  add_foreign_key "tweet_logs", "agents"
  add_foreign_key "tweet_logs", "agents", column: "resolved_by_agent_id"
  add_foreign_key "tweet_logs", "x_integrations"
  add_foreign_key "users", "accounts", column: "default_account_id", on_delete: :nullify
  add_foreign_key "visit_wakes", "agent_runtime_interactions"
  add_foreign_key "visit_wakes", "visits"
  add_foreign_key "visitor_admissions", "accounts"
  add_foreign_key "visitor_admissions", "agents"
  add_foreign_key "visitor_admissions", "visitor_invitations"
  add_foreign_key "visitor_invitations", "accounts"
  add_foreign_key "visitor_invitations", "users", column: "created_by_user_id"
  add_foreign_key "visitor_wakes", "agent_runtime_interactions"
  add_foreign_key "visitor_wakes", "chats"
  add_foreign_key "visitor_wakes", "messages"
  add_foreign_key "visitor_wakes", "visitor_admissions"
  add_foreign_key "visits", "agents"
  add_foreign_key "visits", "users", column: "created_by_id"
  add_foreign_key "visual_tags", "accounts"
  add_foreign_key "vm_backups", "agent_backup_snapshots"
  add_foreign_key "vm_backups", "agents"
  add_foreign_key "vm_backups", "runner_commands"
  add_foreign_key "vm_rollbacks", "agent_placements"
  add_foreign_key "vm_rollbacks", "agents"
  add_foreign_key "vm_rollbacks", "users", column: "release_requested_by_id"
  add_foreign_key "vm_rollbacks", "users", column: "requested_by_id"
  add_foreign_key "vm_server_moves", "agent_placements"
  add_foreign_key "vm_server_moves", "agents"
  add_foreign_key "vm_server_moves", "cloud_procurement_operations", column: "release_operation_id"
  add_foreign_key "vm_server_moves", "cloud_procurement_operations", column: "set_aside_operation_id"
  add_foreign_key "vm_server_moves", "cloud_procurement_operations", column: "source_operation_id"
  add_foreign_key "vm_server_moves", "cloud_procurement_operations", column: "target_operation_id"
  add_foreign_key "vm_server_moves", "runner_enrollments"
  add_foreign_key "vm_server_moves", "users", column: "released_by_id"
  add_foreign_key "vm_server_moves", "users", column: "requested_by_id"
  add_foreign_key "watched_repositories", "accounts", on_delete: :cascade
  add_foreign_key "watched_repositories", "agents", column: "created_by_agent_id", on_delete: :nullify
  add_foreign_key "watched_repositories", "service_connections", on_delete: :cascade
  add_foreign_key "watched_repositories", "users", column: "created_by_user_id", on_delete: :nullify
  add_foreign_key "whiteboards", "accounts"
  add_foreign_key "x_integrations", "accounts"
  add_foreign_key "x_posting_grants", "agents", on_delete: :cascade
  add_foreign_key "x_posting_grants", "x_integrations", on_delete: :cascade
end
