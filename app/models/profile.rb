class Profile < ApplicationRecord

  include JsonAttributes
  include RetainsReplacedAttachment

  belongs_to :user

  # Avatar attachment - moved from User
  has_one_attached :avatar do |attachable|
    attachable.variant :thumb, resize_to_fill: [ 100, 100 ]
    attachable.variant :medium, resize_to_fill: [ 300, 300 ]
  end
  # Removed and replaced avatars keep their bytes, hidden (#93).
  retains_replaced_attachment :avatar, history: :retired_avatars

  # Normalization
  normalizes :first_name, with: ->(name) { name&.strip }
  normalizes :last_name, with: ->(name) { name&.strip }

  VALID_CHAT_COLOURS = %w[
    slate gray zinc neutral stone
    red orange amber yellow lime green
    emerald teal cyan sky blue indigo
    violet purple fuchsia pink rose
  ].freeze

  # Validations
  validates :theme, inclusion: { in: %w[light dark system] }, allow_nil: true
  validates :timezone, inclusion: { in: ActiveSupport::TimeZone.all.map(&:name) }, allow_blank: true
  validates :chat_colour, inclusion: { in: VALID_CHAT_COLOURS }, allow_nil: true
  # One hue tints the whole neutral palette; lightness and intensity are fixed in CSS so no hue can be garish.
  validates :theme_hue, numericality: { only_integer: true, in: 0..359 }, allow_nil: true
  validates_presence_of :first_name, :last_name, if: -> { user&.confirmed? }

  # Avatar validations
  validates :avatar, content_type: [ "image/png", "image/jpeg", "image/gif", "image/webp" ],
                     size: { less_than: 5.megabytes }

  # Callbacks
  after_initialize :set_default_theme, if: :new_record?
  after_save :refresh_connection_owner_name, if: -> {
    (saved_changes.keys & %w[first_name last_name]).any?
  }
  after_destroy :refresh_connection_owner_name
  after_save :refresh_directory_labels, if: -> {
    (saved_changes.keys & %w[first_name last_name user_id]).any?
  }
  after_destroy :refresh_directory_labels

  def refresh_directory_labels
    user_ids = [ user_id, user_id_before_last_save ].compact
    GuestDirectory.refresh_personal_labels!(user_ids)
    FieldVoiceActivity.refresh_for_users!(user_ids) unless destroyed_by_association&.active_record == User
  end
  private :refresh_directory_labels

  def refresh_connection_owner_name
    owner_id = user_id
    ActiveRecord.after_all_transactions_commit do
      IntegrationStatus.refresh!(ServiceConnection.where(connected_by_user_id: owner_id).distinct.pluck(:account_id))
    end
  end
  private :refresh_connection_owner_name

  # The browser's zone, kept only while the person has none, in one statement so
  # a zone they are saving at the same moment is never overwritten. A browser
  # saying UTC or GMT is left alone: it is already the default, and privacy modes
  # report it whatever the real zone. Returns the name kept, or nil.
  def adopt_browser_timezone!(identifier)
    name = self.class.timezone_name_for(identifier)
    return if name.nil?
    return unless self.class.where(id: id, timezone: [ nil, "" ]).update_all(timezone: name, updated_at: Time.current).positive?

    reload
    name
  end

  # Old names Chrome still reports, which the server's zone files leave out.
  LEGACY_BROWSER_ZONES = {
    "Africa/Asmera" => "Africa/Asmara",
    "America/Buenos_Aires" => "America/Argentina/Buenos_Aires",
    "America/Catamarca" => "America/Argentina/Catamarca",
    "America/Cordoba" => "America/Argentina/Cordoba",
    "America/Godthab" => "America/Nuuk",
    "America/Indianapolis" => "America/Indiana/Indianapolis",
    "America/Jujuy" => "America/Argentina/Jujuy",
    "America/Louisville" => "America/Kentucky/Louisville",
    "America/Mendoza" => "America/Argentina/Mendoza",
    "Asia/Calcutta" => "Asia/Kolkata",
    "Asia/Katmandu" => "Asia/Kathmandu",
    "Asia/Rangoon" => "Asia/Yangon",
    "Asia/Saigon" => "Asia/Ho_Chi_Minh",
    "Atlantic/Faeroe" => "Atlantic/Faroe",
    "Europe/Kiev" => "Europe/Kyiv",
    "Pacific/Enderbury" => "Pacific/Kanton",
    "Pacific/Ponape" => "Pacific/Pohnpei",
    "Pacific/Truk" => "Pacific/Chuuk"
  }.freeze

  PLACELESS_BROWSER_ZONES = %w[UTC Etc/UTC Etc/UCT Etc/GMT GMT].freeze

  # Browsers name zones by IANA identifier ("Europe/Madrid"); profiles keep the
  # Rails names. One missing from the Rails list ("Europe/Oslo") takes a listed
  # zone whose clock is the same now and changes at the same instants for the
  # next three years, in the same region when there is one. A zone no listed
  # one matches that exactly ("Asia/Beirut") gets nil: a clock that is right
  # today and an hour out for a week in March is worse than UTC.
  def self.timezone_name_for(identifier)
    identifier = LEGACY_BROWSER_ZONES.fetch(identifier.to_s, identifier.to_s)
    zone = TZInfo::Timezone.get(identifier)
    canonical = zone.canonical_identifier
    return if PLACELESS_BROWSER_ZONES.include?(identifier) || PLACELESS_BROWSER_ZONES.include?(canonical)

    listed = ActiveSupport::TimeZone.all
    exact = listed.find { |candidate| candidate.tzinfo.identifier == identifier } ||
      listed.find { |candidate| candidate.tzinfo.canonical_identifier == canonical }
    return exact.name if exact

    from = Time.now.utc
    clock = lambda do |tz|
      [ tz.period_for_utc(from).utc_total_offset ] +
        tz.transitions_up_to(from + 3.years, from).map { |change| [ change.at.to_i, change.offset.utc_total_offset ] }
    end
    wanted = clock.call(zone)
    same_clock = listed.select { |candidate| clock.call(candidate.tzinfo) == wanted }
    region = "#{canonical.split("/").first}/"
    (same_clock.find { |candidate| candidate.tzinfo.identifier.start_with?(region) } || same_clock.first)&.name
  rescue TZInfo::InvalidTimezoneIdentifier
    nil
  end

  # JSON attributes to include theme preferences
  def preferences
    { "theme" => theme, "theme_hue" => theme_hue }.compact
  end

  def full_name
    "#{first_name} #{last_name}".strip.presence
  end

  def avatar_url
    return nil unless avatar.attached?
    return nil unless avatar_file_exists?

    if avatar.variable?
      Rails.application.routes.url_helpers.rails_representation_url(
        avatar.variant(resize_to_fill: [ 200, 200 ]),
        only_path: true
      )
    else
      Rails.application.routes.url_helpers.rails_blob_url(avatar, only_path: true)
    end
  end

  def avatar_file_exists?
    return false unless avatar.attached?
    Rails.cache.fetch("avatar_exists/#{avatar.blob.key}", expires_in: 5.minutes) do
      avatar.blob.service.exist?(avatar.blob.key)
    end
  rescue StandardError
    false
  end

  def initials
    return "?" unless full_name.present?
    full_name.split.map(&:first).first(2).join.upcase
  end

  private

  def set_default_theme
    self.theme ||= "system"
  end

end
