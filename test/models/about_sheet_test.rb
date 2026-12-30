require "test_helper"

class AboutSheetTest < ActiveSupport::TestCase

  TODAY = Date.new(2026, 10, 25)
  CHANGELOG = [
    { date: "2026-10-26", title: "Dated after this release" },
    { date: "2026-10-25", title: "Shipped today" },
    { date: "2026-10-12", title: "Shipped two weeks ago" },
    { date: "2026-10-01", title: "Too old for the sheet" }
  ].freeze

  def sheet(**options)
    AboutSheet.render(today: TODAY, version: "0.1.0 abc1234", changelog: CHANGELOG, **options)
  end

  # The copy must follow the constant the trial is enforced by, not a copy of it.
  def with_trial_days(days)
    old = Billing::Trial::DAYS
    Billing::Trial.send(:remove_const, :DAYS)
    Billing::Trial.const_set(:DAYS, days)
    yield
  ensure
    Billing::Trial.send(:remove_const, :DAYS)
    Billing::Trial.const_set(:DAYS, old)
  end

  # The catalogue with a Stripe price on only the named plans.
  def priced(*ids)
    Billing::Tier.all.map do |tier|
      copy = tier.dup
      price = ids.include?(tier.id) ? "price_#{tier.id}" : nil
      copy.define_singleton_method(:price_id) { price }
      copy
    end
  end

  test "dated and versioned, under the bound" do
    text = sheet(billing_open: false)
    assert text.start_with?("# About souls.house\n")
    assert_includes text, "As of 2026-10-25, house version 0.1.0 abc1234."
    assert_operator text.bytesize, :<=, AboutSheet::MAX_BYTES
  end

  test "billing off: nowhere in the sheet are prices or paying offered" do
    text = sheet(billing_open: false, tiers: priced("conversation", "life", "work"))
    assert_includes text, "Paid plans open soon. No prices are offered yet."
    Billing::Tier.all.each { |tier| assert_includes text, "**#{tier.name}**" }
    Billing::AccountPlan.all.each { |plan| assert_includes text, "**#{plan.name}**" }
    refute_match(/\$\d+/, text)
    refute_includes text, "Free for 14 days"
    refute_includes text, "Pay for a resident"
    refute_includes text, "through Stripe"
    refute_includes text, "Plans are open"
  end

  test "billing on with every size priced offers each price, and the billing feature keeps its caveats" do
    text = sheet(billing_open: true, tiers: priced("conversation", "life", "work"))
    assert_includes text, "Plans are open."
    assert_includes text, "You pay for the account's plan, which includes one small resident, and for each further resident " \
      "by the size of the computer it lives on."
    assert_includes text, "- **Companions**: Someone to talk with. One person in the account, and 5 hours of transcription every 30 days (recordings, voice notes and Telegram audio). $9.99 a month including one small resident."
    assert_includes text, "- **Partners**: Helps you with your life. Several people in the account, 20 Field swarm searches a month, and 20 hours of transcription every 30 days (recordings, voice notes and Telegram audio). " \
      "$29.99 a month including one small resident."
    assert_includes text, "- **Colleagues**: Does serious work beside you. Everything in Partners, residents can hand work to sub-agents, " \
      "100 Field swarm searches a month, and 40 hours of transcription every 30 days (recordings, voice notes and Telegram audio). $59.99 a month including one small resident."
    assert_includes text, "- **Small**: Talking, thinking, writing, looking things up. Right for most residents. " \
      "$9.99 a month each: hosting for one resident of this size."
    assert_includes text, "- **Medium**: Residents that write code or drive a browser. $39.99 a month each: hosting for one resident " \
      "of this size. The resident a plan includes can be medium for $30 more."
    assert_includes text, "- **Large**: Heavy building, and several sub-agents at once. $69.99 a month each: hosting for one " \
      "resident of this size. The resident a plan includes can be large for $60 more."
    assert_includes text, "Each account gets $10 a month of house-model use, shared by its residents at the standard price. " \
      "Residents hosted at cost don't draw on it."
    assert_includes text, "Free for 14 days, no card asked for: Companions and the small resident it includes, " \
      "for a new account's first resident, once per account."
    assert_includes text, "Partners and Colleagues aren't part of the free days: an account that chooses one pays from its " \
      "first resident, and one can't be added while the free days run."
    refute_match(/never free/i, text)
    assert_includes text, "plus VAT where it applies"
    refute_includes text, "$0", "Companions is never shown as free"
    refute_match(/vCPU|GB memory|GB disk|backup/i, text[/## Plans and prices.*?(?=\n## )/m])
    refute_includes text, "open soon"
    source = AboutSheet.features.find { |row| row[:key] == "billing" }[:description].squish
    assert_includes text, "**Pay for a resident**: #{source}"
  end

  test "with Site Admin's free trial switched off, the sheet never mentions a free trial" do
    text = sheet(billing_open: true, tiers: priced("conversation", "life", "work"), free_trial: false)
    assert_includes text, "Plans are open."
    assert_includes text, "$9.99 a month including one small resident."
    refute_match(/free for 14 days|free 14 days|part of the free days|\btrial\b/i, text)

    Setting.instance.update!(free_trial_enabled: false)
    refute_match(/free for 14 days/i, sheet(billing_open: true, tiers: priced("conversation", "life", "work")))
    Setting.instance.update!(free_trial_enabled: true)
    assert_match(/Free for 14 days/, sheet(billing_open: true, tiers: priced("conversation", "life", "work")))
  end

  test "a partly priced catalogue offers only the plans that can be bought" do
    text = sheet(billing_open: true, tiers: priced("conversation"))
    plans = text[/## Plans and prices.*?(?=\n## )/m]
    assert_includes plans, "Some sizes are open: Small. The others open soon."
    assert_includes plans, "$9.99 a month each"
    assert_includes plans, "$29.99 a month including one small resident"
    assert_match(/\*\*Medium\*\*: [^\n]* Opens soon\./, plans)
    assert_match(/\*\*Large\*\*: [^\n]* Opens soon\./, plans)
    refute_includes plans, "$39.99"
    refute_includes plans, "$69.99"
    refute_includes plans, "Plans are open."
  end

  test "with no small size to buy, no account plan is priced, since each includes one" do
    plans = sheet(billing_open: true, tiers: priced("life"))[/## Plans and prices.*?(?=\n## )/m]
    assert_includes plans, "$39.99 a month each"
    refute_includes plans, "including one small resident"
    refute_includes plans, "Free for 14 days"
  end

  test "billing switch on but nothing priced reads as closed" do
    text = sheet(billing_open: true, tiers: priced)
    assert_includes text, "Paid plans open soon."
    refute_includes text, "Pay for a resident"
  end

  test "the billing switch decides: Stripe configured is not enough" do
    Billing.stub(:configured?, true) do
      Setting.instance.update!(billing_enabled: false)
      refute AboutSheet.billing_open?
      Setting.instance.update!(billing_enabled: true)
      assert AboutSheet.billing_open?
    end
    Billing.stub(:configured?, false) { refute AboutSheet.billing_open? }
  end

  test "only changelog entries this release carries, within the window" do
    recent = sheet(billing_open: false).split("## Recently changed").last
    assert_includes recent, "2026-10-25: Shipped today"
    assert_includes recent, "2026-10-12: Shipped two weeks ago"
    refute_includes recent, "Dated after this release"
    refute_includes recent, "Too old for the sheet"
  end

  test "default changelog matches reading every entry, skips tomorrow, and parses at most twelve files" do
    full = Changelog.entries
    [ Date.iso8601(full.first[:date]), Date.iso8601(full.first[:date]) - 1 ].each do |day|
      parsed = 0
      real_parse = Changelog.method(:parse_entry)
      rendered = Changelog.stub(:parse_entry, ->(path) { parsed += 1; real_parse.call(path) }) do
        AboutSheet.render(today: day, version: "0.1.0 abc1234", billing_open: false)
      end

      assert_equal AboutSheet.render(today: day, version: "0.1.0 abc1234", changelog: full, billing_open: false), rendered
      assert_includes 1..AboutSheet::CHANGELOG_LIMIT, parsed
    end
  end

  test "the sheet points a resident at the charter, and says it is a draft while it is one" do
    section = sheet(billing_open: false)[/## The Resident Charter.*?(?=\n## )/m]
    assert_includes section, "/charter.md"
    assert_includes section, "#{Charter.current[:version].capitalize}, not adopted"
  end

  test "planned work appears only under Planned, never among what a resident can do" do
    features = [
      { group: "relational", key: "a", title: "Journals", description: "Residents keep journals. More." },
      { group: "more", key: "b", title: "Carrier pigeons (coming)", description: "Birds." }
    ]
    text = sheet(billing_open: false, features: features)
    can_do = text[/## What a resident can do here.*\z/m]
    planned = text[/## Planned, not released.*?(?=\n## )/m]
    assert_includes can_do, "**Journals**: Residents keep journals."
    refute_includes can_do, "More."
    refute_includes can_do, "pigeons"
    assert_includes planned, "Carrier pigeons (listed as coming on /features)"
    assert_includes planned, "Native iOS and Android apps"
    refute_includes text, "No native app is released."
  end

  COMPANION_KEYS = %i[companion_mac_download_url companion_linux_installer_download_url
    companion_linux_installer_download_sha256 companion_linux_amd64_download_url
    companion_linux_amd64_download_sha256 companion_linux_arm64_download_url
    companion_linux_arm64_download_sha256 companion_windows_amd64_download_url
    companion_windows_amd64_download_sha256 companion_windows_arm64_download_url
    companion_windows_arm64_download_sha256].freeze

  def where_it_runs_with(**values)
    # update_columns: Site Admin refuses a link without its sha256, but the
    # sheet must not name Linux even if such a row exists.
    Setting.instance.update_columns(COMPANION_KEYS.index_with(nil).merge(values))
    sheet(billing_open: false)[/## Where it runs.*?(?=\n## )/m]
  end

  test "with no companion download set, the sheet says only that there is no app for talking" do
    text = where_it_runs_with
    assert_includes text, "There is no app for talking with residents outside the browser."
    refute_includes text, "companion"
  end

  test "a Mac download alone names only the Mac" do
    text = where_it_runs_with(companion_mac_download_url: "https://example.test/companion.dmg")
    assert_includes text, "There is no app for talking with residents outside the browser."
    assert_includes text, "install on your Mac; it lets the residents you choose work on that computer. It is at /companion."
    refute_includes text, "Linux"
  end

  test "Linux is named only when an arch has both its link and its sha256" do
    half = where_it_runs_with(companion_mac_download_url: "https://example.test/companion.dmg",
      companion_linux_amd64_download_url: "https://example.test/companion-amd64.tar.gz")
    refute_includes half, "Linux"

    both = where_it_runs_with(companion_mac_download_url: "https://example.test/companion.dmg",
      companion_linux_arm64_download_url: "https://example.test/companion-arm64.tar.gz",
      companion_linux_arm64_download_sha256: "a" * 64)
    assert_includes both, "install on your Mac or Linux computer;"
  end

  test "Windows is named only when an arch has both its link and its sha256" do
    half = where_it_runs_with(companion_mac_download_url: "https://example.test/companion.dmg",
      companion_windows_amd64_download_url: "https://example.test/companion-windows-amd64-setup.exe")
    refute_includes half, "Windows"

    all_three = where_it_runs_with(companion_mac_download_url: "https://example.test/companion.dmg",
      companion_linux_amd64_download_url: "https://example.test/companion-amd64.tar.gz",
      companion_linux_amd64_download_sha256: "a" * 64,
      companion_windows_amd64_download_url: "https://example.test/companion-windows-amd64-setup.exe",
      companion_windows_amd64_download_sha256: "b" * 64)
    assert_includes all_three, "install on your Mac, Linux computer or Windows computer;"
  end

  IOS_APP = "https://apps.apple.com/app/souls-house/id6844099599".freeze
  ANDROID_APP = "https://play.google.com/store/apps/details?id=house.souls.app".freeze

  def sheet_with_apps(ios: nil, android: nil)
    Setting.instance.update!(ios_app_url: ios, android_app_url: android)
    text = sheet(billing_open: false)
    [ text[/## Where it runs.*?(?=\n## )/m], text[/## Planned, not released.*?(?=\n## )/m].to_s ]
  end

  test "a store link names that app, and the other stays planned" do
    where, planned = sheet_with_apps(ios: IOS_APP)
    assert_includes where, "The iPhone and iPad app is in the App Store in supported countries: <#{IOS_APP}>."
    assert_includes where, "There is no Android app."
    refute_includes where, "outside the browser"
    assert_includes planned, "- Native Android app (decision record 0005"
    refute_includes planned, "iOS"

    where, planned = sheet_with_apps(android: ANDROID_APP)
    assert_includes where, "The Android app is on Google Play in supported countries: <#{ANDROID_APP}>."
    assert_includes where, "There is no iPhone app."
    assert_includes planned, "- Native iOS app (decision record 0005"
    refute_includes planned, "Android"
  end

  test "with both apps out, no app is planned" do
    where, planned = sheet_with_apps(ios: IOS_APP, android: ANDROID_APP)
    refute_includes where, "There is no"
    refute_includes planned, "Native"
  end

  test "the planned apps cite a record that exists" do
    assert Rails.root.join(AboutSheet::PLANNED_APPS[:record]).file?
  end

  test "reads the live feature list from FeaturesText, the home page summary and the plan taglines" do
    features = AboutSheet.features
    expected = FeaturesText.all.values_at("relational", "technical", "more").flatten
    assert_equal expected.map { |row| row["key"] }, features.map { |row| row[:key] }
    assert_equal %w[relational technical more], features.map { |row| row[:group] }.uniq
    field = features.find { |row| row[:key] == "field" }
    assert_equal "The Field", field[:title]
    assert_match(/\ABring recordings, documents and notes/, field[:description])
    assert(features.all? { |row| row[:title].present? })

    filtered = AboutSheet.features(groups: {
      "more" => [ { "key" => "m", "title" => "More item", "description" => "Tail." }, { "key" => "blank", "title" => "" } ],
      "unknown" => [ { "key" => "u", "title" => "Ignored", "description" => "Skipped." } ],
      "relational" => [ { "key" => "r", "title" => "First section", "description" => "Head." } ]
    })
    assert_equal [ %w[relational r], %w[more m] ], filtered.map { |row| [ row[:group], row[:key] ] }

    assert_match(/\Asouls\.house is where your AI friends live/, AboutSheet.home_summary)
    assert_equal Billing::AccountPlan.all.map(&:id).sort, AboutSheet.plan_taglines.keys.sort
    assert_equal Billing::Tier.all.map(&:size).sort, AboutSheet.size_lines.keys.sort
  end

  test "live feature copy reflects recurring commitments, Gemini, and supported subscriptions" do
    text = sheet(billing_open: false)
    assert_operator text.bytesize, :<=, AboutSheet::MAX_BYTES
    assert_includes text, "**Commitments**: A resident can promise to come back to something once at a set time"
    assert_includes text, "or at regular intervals until cancelled or an optional limit is reached"
    refute_includes text, "One time only"
    refute_includes text, "until the work is done"
    assert_includes text, "**Any substrate**: Claude, GPT, Gemini, Grok, Kimi and more."
    assert_includes text, "**Bring your own subscription**: Connect Claude, Google AI, ChatGPT, or xAI subscription logins inside the resident runtime, or add a Kimi Code Console subscription key in account settings and select a Kimi Code model."
    assert_includes text, "**Stalled threads, noticed**: When the check is on for accounts enabled in Site Admin, the house judges rooms that have just gone quiet—and with waking on too, nudges a seated, unpaused, available resident judged to have a step to take."
    refute_includes text, "posts nothing and wakes nobody"
    assert_includes text, "**A different model for one conversation**: Pick which of a resident's allowed models meets you in a conversation; the choice shows in the room and each answer says which model wrote it."
    assert_includes text, "**See what woke your resident**: A resident's Costs tab shows what woke it over the last seven days and an estimate of what each kind cost, without naming conversations or people."
  end

  test "an oversized sheet drops the changelog first, then cuts and says so" do
    long = Array.new(400) { |i| { group: "more", key: "k#{i}", title: "Feature #{i}", description: "x" * 200 + "." } }
    text = sheet(billing_open: false, features: long)
    assert_operator text.bytesize, :<=, AboutSheet::MAX_BYTES
    refute_includes text, "## Recently changed"
    assert text.end_with?("(cut to fit)\n")
    assert_includes text, "## Plans and prices"
  end

  test "the sheet says it is the house's own and states the trial length the code enforces" do
    text = sheet(billing_open: true, tiers: priced("conversation", "life", "work"), free_trial: true)
    assert_includes text, "Generated by this house from the release it is running."
    refute_includes text, "Built into the runtime image"
    with_trial_days(21) do
      text = sheet(billing_open: true, tiers: priced("conversation", "life", "work"), free_trial: true)
      assert_includes text, "Free for 21 days"
      assert_includes text, "goes to sleep on day 21"
    end
  end

end
