# Where the public contact form (/contact) sends its messages: the house
# operator's address, set in Site Admin rather than the environment (eVwOBj).
class AddContactEmailToSettings < ActiveRecord::Migration[8.1]

  def change
    add_column :settings, :contact_email, :string
  end

end
