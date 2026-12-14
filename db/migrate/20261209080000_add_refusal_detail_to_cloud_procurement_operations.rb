# Keeps which limit Hetzner said it hit when it refused a server, next to the
# code (YXDKkY): only names the house recognises, e.g. primary_ip_limit, never
# Hetzner's text. The code alone said "resource_limit_exceeded" and left a
# person to guess which limit.
class AddRefusalDetailToCloudProcurementOperations < ActiveRecord::Migration[8.1]

  def change
    add_column :cloud_procurement_operations, :last_error_limits, :string, array: true, default: [], null: false
  end

end
