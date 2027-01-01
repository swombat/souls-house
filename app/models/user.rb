class User < ApplicationRecord

  include Authenticatable
  include JsonAttributes
  include SyncAuthorizable
  include Broadcastable

  # Profile delegation
  has_one :profile, dependent: :destroy
  accepts_nested_attributes_for :profile, update_only: false
  delegate :avatar, :avatar_url, :timezone,
           :first_name, :last_name, :chat_colour, :theme_hue, to: :profile, allow_nil: true

  # Account associations through memberships
  has_many :account_exports, dependent: :destroy
  has_many :account_imports, dependent: :destroy
  has_many :memberships, dependent: :destroy
  has_many :confirmed_memberships, -> { confirmed }, class_name: "Membership"
  has_many :accounts, through: :memberships
  has_many :confirmed_accounts, -> { enabled }, through: :confirmed_memberships, source: :account
  has_one :personal_membership, -> { joins(:account).where(accounts: { account_type: 0 }) },
          class_name: "Membership"
  has_one :personal_account, through: :personal_membership, source: :account

  has_one :house_inference_grant, dependent: :restrict_with_error

  # API keys for external access
  has_many :api_keys, dependent: :destroy
  # The account a signed-in user lands in when no account is in the URL.
  # Nil means "the first confirmed membership", the behaviour before the setting.
  belongs_to :chosen_default_account, class_name: "Account", foreign_key: :default_account_id, optional: true
  has_many :requested_github_resident_imports, class_name: "GithubResidentImport",
    foreign_key: :requested_by_id, dependent: :restrict_with_error
  has_many :approved_github_resident_imports, class_name: "GithubResidentImport",
    foreign_key: :approved_by_id, dependent: :nullify
  has_many :conversation_drafts, dependent: :destroy
  has_many :device_streams, foreign_key: :subject_user_id, dependent: :destroy
  has_many :phone_calls, dependent: :nullify
  has_many :linked_phone_numbers, dependent: :destroy

  # Integrations
  has_one :oura_integration, dependent: :destroy
  has_many :connected_service_connections,
           class_name: "ServiceConnection",
           foreign_key: :connected_by_user_id,
           dependent: :restrict_with_error
  has_many :service_authorization_attempts, dependent: :destroy

  # Broadcasting configuration - automatically broadcasts to all associated accounts
  broadcasts_to :accounts

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  validates :email_address, presence: true,
    uniqueness: { case_sensitive: false },
    format: { with: URI::MailTo::EMAIL_REGEXP }
  validate :default_account_must_be_confirmed, if: -> { default_account_id_changed? || @default_account_key_unreadable }

  attr_accessor :skip_initial_personal_account

  after_create :ensure_membership_exists, unless: :skip_initial_personal_account
  after_create :create_profile
  after_update :refresh_connection_owner_name, if: :saved_change_to_email_address?
  after_update :refresh_directory_labels, if: :saved_change_to_email_address?
  before_destroy :snapshot_voice_roster_accounts, prepend: true
  after_destroy -> { FieldVoiceActivity.refresh!(@voice_roster_account_ids) }

  def refresh_directory_labels
    GuestDirectory.refresh_personal_labels!([ id ])
    FieldVoiceActivity.refresh_for_users!([ id ])
  end

  def snapshot_voice_roster_accounts
    @voice_roster_account_ids = FieldVoiceActivity.account_ids_for_users([ id ])
  end
  private :refresh_directory_labels, :snapshot_voice_roster_accounts

  def refresh_connection_owner_name
    owner_id = id
    ActiveRecord.after_all_transactions_commit do
      IntegrationStatus.refresh!(ServiceConnection.where(connected_by_user_id: owner_id).distinct.pluck(:account_id))
    end
  end
  private :refresh_connection_owner_name

  json_attributes :first_name, :last_name, :timezone, :full_name, :site_admin, :avatar_url, :initials, :preferences, :chat_colour, :theme_hue, except: [ :password_digest, :password_reset_token, :password_reset_sent_at, :default_account_id ]

  # Shown wherever a person who deleted their account (UserDeletion) wrote
  # something; their name went with the rest of their profile.
  DELETED_NAME = "Deleted person".freeze

  scope :not_deleted, -> { where(deleted_at: nil) }

  def deleted?
    deleted_at.present?
  end

  def full_name
    return DELETED_NAME if deleted?

    profile&.full_name
  end

  # The same people User#site_admin answers true for: the flag on the user,
  # or a confirmed membership of an enabled site-admin account.
  def self.site_admins
    by_account = Membership.confirmed.joins(:account).merge(Account.enabled).where(accounts: { is_site_admin: true }).select(:user_id)
    not_deleted.where(is_site_admin: true).or(not_deleted.where(id: by_account)).to_a
  end

  # A person's email stays verified even if they later leave their last account.
  def confirmed?
    email_confirmed_at.present? || memberships.confirmed.any?
  end

  # Business Logic Methods (not in a service!)
  def self.register!(email)
    transaction do
      user = find_or_initialize_by(email_address: email)
      was_new_user = !user.persisted?

      if user.persisted?
        user.resend_setup_link! unless user.set_up?
      else
        # New user - validate email first, then create
        user.valid?
        if user.errors[:email_address].any?
          raise ActiveRecord::RecordInvalid.new(user)
        end

        user.save!(validate: false) # Skip password validation
        # The after_create callback will have created a Membership with confirmation
      end

      # Add a method to track if this was a new user
      user.define_singleton_method(:was_new_record?) { was_new_user }
      user
    end
  end

  # Confirmed and able to log in. Between the two, a person has confirmed their
  # email but not chosen a password, and still needs a link (#1583).
  def set_up?
    confirmed? && password_digest?
  end

  def resend_setup_link!
    if (confirmed = memberships.confirmed.order(:id).last)
      confirmed.resend_confirmation!
    elsif (invitation = memberships.pending_invitations.order(:id).last)
      invitation.resend_invitation!
    else
      find_or_create_membership!.resend_confirmation!
    end
  end

  def find_or_create_membership!
    # For existing users, ensure they have an account
    return personal_membership if personal_membership&.persisted?

    # Create personal account if missing
    account = Account.create!(
      name: "#{email_address}'s Account",
      account_type: :personal
    )

    # Create unconfirmed Membership
    memberships.create!(
      account: account,
      role: "owner"
    )
  end

  # The account someone lands in when a request names none: their chosen
  # default while it is still usable, otherwise their oldest confirmed
  # membership of an enabled account (the same list as the account switcher).
  # A disabled account is never the landing account.
  def default_account
    chosen = confirmed_accounts.find_by(id: default_account_id) if default_account_id
    chosen || confirmed_memberships.joins(:account).merge(Account.enabled).includes(:account).order(:created_at, :id).first&.account
  end

  # Obfuscated id of the chosen default account, for the user's own settings
  # page only. Deliberately not in json_attributes: User JSON is nested into
  # membership lists that other members of an account can read.
  def default_account_key
    chosen_default_account&.to_param
  end

  def default_account_key=(key)
    @default_account_key_unreadable = false
    return self.default_account_id = nil if key.blank?

    decoded = begin
      Account.decode_id(key.to_s)
    rescue Hashids::InputError
      nil
    end
    @default_account_key_unreadable = decoded.nil?
    self.default_account_id = decoded if decoded
  end

  # For finding or creating invited users
  def self.find_or_invite(email_address)
    user = find_by(email_address: email_address)
    return user if user

    # Create user without validation (no password required for invitations)
    user = new(email_address: email_address)
    user.skip_initial_personal_account = true
    user.save!(validate: false)
    user
  end

  def oura_health_context
    oura_integration&.health_context
  end

  def oura_health_context_labeled
    oura_integration&.health_context_for(display_name)
  end

  def display_name
    full_name.presence || email_address
  end

  def site_admin
    return true if is_site_admin

    confirmed_accounts.where(is_site_admin: true).exists?
  end

  # Alias for site_admin method to match common Rails pattern
  alias_method :is_site_admin?, :site_admin

  # Handle delegation edge cases where profile might not exist yet
  def theme
    profile&.theme || "system"
  end

  def initials
    profile&.initials || "?"
  end

  def preferences
    profile&.preferences || {}
  end

  # Settings a person changes about themselves (web settings page and
  # /api/v1/me). The attributes that live on Profile rather than User.
  PROFILE_SETTINGS = %i[first_name last_name timezone avatar theme chat_colour theme_hue].freeze

  # Splits permitted settings params into [user attributes, profile
  # attributes]. Accepts profile attributes sent directly, the legacy
  # preferences: { theme: } form and nested profile_attributes.
  def self.split_settings_params(permitted)
    all_params = permitted.dup

    # Extract profile attributes directly sent
    profile_params = all_params.extract!(*PROFILE_SETTINGS)

    # Handle preferences format (legacy)
    if all_params[:preferences].present?
      preferences = all_params.delete(:preferences)
      profile_params[:theme] = preferences[:theme] if preferences[:theme].present?
    end

    # Also handle nested profile_attributes format
    if all_params[:profile_attributes].present?
      profile_params.merge!(all_params.delete(:profile_attributes))
    end

    [ all_params, profile_params ]
  end

  # Updates the user, then the profile. Profile errors are copied onto the
  # user so callers report one error list. Returns true or false.
  def update_settings(user_attributes, profile_attributes)
    saved = false

    # A plain `return` inside a transaction block commits it (Rails 7.1+), so a
    # profile failure must raise Rollback, or the user half would be saved.
    # requires_new keeps the Rollback effective if a caller is already in a transaction.
    User.transaction(requires_new: true) do
      raise ActiveRecord::Rollback unless update(user_attributes)

      if profile_attributes.present? && !profile.update(profile_attributes)
        # Add profile errors to user errors
        profile.errors.each do |error|
          errors.add(error.attribute, error.message)
        end
        raise ActiveRecord::Rollback
      end

      saved = true
    end

    saved
  end

  # The audit action for a successful update_settings, read from what it saved.
  def settings_audit_action(avatar_updated:)
    profile_changes = profile&.saved_changes || {}
    return :change_theme if profile_changes.key?("theme")
    return :update_timezone if profile_changes.key?("timezone")
    return :set_avatar if avatar_updated
    :update_profile
  end

  private

  def default_account_must_be_confirmed
    return errors.add(:default_account, "is not an account you belong to") if @default_account_key_unreadable
    return if default_account_id.nil?
    return if confirmed_accounts.exists?(id: default_account_id)

    errors.add(:default_account, "is not an account you belong to")
  end

  def create_profile
    # Create a profile for the user with default theme
    build_profile(theme: "system").save!
  end

  def ensure_membership_exists
    # Ensure any User created gets a Membership
    return if memberships.exists?

    account = Account.create!(
      name: "#{email_address}'s Account",
      account_type: :personal
    )

    # Create unconfirmed Membership (will send confirmation email)
    memberships.create!(
      account: account,
      role: "owner"
    )
  end

end
