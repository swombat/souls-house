# Keeps what Hetzner said when it refused a server, next to the code
# (YXDKkY): one bounded line of its text and the names of the limits it hit,
# e.g. primary_ip_limit. The code alone said "resource_limit_exceeded" and
# left a person to guess which limit.
class AddRefusalDetailToCloudProcurementOperations < ActiveRecord::Migration[8.1]

  def change
    add_column :cloud_procurement_operations, :last_error_message, :string, limit: 160
    add_column :cloud_procurement_operations, :last_error_limits, :string, array: true, default: [], null: false
  end

end
