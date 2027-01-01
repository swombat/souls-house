# app/models/membership.rb

# IMPORTANT: Why Membership contains "complex" business logic
#
# This model intentionally combines membership, invitation, and confirmation logic
# in a single place rather than splitting into separate Membership, Invitation,
# and Confirmation models. This is a deliberate design choice that actually
# REDUCES complexity by:
#
# 1. **Single Source of Truth**: One record tracks a user's entire relationship
#    with an account from invitation through active membership. No need to
#    coordinate state across multiple models or worry about orphaned records.
#
# 2. **Natural State Machine**: A user's journey from invited → confirmed → active
#    member is a single state progression on one record. Splitting this would
#    require complex coordination between models and increase the chance of
#    inconsistent states.
#
# 3. **Simpler Queries**: Finding all pending invitations, active members, or
#    checking permissions requires querying just one table instead of joining
#    across multiple tables.
#
# 4. **Follows Rails Patterns**: This is exactly what ActiveRecord polymorphic
#    associations and STI were designed to avoid - unnecessary model proliferation.
#    The complexity here is domain complexity, not accidental complexity.
#
# Example of what the alternative would look like:
#   - Invitation model (tracks invite status, token, expiry)
#   - Membership model (tracks active memberships and roles)
#   - Confirmation model (tracks email confirmation state)
#   - Complex service objects to coordinate transitions between these models
#   - Risk of orphaned invitations when memberships are created
#   - Duplicate role tracking across Invitation and Membership
#
# The current approach keeps related concerns together, making the code easier
# to understand and maintain, even if the single model appears "complex" at
# first glance. This is cohesion, not coupling.

