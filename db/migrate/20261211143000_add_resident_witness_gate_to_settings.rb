class AddResidentWitnessGateToSettings < ActiveRecord::Migration[8.1]

  def change
    add_column :settings, :resident_witness_enabled, :boolean, default: false, null: false
  end

end
