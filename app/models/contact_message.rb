# A message from the public contact form (/contact). Never saved: it lives
# for one request, long enough to validate it and hand it to ContactMailer.
class ContactMessage

  include ActiveModel::Model
  include ActiveModel::Attributes

  attribute :name, :string
  attribute :email, :string
  attribute :message, :string

  validates :name, presence: true, length: { maximum: 100 }
  validates :email, presence: true, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :message, presence: true, length: { maximum: 5_000 }

  def name=(value)
    super(value.to_s.squish)
  end

  def email=(value)
    super(value.to_s.strip)
  end

  def message=(value)
    super(value.to_s.strip)
  end

end
