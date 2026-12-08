require "test_helper"

class Agents::VmMigration::RollbackRestoreTest < ActiveSupport::TestCase
  ID = "0" * 63 + "1"

  # The exact arguments (and so --verify) for every role are pinned against
  # the real-restic fixture in rollback_restic_contract_test.rb.
  test "refuses a short snapshot id or an unknown role" do
    assert_raises(ArgumentError) { Agents::VmMigration::RollbackRestore.args("abc123", :chaos) }
    assert_raises(ArgumentError) { Agents::VmMigration::RollbackRestore.args(ID, :home) }
  end
end
