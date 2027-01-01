# One attempt to buy one Hetzner Cloud server for one placement (#191).
#
# The row is the purchase's durable memory. Intent is committed before any
# HTTP request, and nothing here ever sends a second create: after a crash,
# timeout or ambiguous reply the operation is reconciled against what the
# provider actually has, and only an operator moves it out of uncertainty.
#
# States:
#   planned          location and spec fixed; nothing sent; no enrollment yet
#   create_in_flight enrollment minted and intent committed; the one POST may
#                    or may not have left this process
#   reconciling      the provider returned a server; waiting for it to boot
#   provisioned      the server is verified and running. NOT runtime-ready:
#                    the placement stays unavailable to residents
#   unknown          a purchase may exist but none is visible yet
#   refused          the provider (or the house, before sending) refused; no
#                    server was bought
#   needs_review     something did not add up; an operator decides
#   deleting         cleanup accepted; waiting for verified absence
#   deleted          provider absence verified
class CloudProcurementOperation < ApplicationRecord

  STATES = %w[planned create_in_flight reconciling provisioned unknown refused needs_review deleting deleted].freeze
  # Only these free the placement for another purchase.
  RESOLVED_STATES = %w[refused deleted].freeze
  UNRESOLVED_STATES = (STATES - RESOLVED_STATES).freeze
  SERVER_TYPES = %w[cx23 cx33 cx43].freeze
  EU_LOCATIONS = %w[fsn1 nbg1 hel1].freeze
  # placement: bought for one resident's placement, the only kind until
  # eRyZBY. spare: bought by the house with no resident on it, to be taken
  # when a resident needs that machine (SpareServers). move_source: a
  # resident's old server, kept untouched after it moved to another one.
  # Only a placement purchase has a placement and a person who asked.
  PURPOSES = %w[placement spare move_source].freeze
  SPARE_LABEL = "spare".freeze

  belongs_to :agent_placement, optional: true
  belongs_to :requested_by, class_name: "User", optional: true
  has_one :runner_enrollment, foreign_key: :procurement_operation_id, inverse_of: false

  state_machine :state, initial: :planned, action: nil do
    state(*STATES.map(&:to_sym))

    event :submit_purchase do
      transition planned: :create_in_flight
    end

    event :refuse_purchase do
      transition [ :planned, :create_in_flight ] => :refused
    end

    event :lose_create_result do
      transition [ :create_in_flight, :unknown ] => :unknown
    end

    event :record_server do
      transition [ :create_in_flight, :unknown ] => :reconciling
    end

    event :require_review do
      transition [ :create_in_flight, :unknown, :reconciling, :deleting ] => :needs_review
    end

    event :confirm_provisioning do
      transition reconciling: :provisioned
    end

    event :request_cleanup do
      transition [ :provisioned, :reconciling, :needs_review ] => :deleting
    end

    event :confirm_deletion do
      transition deleting: :deleted
    end
  end

  validates :public_id, :provider_name, :approval_reference, presence: true
  validates :purpose, inclusion: { in: PURPOSES }
  validates :agent_placement, :requested_by, presence: true, if: -> { purpose == "placement" }
  validates :agent_placement, absence: true, unless: -> { purpose == "placement" }
  validates :placement_label, presence: true, unless: -> { purpose == "placement" }
  validates :server_type, inclusion: { in: SERVER_TYPES }
  validates :location, inclusion: { in: EU_LOCATIONS }
  validates :image_id, numericality: { only_integer: true, greater_than: 0 }
  validate :ssh_key_ids_are_positive_integers

  scope :unresolved, -> { where(state: UNRESOLVED_STATES) }
  scope :spares, -> { where(purpose: "spare") }
  # A bought server with nobody on it: a spare, one a move set aside, or one
  # whose resident was brought back to the house. No placement names it and
  # no open move is using it.
  scope :with_empty_server, -> {
    where(state: "provisioned").where.not(provider_server_id: nil)
      .where.not(provider_server_id: AgentPlacement.where.not(provider_server_id: nil).select(:provider_server_id))
      .where.not(id: VmServerMove.open.select(:source_operation_id))
      .where.not(id: VmServerMove.open.select(:target_operation_id))
  }

  def unresolved? = UNRESOLVED_STATES.include?(state)
  def spare? = purpose == "spare"

  # What the server's placement label says. Set at create and never changed
  # at the provider, so a server whose purchase has since changed hands still
  # answers to the label it was created with.
  def provider_placement_label = placement_label.presence || agent_placement_id.to_s

  # CloudProcurement holds the operation's lock and supplies the evidence.
  # Persist the edge and its metadata together; never perform provider I/O here.
  def transition_to!(target, **attributes)
    case target
    when "create_in_flight" then submit_purchase!
    when "refused" then refuse_purchase!
    when "unknown" then lose_create_result!
    when "reconciling" then record_server!
    when "needs_review" then require_review!
    when "provisioned" then confirm_provisioning!
    when "deleting" then request_cleanup!
    when "deleted" then confirm_deletion!
    else raise ArgumentError, "Unknown purchase destination: #{target}"
    end
    update!(attributes)
  end

  # Labels let reconciliation find the server; they prove nothing on their own.
  def discovery_labels
    { HetznerCloudClient::OPERATION_LABEL => public_id }
  end

  # The only way CloudProcurement writes last_error_code: code and limit
  # names move together, so a later code (or none) never inherits an earlier
  # refusal's limits. error is the HetznerCloudClient::Error the code came
  # from, or nil for a code this house chose itself.
  def self.error_columns(code, error = nil)
    { last_error_code: code, last_error_limits: error&.limit_names || [] }
  end

  # Why the order was refused, for the person whose birth or import failed.
  # The words are the house's, for limits it recognises; anything else, and
  # rows from before limits were kept, say only the code.
  def refusal_text
    explained = last_error_limits.filter_map { |name| HetznerCloudClient::KNOWN_LIMITS[name]&.then { "#{_1} (#{name})" } }
    return "the server order was refused (#{last_error_code || 'no code'})" if explained.empty?

    "Hetzner refused the server: #{explained.join('; ')}"
  end

  private

  private :submit_purchase, :submit_purchase!, :refuse_purchase, :refuse_purchase!,
    :lose_create_result, :lose_create_result!, :record_server, :record_server!,
    :require_review, :require_review!, :confirm_provisioning, :confirm_provisioning!,
    :request_cleanup, :request_cleanup!, :confirm_deletion, :confirm_deletion!

  def ssh_key_ids_are_positive_integers
    ids = ssh_key_ids
    return if ids.is_a?(Array) && ids.any? && ids.all? { |id| id.is_a?(Integer) && id.positive? }

    errors.add(:ssh_key_ids, "must be at least one provider SSH key id")
  end

end
