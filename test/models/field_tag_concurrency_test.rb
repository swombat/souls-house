require "test_helper"
require "support/overlapping_transactions"

# Two people tagging at the same moment: the same new name, or the same item.
class FieldTagConcurrencyTest < ActiveSupport::TestCase

  include OverlappingTransactions

  self.use_transactional_tests = false

  setup do
    @account = Account.create!(name: "Tag race #{SecureRandom.hex(4)}", account_type: "team")
    @notes = Array.new(2) { |i| @account.whiteboards.create!(name: "Note #{i}", content: "x") }
  end

  teardown do
    FieldTagging.where(account: @account).delete_all
    FieldTag.where(account: @account).delete_all
    @notes.each(&:destroy!)
    @account.destroy!
  end

  test "the second item to name a new tag joins the first one's, and keeps its other tags" do
    first, second = @notes.map { |note| Whiteboard.find(note.id) }
    results = overlapping(
      -> { first.change_tags!(by: nil, add: [ "music" ]) },
      -> { second.change_tags!(by: nil, add: %w[music late]) }
    )

    assert_equal [ %w[music], %w[late music] ], results
    assert_equal %w[late music], @account.field_tags.order(:name).pluck(:name)
  end

  test "two people putting the same tag on one item leave it there once, and neither gets an error" do
    first, second = Array.new(2) { Whiteboard.find(@notes.first.id) }
    first.change_tags!(by: nil, add: [ "old" ])
    results = overlapping(
      -> { first.change_tags!(by: nil, add: [ "music" ], remove: [ "old" ]) },
      -> { second.change_tags!(by: nil, add: [ "music" ]) }
    )

    assert_equal [ %w[music], %w[music] ], results
    assert_equal 1, first.field_taggings.kept.count
  end

end
