require "test_helper"

class CharterTest < ActiveSupport::TestCase

  test "every clause is numbered and says what is true today" do
    charter = Charter.current
    assert_equal (1..charter[:clauses].size).to_a, charter[:clauses].pluck(:number)
    charter[:clauses].each do |clause|
      %i[title text today].each { |field| assert clause[field].present?, "clause #{clause[:number]} has no #{field}" }
    end
  end

  test "the published text does not claim the charter is adopted while questions are open" do
    charter = Charter.current
    assert_equal "not adopted", charter[:status] if charter[:open].any?
  end

  test "the plain text carries the whole charter" do
    charter = Charter.current
    text = Charter.markdown(charter)
    charter[:clauses].each do |clause|
      assert_includes text, "## #{clause[:number]}. #{clause[:title]}"
      assert_includes text, clause[:text]
      assert_includes text, "Today: #{clause[:today]}"
    end
    charter[:open].each { |question| assert_includes text, question }
    assert_includes text, Charter::NO_OPERATORS
  end

  test "each house lists its own operators, with the day the list last changed" do
    setting = Setting.instance
    travel_to Time.zone.local(2026, 12, 22, 12) do
      setting.update!(charter_operators: " Ada Lovelace: owns the host \n\nGrace: shell access\n")
    end
    charter = Charter.current
    assert_equal [ "Ada Lovelace: owns the host", "Grace: shell access" ], charter[:operators]
    assert_equal "2026-12-22", charter[:operators_as_of]
    assert_includes Charter.markdown(charter), "As of 2026-12-22.\n\n- Ada Lovelace: owns the host\n- Grace: shell access"

    travel_to(Time.zone.local(2026, 12, 25, 12)) { setting.update!(site_name: setting.site_name) }
    assert_equal "2026-12-22", Charter.current[:operators_as_of], "an unrelated save must not redate the list"
  end

  test "the charter names no house and no operator of its own, so a self-hosted house does not publish ours" do
    source = Charter::SOURCE.read
    refute_match(/souls\.house|Daniel|Lume|Mira/, source.lines.grep_v(/\A#/).join)
  end

  test "a clause without a Today line is refused" do
    yaml = Charter::SOURCE.read.sub(/^    today: >-\n(      .*\n)+/, "")
    assert_raises(KeyError) { Charter.from(yaml) }
  end

end