class Membership < ApplicationRecord

  include Confirmable,
          JsonAttributes,
          SyncAuthorizable,
          Broadcastable

  # Constants
  ROLES = %w[owner admin member].freeze

  # Attributes
  attr_accessor :skip_confirmation

  # Associations
  belongs_to :account
  belongs_to :user
  belongs_to :invited_by, class_name: "User", optional: true

  # Broadcasting configuration - when Membership changes, broadcast to parent account
  broadcasts_to :account

  # Track if we're being destroyed by parent
  attr_accessor :skip_owner_check
  # Who is changing this member's role (change_role_by!). The model refuses a
  # role change the actor may not make, whichever path saved it.
  attr_accessor :role_changed_by
  # The role as change_role_by! found it under the lock, for the audit row.
  attr_reader :role_before_change
  # A resident admin sending an invitation with its own key. The invitation
  # is recorded as from the key's person, but the resident's authority is the
  # one checked: it may invite members and admins, never owners.
  attr_accessor :invited_by_resident
  # Scoped internal replacement pointer used only inside AccountOwnershipTransfer#accept!
  # under account.with_lock so 1-seat accounts can atomically swap owners.
  attr_accessor :replacing_membership_id

  # Validations (Rails-only!)
  validates :role, inclusion: { in: ROLES }
  validates :user_id, uniqueness: {
    scope: :account_id,
    message: "is already a member of this account"
  }
  validate :enforce_personal_account_rules
  validate :inviter_may_grant_owner, on: :create
  validate :inviter_may_grant_admin, on: :create
  validate :role_change_permitted, on: :update, if: :will_save_change_to_role?
  validate :keeps_a_confirmed_owner, on: :update, if: :will_save_change_to_role?
  validate :account_plan_allows_another_member, on: :create
  before_destroy :ensure_removable

  # Callbacks with proper naming
  before_create :set_invitation_details
  before_create :auto_confirm_if_skip_confirmation
  after_create_commit :send_invitation_email, if: :invitation?
  after_create_commit :send_confirmation_email, unless: -> { skip_confirmation || invitation? }
  after_update_commit :track_invitation_acceptance, if: :became_confirmed?
  after_save :record_user_email_confirmed, if: -> { confirmed_at.present? }
  after_commit :disconnect_cable_connections, if: :lost_app_authority?
  after_commit -> { ReplyExpectation.refresh_for(user_id) }
  after_destroy :cleanup_departing_member_access, unless: -> {
    destroyed_by_association&.active_record == Account ||
      destroyed_by_association&.active_record == User
  }
  after_save :refresh_integration_permissions, if: -> {
    (saved_changes.keys & %w[id account_id user_id role confirmed_at]).any?
  }
  after_destroy :refresh_integration_permissions
  after_save :refresh_directory_presentation, if: -> {
    (saved_changes.keys & %w[id account_id user_id role confirmed_at]).any?
  }
  # Account destruction owns the complete pre-deletion snapshot.
  after_destroy :refresh_directory_presentation, unless: -> { destroyed_by_association&.active_record == Account }
  after_save :refresh_guest_discovery, if: -> {
    (saved_changes.keys & %w[id account_id user_id confirmed_at]).any? &&
      (confirmed? || confirmed_at_before_last_save.present?)
  }
  # Account owns the pre-deletion member snapshot. User deletion only removes
  # that user's candidate authority; refresh! skips the now-deleted recipient.
  after_destroy :refresh_guest_discovery, if: -> {
    confirmed? && destroyed_by_association&.active_record != Account
  }

  def refresh_guest_discovery
    user_ids = []
    user_ids << user_id if confirmed?
    user_ids << user_id_before_last_save if !destroyed? && confirmed_at_before_last_save.present?
    GuestDiscovery.refresh!(user_ids)
  end
  private :refresh_guest_discovery

  def refresh_directory_presentation
    account_ids = [ account_id, account_id_before_last_save ].compact.uniq
    # Ownership changes affect removal controls here, and derived personal
    # account labels on the opposite side of existing guest relationships.
    personal_ids = Account.personal.where(id: account_ids).ids
    GuestDirectory.refresh!(account_ids + GuestDirectory.account_ids_for(personal_ids))
    # User destruction owns its pre-deletion snapshot, including voice links
    # that the database nullifies without model callbacks.
    FieldVoiceActivity.refresh!(account_ids) unless destroyed_by_association&.active_record == User
  end
  private :refresh_directory_presentation

  def refresh_integration_permissions
    account_ids = [ account_id, account_id_before_last_save ].compact.uniq
    ProviderPresentation.refresh!(account_ids)
    ActiveRecord.after_all_transactions_commit do
      IntegrationStatus.refresh!(account_ids)
    end
  end
  private :refresh_integration_permissions

  # Scopes
  scope :owners, -> { where(role: "owner") }
  scope :admins, -> { where(role: [ "owner", "admin" ]) }
  scope :members, -> { where(role: "member") }
  scope :pending_invitations, -> { where(confirmed_at: nil).where.not(invited_by_id: nil) }
  scope :accepted_invitations, -> { where.not(confirmed_at: nil).where.not(invited_by_id: nil) }

  # Default Json Serialization
  json_attributes :display_name, :status, :invitation?, :invitation_pending?, :email_address, :full_name, :confirmed?,
                  include: {
                    user: { only: [ :id, :email_address ], methods: [ :full_name ] },
                    invited_by: { only: [ :id ], methods: [ :full_name ] }
                  } do |json, options|
    if options && options[:current_user]
      viewer = options[:current_user]
      json[:can_remove] = removable_by?(viewer)
      json[:can_leave] = leavable_by?(viewer)
      json[:leave_refusal] = leave_refusal_for(viewer) if user_id == viewer.id
      json[:role_options] = role_options_for(viewer)
    end
  end

  def self.confirm_by_token!(token)
    raise ActiveSupport::MessageVerifier::InvalidSignature if token.nil?

    membership = find_by_token_for(:email_confirmation, token)
    raise ActiveSupport::MessageVerifier::InvalidSignature unless membership

    membership.confirm!
    membership
  end

  # Accepting takes the account's lock, the same one UserDeletion holds while
  # it decides whether anyone remains, so an acceptance can't slip between
  # that decision and the account being orphaned. An invitation the deletion
  # dropped is gone when the lock is granted.
  def confirm!
    return true if confirmed?

    Membership.transaction do
      account.lock!
      reload
      return true if confirmed?

      super
    end
  end

  # The link works until there is a password, not only until the first visit: a
  # mail scanner may open it before its owner does, and someone may close the
  # tab before choosing one (#1583). It still expires after 24 hours.
  def confirmation_link_open?
    super || !user.password_digest?
  end

  # Instance Methods
  def owner?
    role == "owner"
  end

  def admin?
    role.in?([ "owner", "admin" ])
  end

  def can_manage?
    owner? || admin?
  end

  # Business Logic Methods
  def invitation?
    invited_by_id.present?
  end

  def invitation_pending?
    invitation? && !confirmed?
  end

  def invitation_accepted?
    invitation? && confirmed?
  end

  def removable_by?(user)
    return false unless account.manageable_by?(user)
    return false if self.user_id == user.id # Can't remove yourself
    return false if owner? && account.last_owner? # Can't remove last owner
    true
  end

  # Why a manager may not remove this membership, or nil when they may. The
  # web and API both show these words.
  def removal_refusal_for(user)
    return "You don't have permission to remove members from this account" unless account.manageable_by?(user)
    return "Cannot remove the last owner" if owner? && account.last_owner?

    "You can't remove yourself from this account" if user_id == user&.id
  end

  def leavable_by?(user)
    leave_refusal_for(user).nil?
  end

  def leave_refusal_for(user)
    return "You can only leave your own membership" unless user_id == user&.id
    return "Only confirmed members can leave an account" unless confirmed?
    return "You are the last owner of this account. Transfer ownership or add another owner before leaving." if owner? && account.last_owner?

    nil
  end

  def leave!(by: user)
    account.with_lock do
      reload
      if (refusal = leave_refusal_for(by))
        errors.add(:base, refusal)
        return false
      end

      destroy
    end
  end

  def remove_by!(actor)
    account.with_lock do
      reload
      if (refusal = removal_refusal_for(actor))
        errors.add(:base, refusal)
        return false
      end

      destroy
    end
  end

  # The roles `actor` may give this member, including the current one; empty
  # when the actor can't change it at all. The web's role control and the API
  # read this.
  def role_options_for(actor)
    return [] if role_change_refusal_for(actor, role)

    ROLES.select { |candidate| candidate == role || role_change_refusal_for(actor, candidate).nil? }
  end

  # Why `actor` may not make this member `new_role`, or nil when they may.
  # Owners may set any role. Admins may move people between member and admin
  # only: they can't make an owner or change one. Nobody changes their own
  # role here (an owner steps down by transferring or leaving), and the last
  # owner stays an owner.
  def role_change_refusal_for(actor, new_role)
    new_role = new_role.to_s
    return "Role must be one of #{ROLES.to_sentence(last_word_connector: ' or ')}" unless new_role.in?(ROLES)
    return "You don't have permission to change roles in this account" unless account.role_manageable_by?(actor)
    return "Personal accounts have a single owner" if account.personal?
    return "Only confirmed members can have their role changed" unless confirmed?
    return "You can't change your own role" if actor.is_a?(User) && user_id == actor.id

    actor_is_owner = account.owned_by?(actor)
    return "Only an owner can make someone an owner" if new_role == "owner" && !actor_is_owner
    return "Only an owner can change an owner's role" if role_was_owner? && !actor_is_owner
    return "Cannot demote the last owner" if role_was_owner? && new_role != "owner" && account.last_owner?

    nil
  end

  # Changes the role under the account's lock, so two changes can't both see a
  # second owner and leave none. Returns true when the actor may set the role
  # and it already was.
  def change_role_by!(actor, new_role)
    account.with_lock do
      reload
      @role_before_change = role
      new_role = new_role.to_s
      # Refuse first: an actor who may not set this role gets the refusal even
      # when it is already the member's role.
      if (refusal = role_change_refusal_for(actor, new_role))
        errors.add(:base, refusal)
        return false
      end
      return true if new_role == role

      self.role = new_role
      self.role_changed_by = actor
      save
    end
  end

  def resend_invitation!
    return false unless invitation_pending?

    # Update invitation details
    self.invited_at = Time.current
    generate_confirmation_token

    # Save and send the email
    if save!
      send_invitation_email
      true
    end
  end

  def display_name
    if user.confirmed? && user.first_name.present?
      user.full_name
    else
      user.email_address
    end
  end

  def full_name
    user.full_name || "-"
  end

  def email_address
    user.email_address
  end

  def status
    if invitation_pending?
      "invited"
    elsif confirmed?
      "active"
    else
      "pending"
    end
  end

  private

  # Losing confirmed membership ends the member's native-app authority here
  # (issue #94 B, step 6); their cable connections are dropped after commit.
  def lost_app_authority?
    destroyed? || (saved_change_to_confirmed_at? && confirmed_at.nil?)
  end

  def disconnect_cable_connections
    AppSession.disconnect_cable_for(user)
    ActionCable.server.remote_connections.where(
      current_user: user,
      current_app_session: nil,
      current_companion_device: nil
    ).disconnect(reconnect: true)
  rescue StandardError => error
    Rails.logger.warn("web cable disconnect failed for user #{user_id}: #{error.class}")
  end

  def record_user_email_confirmed
    User.where(id: user_id, email_confirmed_at: nil).update_all(email_confirmed_at: confirmed_at)
  end

  def cleanup_departing_member_access
    if confirmed_at.present?
      User.where(id: user_id, email_confirmed_at: nil).update_all(email_confirmed_at: confirmed_at)
    end
    now = Time.current
    ApiKey.where(account_id: account_id, user_id: user_id, agent_id: nil, account_access_revoked_at: nil)
      .update_all(account_access_revoked_at: now, updated_at: now)
    User.where(id: user_id, default_account_id: account_id).update_all(default_account_id: nil)
    account.service_connections.personal.where(connected_by_user_id: user_id).where.not(status: "revoked")
      .find_each(&:disable_for_member_departure!)
    account.account_ownership_transfers.active.where(initiated_by_user_id: user_id)
      .update_all(cancelled_at: now, updated_at: now)
  end

  def auto_confirm_if_skip_confirmation
    self.confirmed_at = Time.current if skip_confirmation
  end

  def confirmable_attributes_for_token
    "#{account_id}-#{user_id}-#{user.email_address}"
  end

  def enforce_personal_account_rules
    if account&.personal?
      errors.add(:role, "must be owner for personal accounts") if role != "owner"
      excluded_ids = [ id, replacing_membership_id ].compact
      errors.add(:base, "Personal accounts can only have one user") if account.memberships.where.not(id: excluded_ids).exists?
    end
  end

  # Any confirmed member may invite (Account#manageable_by?), but owner unlocks
  # billing, births and portability, so only an owner may hand it out.
  def inviter_may_grant_owner
    return unless owner? && account
    return errors.add(:base, "A resident can't invite someone as owner") if invited_by_resident
    return unless invited_by
    return if account.owned_by?(invited_by)

    errors.add(:base, "Only an owner can invite someone as owner")
  end

  # Admin unlocks integrations, service connections and role changes, so a
  # plain member may invite members but not admins.
  def inviter_may_grant_admin
    return unless role == "admin" && account
    return if invited_by_resident && account.role_manageable_by?(invited_by_resident)
    return unless invited_by
    return if !invited_by_resident && account.role_manageable_by?(invited_by)

    errors.add(:base, "Only an owner or admin can invite someone as admin")
  end

  # role_change_refusal_for, held by the model for any save that names who is
  # changing the role.
  def role_change_permitted
    return unless role_changed_by

    refusal = role_change_refusal_for(role_changed_by, role)
    errors.add(:base, refusal) if refusal
  end

  # Whoever changes it, a confirmed owner can't stop being one if that leaves
  # the account without a confirmed owner.
  def keeps_a_confirmed_owner
    return unless role_in_database == "owner" && role != "owner" && confirmed_at_in_database.present?
    return if account.memberships.owners.confirmed.where.not(id: id).exists?

    errors.add(:base, "Cannot demote the last owner")
  end

  def role_was_owner?
    role_in_database == "owner"
  end

  # Companions is for one person (Billing::AccountPlan). A personal account
  # says so in its own words above.
  def account_plan_allows_another_member
    return if account.nil? || account.personal?

    reason = account.member_limit_refusal(adding: self)
    errors.add(:base, reason) if reason
  end

  def ensure_removable
    # Skip check if explicitly told to (e.g., when account is being destroyed)
    return if skip_owner_check

    if owner? && account.last_owner?
      errors.add(:base, "Cannot remove the last owner")
      throw :abort
    end
  end

  def set_invitation_details
    self.invited_at = Time.current if invitation?
  end

  def send_invitation_email
    if invitation?
      AccountMailer.team_invitation(self).deliver_later
    else
      AccountMailer.confirmation(self).deliver_later
    end
  end

  def send_confirmation_email
    AccountMailer.confirmation(self).deliver_later
  end

  # Properly named callback method
  def became_confirmed?
    saved_change_to_confirmed_at? && confirmed_at.present?
  end

  def track_invitation_acceptance
    update_column(:invitation_accepted_at, Time.current) if invitation?
  end

  def needs_confirmation?
    !skip_confirmation && super
  end

end
