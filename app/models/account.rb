class Account < ApplicationRecord

  include JsonAttributes
  include SyncAuthorizable
  include Broadcastable

  # Broadcasting configuration
  broadcasts_to :all # Admin collection
  skip_broadcasts_on_destroy :memberships, :agents, :chats, :whiteboards, :field_files, :field_songs, :field_tables

  # Enums
  enum :account_type, { personal: 0, team: 1 }

  AI_PROVIDERS = {
    openrouter: {
      env: "OPENROUTER_API_KEY",
      credentials: %i[ai openrouter api_token]
    },
    anthropic: {
      env: "ANTHROPIC_API_KEY",
      credentials: %i[ai claude api_token]
    },
    openai: {
      env: "OPENAI_API_KEY",
      credentials: %i[ai open_ai api_token]
    },
    gemini: {
      env: "GEMINI_API_KEY",
      credentials: %i[ai gemini api_token]
    },
    xai: {
      env: "XAI_API_KEY",
      credentials: %i[ai xai api_token]
    },
    zai: { env: "ZAI_API_KEY", credentials: %i[ai zai api_token] },
    moonshot: { env: "MOONSHOT_API_KEY", credentials: %i[ai moonshot api_token] },
    minimax: { env: "MINIMAX_API_KEY", credentials: %i[ai minimax api_token] }
  }.freeze
  # House-held tokens for services that aren't model providers. No account
  # column and no bring-your-own field: they reach a resident only through the
  # house fallback (use_system_ai_credentials), next to the model keys.
  HOUSE_SERVICE_TOKENS = {
    huggingface: { env: "HF_TOKEN", credentials: %i[huggingface token] }
  }.freeze
  AI_CREDENTIAL_ATTRIBUTES = [
    :use_system_ai_credentials,
    *AI_PROVIDERS.keys.map { |provider| "#{provider}_api_key".to_sym }
  ].freeze

  # Associations
  has_many :memberships, dependent: :destroy
  has_many :account_ownership_transfers, dependent: :destroy
  has_many :users, through: :memberships
  has_one :owner_membership, -> { where(role: "owner") },
          class_name: "Membership"
  has_one :owner, through: :owner_membership, source: :user
  has_many :chats, dependent: :destroy
  has_many :visual_tags, dependent: :destroy
  has_many :rooms, -> { ordered }, dependent: :destroy
  has_many :room_model_defaults, dependent: :delete_all
  # Where conversations residents start land unless they choose; nil is Main.
  belongs_to :resident_room, class_name: "Room", optional: true
  has_one :pin_tag, -> { pinned }, class_name: "VisualTag"
  # Residents hosted here. A visitor (runtime "visiting", VisitorAdmission)
  # carries this account's id so everything that reads agent.account stays
  # safe, but it is not one of the account's residents.
  has_many :agents, -> { where.not(runtime: "visiting") }, dependent: :destroy
  has_many :visiting_agents, -> { where(runtime: "visiting") }, class_name: "Agent", dependent: :destroy
  has_many :visitor_invitations, dependent: :delete_all
  has_many :visitor_admissions, dependent: :delete_all
  has_many :account_exports, dependent: :destroy
  has_many :account_imports, dependent: :destroy
  has_many :resident_birth_orders, dependent: :destroy
  has_many :billing_code_redemptions, dependent: :destroy
  has_many :account_subscriptions, dependent: :restrict_with_error
  has_many :account_plan_checkout_attempts, dependent: :delete_all
  has_many :github_resident_imports, dependent: :restrict_with_error
  # Residents hosted elsewhere and present here as guests. Removal callbacks
  # close seats; when the whole account goes, its rooms go with it.
  has_many :guest_memberships, dependent: :delete_all
  has_many :guest_agents, through: :guest_memberships, source: :agent
  has_many :notices, dependent: :destroy
  has_many :api_keys, dependent: :destroy
  has_many :metered_action_events, dependent: :destroy
  has_many :whiteboards, dependent: :destroy
  has_many :field_files, dependent: :destroy
  has_many :field_tables, dependent: :destroy
  has_many :field_tweets, dependent: :delete_all
  has_many :field_songs, dependent: :destroy
  has_one :field_tweet_source, -> { live }
  has_many :all_field_tweet_sources, class_name: "FieldTweetSource", dependent: :destroy
  has_many :field_tweet_calls, dependent: :delete_all
  has_many :field_swarm_searches, dependent: :delete_all
  has_many :field_recordings, dependent: :destroy
  has_many :field_recording_reservations, dependent: :destroy
  has_many :field_voices, dependent: :destroy
  has_many :field_voice_samples, dependent: :delete_all
  has_many :field_taggings, dependent: :delete_all
  has_many :field_tags, dependent: :destroy
  has_many :device_streams, dependent: :destroy
  has_many :service_connections, dependent: :destroy
  has_many :watched_repositories, dependent: :delete_all
  has_many :repository_watches, dependent: :delete_all
  has_many :service_authorization_attempts, dependent: :destroy
  has_many :transcription_glossary_terms, dependent: :delete_all
  has_many :account_practices, dependent: :delete_all
  has_one :x_integration

  # Validations (Rails-only, no SQL constraints!)
  validates :name, presence: true
  validates :account_type, presence: true
  validates :logo_colour, inclusion: { in: ->(_) { LOGO_COLOURS } }, allow_nil: true
  validate :resident_handoff_cap_in_range
  validate :stalled_thread_wake_cap_in_range
  validate :telegram_bot_wake_limit_in_range
  validate :plan_offer_allowed_by_plan, if: -> { plan_offer_enabled? && plan_offer_enabled_changed? }
  validate :resident_room_belongs_to_account
  validates :main_room_name, length: { maximum: 40 }, format: { without: /\0/, message: "must not contain NUL" }
  validates :main_room_description, length: { maximum: 280 }, format: { without: /\0/, message: "must not contain NUL" }
  validate :main_room_name_is_free
  validate :enforce_site_account_limit, on: :create
  validate :enforce_personal_account_limit, if: :personal?
  validate :can_invite_members, if: -> { memberships.any?(&:invitation?) }
  validates :granted_plan, inclusion: { in: Billing::AccountPlan::IDS }, allow_nil: true
  validates :chosen_plan, inclusion: { in: Billing::AccountPlan::IDS }, allow_nil: true

  # Callbacks
  # Blank or the default spelling stores nil, so "Main" stays the default.
  before_validation lambda {
    if main_room_name.is_a?(String)
      stripped = main_room_name.strip
      self.main_room_name = stripped == Room::MAIN ? nil : stripped.presence
    end
    self.main_room_description = main_room_description.strip.presence if main_room_description.is_a?(String)
  }
  before_validation :set_default_name, on: :create
  before_validation :generate_slug, on: :create
  # A new account has no references to convert. Existing accounts retain their
  # explicit profile until the locked conversion activation changes it.
  before_create { self.voice_embedding_profile = FieldVoiceprints::Profiles.configured }
  # Accounts created while the site's billing switch is on pay for each new
  # resident. Existing accounts are never changed by the switch.
  before_create { self.billing_required = true if Setting.instance.billing_enabled? }
  after_create :create_default_visual_tags
  after_save -> { FieldTweetStream.refresh!(id) }, if: :saved_change_to_field_tweets_house_key?
  before_destroy :mark_memberships_for_skip_check, prepend: true
  after_update_commit :disconnect_members_app_cable, if: -> { saved_change_to_disabled_at? && disabled? }
  after_update_commit :release_vm_servers, if: -> { saved_change_to_disabled_at? && disabled? }
  after_update_commit -> { users.ids.each { |id| ReplyExpectation.refresh_for(id) } }, if: :saved_change_to_disabled_at?
  after_save :refresh_directory_presentation, if: -> {
    (saved_changes.keys & %w[name account_type disabled_at recognise_voices auto_name_voices]).any?
  }
  # Both hosted agents and receiving joins disappear in dependent callbacks.
  before_destroy :snapshot_guest_directory, prepend: true
  after_destroy -> { GuestDirectory.refresh!(@guest_directory_account_ids) }
  after_save -> { GuestDiscovery.refresh_accounts!([ id ]) }, if: -> {
    (saved_changes.keys & %w[name disabled_at]).any?
  }
  before_destroy :snapshot_guest_discovery, prepend: true
  after_destroy -> { GuestDiscovery.refresh!(@guest_discovery_user_ids) }

  def snapshot_guest_discovery
    @guest_discovery_user_ids = GuestDiscovery.user_ids_for([ id ])
  end
  private :snapshot_guest_discovery

  def snapshot_guest_directory
    @guest_directory_account_ids = GuestDirectory.account_ids_for([ id ])
  end

  def refresh_directory_presentation
    if (saved_changes.keys & %w[name account_type disabled_at]).any?
      GuestDirectory.refresh!(GuestDirectory.account_ids_for([ id ]))
    end
    FieldVoiceActivity.refresh!([ id ]) if saved_change_to_recognise_voices? || saved_change_to_auto_name_voices?
  end
  private :snapshot_guest_directory, :refresh_directory_presentation

  ACCOUNT_LIMIT_MESSAGE = "This house has reached its account limit. New signups and accounts are temporarily closed."

  # Curated colours for the dot in the logo, so an account is recognisable at a glance.
  # Each name has a hand-tuned light and dark value in application.css ([data-account-colour]).
  # Null means the default coral, the colour the mark was drawn with.
  LOGO_COLOURS = %w[teal plum ochre sky moss indigo slate].freeze

  # How many times residents may wake each other in a room between messages
  # from a person (MessageHandoff). Stored in settings; 0 turns handoffs off.
  RESIDENT_HANDOFF_CAP_DEFAULT = 6
  RESIDENT_HANDOFF_CAP_RANGE = 0..50

  # How many times the stalled-thread check may wake a resident in a conversation
  # between messages from a person (StalledThreadWake). Stored in settings; 0 turns
  # stalled-thread wakes off for this account.
  STALLED_THREAD_WAKE_CAP_DEFAULT = 3
  STALLED_THREAD_WAKE_CAP_RANGE = 0..50

  # How many times in a row a resident in a Telegram group may answer other
  # bots before a message from a person (TelegramSubscription#bot_wake_streak).
  # Stored in settings; 0 means it never answers bots.
  TELEGRAM_BOT_WAKE_LIMIT_DEFAULT = 3
  TELEGRAM_BOT_WAKE_LIMIT_RANGE = 0..50

  # Scopes
  scope :personal, -> { where(account_type: :personal) }
  scope :team, -> { where(account_type: :team) }
  scope :enabled, -> { where(disabled_at: nil) }
  scope :disabled, -> { where.not(disabled_at: nil) }

  encrypts :github_pat
  encrypts :openrouter_api_key
  encrypts :anthropic_api_key
  encrypts :openai_api_key
  encrypts :gemini_api_key
  encrypts :xai_api_key
  encrypts :zai_api_key
  encrypts :moonshot_api_key
  encrypts :minimax_api_key
  # The account's own ElevenLabs key, used only for resident speech when the
  # account is on ElevenLabs (SpeechEngine). Deliberately not an AI_PROVIDERS
  # entry: it never reaches a resident's environment, and the house's own
  # ElevenLabs credential is never substituted for it.
  encrypts :eleven_labs_api_key
  normalizes :eleven_labs_api_key, with: ->(value) { value.to_s.strip.presence }

  SPEECH_ENGINES = %w[phonon elevenlabs].freeze
  validates :speech_engine, inclusion: { in: SPEECH_ENGINES }

  # Authorization scope for SyncChannel - Account is special, it IS the account
  def self.accessible_by(user)
    return none unless user
    return all if user.site_admin
    user.confirmed_accounts.enabled
  end

  json_attributes :personal?, :team?, :active?, :disabled, :is_site_admin, :name, :github_login,
                  :use_system_ai_credentials,
                  except: [ :github_pat, :eleven_labs_api_key, *AI_PROVIDERS.keys.map { |provider| "#{provider}_api_key" } ]

  # Business Logic Methods
  def add_user!(user, role: "member", skip_confirmation: false)
    membership = memberships.find_or_initialize_by(user: user)

    if membership.persisted?
      membership.resend_confirmation! unless membership.confirmed?
      membership
    else
      membership.role = role
      membership.skip_confirmation = skip_confirmation
      membership.save!
      membership
    end
  end

  # Business Logic for Invitations
  def invite_member(email:, role:, invited_by:, invited_by_resident: nil)
    memberships.build(
      user: User.find_or_invite(email),
      role: role,
      invited_by: invited_by,
      invited_by_resident: invited_by_resident
    )
  end

  # Builds and saves an invitation in one transaction, so a refused invitation
  # (wrong role, personal account, already a member) leaves no bare user row
  # behind. Returns the membership; check persisted? or read its errors.
  def send_invitation(email:, role:, invited_by:, invited_by_resident: nil)
    invitation = nil
    transaction do
      invitation = invite_member(email: email, role: role, invited_by: invited_by, invited_by_resident: invited_by_resident)
      raise ActiveRecord::Rollback unless invitation.save
    end
    invitation
  end

  # Residents who can take part in this account's conversations: those hosted
  # here and accepted guests. `agents` keeps meaning hosting ownership, for
  # runtime administration, billing and deletion.
  def conversation_agents
    Agent.where(account_id: id).or(Agent.where(id: guest_memberships.select(:agent_id)))
  end

  def last_owner?
    memberships.owners.confirmed.count == 1
  end

  def pending_ownership_transfer
    account_ownership_transfers.pending.order(created_at: :desc).first
  end

  def default_personal_name_for?(user)
    stored_name = read_attribute(:name).to_s
    return true if stored_name.blank?

    user&.email_address.present? && stored_name == "#{user.email_address}'s Account"
  end

  def members_count
    memberships.confirmed.count
  end

  def active?
    !disabled? && members_count > 0
  end

  def disabled?
    disabled_at.present?
  end

  # What this account calls Main, the place conversations without a room live.
  def main_room_label
    main_room_name.presence || Room::MAIN
  end

  # Main as a destination, shaped like Room#directory_json (id nil).
  def main_room_json
    { "id" => nil, "name" => main_room_label, "description" => main_room_description }
  end

  # Residents of this account that can run on more than one model in a
  # conversation: the ones a room can start on something else. A resident with
  # a stored room default stays listed after losing its alternatives, so the
  # stale default is shown and can be cleared rather than silently returning
  # if the model is listed again. Shared by the Rooms page and GET /api/v1/rooms.
  def model_residents_json
    with_defaults = room_model_defaults.distinct.pluck(:agent_id)
    agents.by_name.select do |agent|
      (agent.active? && agent.model_switching_available?) || with_defaults.include?(agent.id)
    end.map do |agent|
      { id: agent.to_param, name: agent.name, colour: agent.colour, default_label: agent.model_label,
        choices: agent.model_choices.map { |choice|
          choice.merge(usual_effort: agent.usual_effort_for(choice[:model_id]), effort_options: Chat.reasoning_effort_config(choice[:model_id]))
        } }
    end
  end

  # Main or this account's name for it, any case.
  def main_room_named?(name)
    name.to_s.strip.casecmp?(Room::MAIN) || name.to_s.strip.casecmp?(main_room_label)
  end

  def resident_handoff_cap
    value = (settings || {})["resident_handoff_cap"]
    value.is_a?(Integer) ? value : RESIDENT_HANDOFF_CAP_DEFAULT
  end

  def resident_handoff_cap=(value)
    self.settings = (settings || {}).merge("resident_handoff_cap" => Integer(value.to_s, exception: false) || value)
  end

  def stalled_thread_wake_cap
    value = (settings || {})["stalled_thread_wake_cap"]
    value.is_a?(Integer) ? value : STALLED_THREAD_WAKE_CAP_DEFAULT
  end

  def stalled_thread_wake_cap=(value)
    self.settings = (settings || {}).merge("stalled_thread_wake_cap" => Integer(value.to_s, exception: false) || value)
  end

  def telegram_bot_wake_limit
    value = (settings || {})["telegram_bot_wake_limit"]
    value.is_a?(Integer) ? value : TELEGRAM_BOT_WAKE_LIMIT_DEFAULT
  end

  def telegram_bot_wake_limit=(value)
    self.settings = (settings || {}).merge("telegram_bot_wake_limit" => Integer(value.to_s, exception: false) || value)
  end

  def disable!
    update!(disabled_at: Time.current) unless disabled?
  end

  def enable!
    update!(disabled_at: nil) if disabled?
  end

  def pending_invitations_count
    memberships.pending_invitations.count
  end

  # Association with proper includes for N+1 prevention
  def members_with_details
    memberships.includes(:user, :invited_by).order(:created_at)
  end

  def personal_account_for?(user)
    personal? && owner == user
  end

  def make_personal!
    return unless team? && memberships.count == 1

    membership = memberships.first
    transaction do
      membership.update!(role: :owner)
      update!(account_type: :personal, name: "#{membership.user.email_address}'s Account")
    end
  end

  def make_team!(name)
    return unless personal?
    update!(account_type: :team, name: name)
  end

  def can_be_personal?
    team? && memberships.count == 1
  end

  def name
    if personal? && default_personal_name? && owner&.full_name.present?
      "#{owner.full_name}'s Account"
    else
      super()
    end
  end

  def users_count
    memberships.count
  end

  def members_count
    memberships.confirmed.count
  end

  def ai_api_key(provider)
    provider = provider.to_sym
    AI_PROVIDERS.fetch(provider)
    configured_key = public_send("#{provider}_api_key").presence
    return configured_key if configured_key
    return unless use_system_ai_credentials?

    self.class.system_ai_api_key(provider)
  end

  def self.system_ai_api_key(provider)
    config = AI_PROVIDERS.fetch(provider.to_sym)
    key = Rails.application.credentials.dig(*config.fetch(:credentials)).presence ||
      ENV[config.fetch(:env)].presence
    key if key.present? && !key.start_with?("<")
  end

  def ai_provider_keys
    AI_PROVIDERS.filter_map do |provider, config|
      value = ai_api_key(provider)
      [ config.fetch(:env), value ] if value.present? && !value.start_with?("<")
    end.to_h.merge(house_service_tokens)
  end

  def house_service_tokens
    return {} unless use_system_ai_credentials?

    HOUSE_SERVICE_TOKENS.values.filter_map do |config|
      value = Rails.application.credentials.dig(*config.fetch(:credentials)).presence ||
        ENV[config.fetch(:env)].presence
      [ config.fetch(:env), value ] if value.present? && !value.start_with?("<")
    end.to_h
  end

  def ai_api_keys_configured
    AI_PROVIDERS.keys.index_with { |provider| public_send("#{provider}_api_key").present? }
  end

  def saved_ai_credentials_change?
    (saved_changes.keys.map(&:to_sym) & AI_CREDENTIAL_ATTRIBUTES).any?
  end

  # Write-only change to the account's own model provider keys, shared by the
  # web page and the API. `set` maps provider names to new keys; blank values
  # leave that key alone. Providers named in `clear` lose their key, even if
  # `set` also names them. Residents are refreshed when anything changed.
  def update_ai_api_keys!(set: {}, clear: [])
    set = set.to_h.transform_keys(&:to_s)
    clear = Array(clear).map(&:to_s)
    attributes = {}

    AI_PROVIDERS.each_key do |provider|
      attribute = "#{provider}_api_key"
      attributes[attribute] = set[provider.to_s] if set[provider.to_s].present?
      attributes[attribute] = nil if clear.include?(provider.to_s)
    end

    update!(attributes)
    AccountAgentCredentialsRefreshJob.perform_later(id) if saved_ai_credentials_change?
  end

  alias_method :active, :active?
  alias_method :disabled, :disabled?

  # Field recordings: how much audio the account may have transcribed in any
  # 30 days (FieldRecordingReservation::WINDOW). It is the plan's hours, or a
  # site admin's override for this account. Accounts with a site admin in them
  # aren't held to it (Daniel, 2026-10-09). Every reader goes through here, so
  # the reservation check, the vendor exposure ceiling and the gauge all see
  # the same number.
  UNLIMITED_RECORDING_MS = 100_000.hours.in_milliseconds

  def transcription_ms_limit
    return UNLIMITED_RECORDING_MS if recording_unlimited?

    transcription_ms_limit_override || plan.transcription_hours.hours.in_milliseconds
  end

  # Field swarm search: a site admin's per-account test switch (unmetered beyond
  # FieldSwarm's daily cap), or an account plan that includes it (Partners or
  # Colleagues), metered per calendar month by the plan.
  def field_swarm_allowed?
    field_swarm_enabled? || field_swarm_plan_searches.positive?
  end

  # nil when the admin switch is on: that path has only the daily cap.
  def field_swarm_monthly_limit
    field_swarm_enabled? ? nil : field_swarm_plan_searches
  end

  def field_swarm_plan_searches = plan.swarm_searches

  # What the account can do (Billing::AccountPlan): the highest of a site
  # admin's grant, a plan a billing code gives and a paid plan in force,
  # Companions otherwise.
  def plan(now = Time.current)
    Billing::AccountPlan.highest(given_plan, paid_plan_subscription(now)&.plan)
  end

  # The plan offer (Agent::PlanOffer, #864) comes with Colleagues. The account
  # switch is off by default; with it on, the owner switches it on per resident.
  def plan_offer_available?(now = Time.current)
    plan(now).id == "colleagues"
  end

  # The plan held with nothing to pay: a site admin's grant, or a live
  # billing-code redemption's, whichever is higher. Nil when neither.
  def given_plan
    codes = billing_code_redemptions.live.where("effect LIKE 'plan:%'").pluck(:effect).map { |effect| BillingCode.plan_of(effect) }
    [ Billing::AccountPlan.find(granted_plan), *codes ].compact.max
  end

  # Where the plan comes from: "subscription" when a paid plan in force is at
  # least the grant, "grant" when the grant is higher or the only one,
  # "default" for Companions with neither.
  def plan_source(now = Time.current)
    subscription = paid_plan_subscription(now)
    granted = given_plan
    if subscription && (granted.nil? || subscription.plan_record >= granted)
      "subscription"
    elsif granted
      "grant"
    else
      "default"
    end
  end

  # The live account subscription, in force or not (past_due past grace,
  # incomplete); nil when there is none.
  def live_plan_subscription = account_subscriptions.live.order(:id).last

  # For the Billing tab: the plan, where it comes from, and the live
  # subscription as Stripe has it.
  def account_plan_json(now = Time.current)
    # chosen: the plan a first bill will carry, while the account has none.
    # bill: whether the account already pays a bill (with or without a plan
    # line on it). includes_resident: false for an account holding an at-cost
    # code, which has no included resident.
    bill = Billing::Reconcile.applies?(self)
    { id: plan(now).id, source: plan_source(now), subscription: live_plan_subscription&.as_json,
      chosen: (plan_to_pay_for&.id unless bill), bill: bill, includes_resident: !at_cost_holder? }
  end

  # Why this account can't take another member, or nil when it can. Members
  # already in the account are never removed; this only stops new ones.
  # Guests in conversations are not members and are not counted.
  def member_limit_refusal(adding: nil)
    return nil if plan.several_members?

    excluded_ids = [ adding&.id, adding&.replacing_membership_id ].compact
    return nil unless memberships.where.not(id: excluded_ids).exists?

    MEMBER_LIMIT_MESSAGE
  end

  MEMBER_LIMIT_MESSAGE = "An account on the Companions plan is for one person. Move it to the Partners plan " \
                         "to invite someone.".freeze

  # The rates this account may buy plans at: standard always, plus any rate a
  # live billing-code redemption grants (jBVrDj, 2026-10-28; the proposal is in
  # git history at 67cf0adc, it never reached master).
  # The redemption is the grant; there is no flag here.
  def eligible_rates
    held = billing_code_redemptions.live.distinct.pluck(:effect).map { |effect| effect.split(":").first }
    [ "standard" ] | (held & Billing::Tier::RATES)
  end

  def eligible_for?(offer) = offer.catalogue? || grant_for(offer).present?

  # An at-cost code gives an at-cost residence and no free one (Daniel,
  # jaMWBj YkMbQn 2026-11-13): such an account has no included resident.
  def at_cost_holder?
    billing_code_redemptions.live.pluck(:effect).any? { |effect| effect.split(":").first == "at_cost" }
  end

  # The plan a first bill carries: the one chosen for it, Companions
  # otherwise; nil when a grant or code already gives at least that plan
  # (a free account pays no plan line).
  def plan_to_pay_for
    wanted = Billing::AccountPlan.find(chosen_plan) || Billing::AccountPlan.default
    given = given_plan
    given && given >= wanted ? nil : wanted
  end

  # The live redemption that lets the account buy an offer: one for its rate
  # at every size, or at this size. Named on the purchases it authorises, so
  # a grant withdrawn afterwards is not read as abuse.
  def grant_for(offer)
    return nil if offer.catalogue?

    billing_code_redemptions.live.where(effect: BillingCode.effects_for(offer)).order(:id).first
  end

  # What this account can buy now: every purchasable offer at a rate it holds.
  # At cost, the one rate a new resident would be sold at (Tier.sold_rate).
  # What this account can buy: for a resident yet to be born with no agent,
  # at the birth machine's at-cost rate; for an existing resident, at the
  # rate of the machine it runs on, the same one checkout sells (Mira, #1028).
  def purchasable_offers(agent = nil)
    at_cost = Billing::Tier.at_cost_rate_for(agent)
    Billing::Tier.all.flat_map(&:offers).select do |offer|
      offer.sold? && (!offer.at_cost? || offer.rate == at_cost) && offer.purchasable? && eligible_for?(offer)
    end
  end

  def recording_unlimited? = includes_site_admin?

  # A site admin's own account, or any account a site admin is a confirmed
  # member of. Such accounts may use house-paid credentials (unlimited
  # recording, the house X app).
  def includes_site_admin?
    return true if is_site_admin?

    memberships.confirmed.includes(:user).any? { |membership| membership.user&.site_admin }
  end

  # Authorization methods - following DHH's "fat models, skinny controllers" principle
  def manageable_by?(user)
    return false unless user
    return true if user.site_admin
    # Confirmed account members are treated as trusted collaborators.
    memberships.confirmed.exists?(user: user)
  end

  def ai_credentials_manageable_by?(user)
    return false unless user
    return true if user.site_admin

    memberships.confirmed.admins.exists?(user: user)
  end

  def service_credentials_manageable_by?(user)
    return false unless user
    return true if user.site_admin

    memberships.confirmed.admins.exists?(user: user)
  end

  # Owners and admins may change roles (Membership#role_change_refusal_for
  # says which) and invite someone as admin. So may a resident admin of this
  # account (Agent#account_admin_of?), acting with its own key.
  def role_manageable_by?(user)
    return false unless user
    return user.account_admin_of?(self) if user.is_a?(Agent)
    return true if user.site_admin

    memberships.confirmed.admins.exists?(user: user)
  end

  def owned_by?(user)
    return false unless user
    return false if user.is_a?(Agent)
    return true if user.site_admin
    memberships.confirmed.owners.exists?(user: user)
  end

  def accessible_by?(user)
    return false unless user
    return true if user.site_admin
    memberships.confirmed.exists?(user: user)
  end

  # Custom error for authorization failures
  class NotAuthorized < StandardError; end

  private

  def create_default_visual_tags
    VisualTag::DEFAULTS.each do |label, icon, colour|
      visual_tags.create!(label: label, icon: icon, colour: colour)
    end
    visual_tags.create!(**VisualTag::PIN, pinned: true)
  end

  # A disabled account leaves its members' confirmed accounts, so their
  # native-app cable connections are dropped (issue #94 B, step 6).
  def disconnect_members_app_cable
    User.where(id: memberships.select(:user_id)).find_each { |user| AppSession.disconnect_cable_for(user) }
  end

  # A disabled account keeps no servers: Hetzner bills a stopped server, so
  # each of its residents' VM placements is handed to VmCleanupJob, which
  # deletes the server and retires the placement. Enabling the account again
  # does not bring a server back; the resident's backups stay.
  #
  # A resident a rollback brought back to the house (#426) has a local
  # placement, but its old server is kept until the rollback releases it;
  # the release is asked for here, and still waits for the rollback's
  # recovery before deleting anything.
  #
  # A resident that was moved between servers has one more: the server the
  # move left behind, which has no placement, and the move's snapshot.
  def release_vm_servers
    AgentPlacement.where(agent_id: agents.select(:id), backend: "hetzner_cloud")
      .where.not(state: %w[retired staged]).find_each do |placement|
      placement.request_cleanup!("account_disabled")
      VmCleanupJob.perform_later(placement.id)
    end
    VmRollback.where(agent_id: agents.select(:id), phase: %w[restoring committed recovered], release_requested_at: nil)
      .find_each { |rollback| Agents::VmMigration::RollbackRelease.request_for_disabled_account!(rollback) }
    # A move between servers (eRyZBY) sets a server aside with no placement,
    # and keeps a snapshot: both are released too. A move still under way is
    # picked up by VmBirthSweepJob once it settles.
    VmServerMove.where(agent_id: agents.select(:id), phase: VmServerMove::SETTLED_PHASES)
      .find_each { |move| Agents::ServerMove.new.release_for_disabled_account!(move) }
  end

  # Save validations and insertion share a transaction. Hold the settings row
  # lock until commit so concurrent signups cannot both take the last place.
  def enforce_site_account_limit
    setting = Setting.instance
    setting.with_lock do
      errors.add(:base, ACCOUNT_LIMIT_MESSAGE) unless setting.account_creation_allowed?
    end
  end

  def enforce_personal_account_limit
    if personal? && memberships.count > 1
      errors.add(:base, "Personal accounts can only have one user")
    end
  end

  def can_invite_members
    return errors.add(:base, "Personal accounts cannot invite members") if personal?

    new_members = memberships.select(&:new_record?)
    return if new_members.empty? || plan.several_members?
    # One person: the first membership of a new account is the owner's.
    return if new_members.one? && !memberships.exists?

    errors.add(:base, MEMBER_LIMIT_MESSAGE)
  end

  # Paid and in force (see AccountSubscription#in_force?).
  def paid_plan_subscription(now)
    account_subscriptions.live.order(:id).to_a.reverse.find { |subscription| subscription.in_force?(now) }
  end

  def default_personal_name?
    stored_name = read_attribute(:name).to_s
    return true if stored_name.blank?
    return true if owner&.email_address.present? && stored_name == "#{owner.email_address}'s Account"

    stored_name.end_with?("'s Account")
  end

  def set_default_name
    self.name ||= "Account #{SecureRandom.hex(4)}"
  end

  def generate_slug
    self.slug ||= name.parameterize if name.present?

    # Ensure uniqueness
    if Account.exists?(slug: slug)
      self.slug = "#{slug}-#{SecureRandom.hex(4)}"
    end
  end

  def mark_memberships_for_skip_check
    memberships.each { |m| m.skip_owner_check = true }
  end

  def resident_handoff_cap_in_range
    value = (settings || {})["resident_handoff_cap"]
    return if value.nil? || (value.is_a?(Integer) && RESIDENT_HANDOFF_CAP_RANGE.cover?(value))

    errors.add(:resident_handoff_cap, "must be a whole number from #{RESIDENT_HANDOFF_CAP_RANGE.min} to #{RESIDENT_HANDOFF_CAP_RANGE.max}")
  end

  def stalled_thread_wake_cap_in_range
    value = (settings || {})["stalled_thread_wake_cap"]
    return if value.nil? || (value.is_a?(Integer) && STALLED_THREAD_WAKE_CAP_RANGE.cover?(value))

    errors.add(:stalled_thread_wake_cap, "must be a whole number from #{STALLED_THREAD_WAKE_CAP_RANGE.min} to #{STALLED_THREAD_WAKE_CAP_RANGE.max}")
  end

  def telegram_bot_wake_limit_in_range
    value = (settings || {})["telegram_bot_wake_limit"]
    return if value.nil? || (value.is_a?(Integer) && TELEGRAM_BOT_WAKE_LIMIT_RANGE.cover?(value))

    errors.add(:telegram_bot_wake_limit, "must be a whole number from #{TELEGRAM_BOT_WAKE_LIMIT_RANGE.min} to #{TELEGRAM_BOT_WAKE_LIMIT_RANGE.max}")
  end

  def main_room_name_is_free
    return if main_room_name.blank?

    errors.add(:main_room_name, "is already a room") if rooms.where("lower(name) = ?", main_room_name.downcase).exists?
  end

  def resident_room_belongs_to_account
    errors.add(:resident_room, "must belong to this account") if resident_room && resident_room.account_id != id
    errors.add(:resident_room, "#{resident_room.name} is archived") if resident_room&.archived? && will_save_change_to_resident_room_id?
  end

  def plan_offer_allowed_by_plan
    errors.add(:plan_offer_enabled, "Plans for long tasks come with the Colleagues plan") unless plan_offer_available?
  end

end
