class AddAccountAdminToAgents < ActiveRecord::Migration[8.1]

  def change
    add_column :agents, :account_admin, :boolean, default: false, null: false
  end

end
