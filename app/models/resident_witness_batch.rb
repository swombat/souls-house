class ResidentWitnessBatch < ApplicationRecord

  has_many :resident_witness_entries, dependent: :delete_all

  validates :day, presence: true
  validates :state, presence: true
  validate :sealed_digests_are_digests

  def sealed?
    sealed_at.present?
  end

  private

  def sealed_digests_are_digests
    return if sealed_digests.is_a?(Array) && sealed_digests.all? { |digest| digest.is_a?(String) && digest.match?(/\A[0-9a-f]{64}\z/) }

    errors.add(:sealed_digests, "must contain lowercase SHA-256 digests")
  end

end
