# Who operates this house's host, as the Resident Charter's clause 2 promises
# to list beside it (/charter). Each house names its own, so it is a Site
# Admin setting and not part of config/charter.yml. One operator per line.
class AddCharterOperatorsToSettings < ActiveRecord::Migration[8.1]

  def change
    add_column :settings, :charter_operators, :text
    add_column :settings, :charter_operators_updated_on, :date
  end

end
