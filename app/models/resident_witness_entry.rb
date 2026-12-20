class ResidentWitnessEntry < ApplicationRecord

  belongs_to :resident_witness_batch
  belongs_to :agent

  validates :digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :agent_id, uniqueness: { scope: :resident_witness_batch_id }
  validates :digest, uniqueness: { scope: :resident_witness_batch_id }

end
