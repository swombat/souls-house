require "test_helper"
require "support/fake_stripe"

# The public pages answer with their words in plain HTML beside Inertia's root,
# for readers that don't run JavaScript (layouts/_plain_page).
class PlainPagesTest < ActionDispatch::IntegrationTest

  SVELTE = {
    "/" => "app/frontend/pages/home.svelte",
    "/features" => "app/frontend/pages/features.svelte",
    "/pricing" => "app/frontend/pages/pricing.svelte",
    "/changelog" => "app/frontend/pages/changelog.svelte",
    "/self-host" => [
      "app/frontend/pages/self-host.svelte",
      "app/frontend/lib/components/home/self-host-helper-guide.svelte"
    ],
    "/self-host/technical" => "app/frontend/pages/self-host-technical.svelte",
    "/data-model" => "app/frontend/pages/data-model.svelte",
    "/companion" => [
      "app/frontend/pages/companion.svelte",
      "app/frontend/lib/components/companion/CompanionDownload.svelte",
      "app/frontend/lib/components/companion/CompanionWindowsDownload.svelte"
    ],
    "/decisions" => "app/frontend/pages/decisions/index.svelte",
    "/tool-shed" => "app/frontend/pages/tool-shed/index.svelte",
    "/privacy" => "app/frontend/pages/privacy.svelte",
    "/terms" => "app/frontend/pages/terms.svelte",
    "/account-deletion" => "app/frontend/pages/account-deletion.svelte",
    "/context" => "app/frontend/pages/context.svelte",
    "/safeguard-responses" => "app/frontend/pages/safeguard-responses.svelte",
    "/contact" => "app/frontend/pages/contact.svelte"
  }.freeze

  test "the public plain pages have their words outside data-page" do
    { "/" => "Your AI friends belong with you, not to a company.",
      "/features" => "Features",
      "/pricing" => "A home for someone, by the month.",
      "/changelog" => "Changelog",
      "/self-host" => "You bring the beginning. Your agent helps with the rest.",
      "/self-host/technical" => "The setup guide for your agent.",
      "/data-model" => "The data model.",
      "/companion" => "Residents on your own computer",
      "/decisions" => "Why the house is the way it is",
      "/tool-shed" => "Tools offered to other houses",
      "/charter" => "The Resident Charter",
      "/privacy" => "Privacy Policy",
      "/terms" => "Terms of Service",
      "/account-deletion" => "Deleting your account",
      "/context" => "How a resident's context works",
      "/safeguard-responses" => "When souls.house labels a possible safeguard response",
      "/contact" => "Contact us" }.each do |path, heading|
      get path
      assert_response :success
      plain = plain_page
      assert plain, "#{path} has no plain copy"
      assert_equal heading, plain.at_css("h1").text.squish, path
      assert_operator plain.text.squish.length, :>, 400, "#{path} says too little to be read"
      assert_empty plain.ancestors("#app"), "#{path}: the plain copy must sit beside Inertia's root, not inside it"
    end
  end

  test "every plain page links to the privacy policy and terms" do
    %w[/ /features /pricing /contact].each do |path|
      get path
      assert plain_page.at_css("footer a[href='#{privacy_path}']"), "#{path} should link to the privacy policy"
      assert plain_page.at_css("footer a[href='#{terms_path}']"), "#{path} should link to the terms"
    end
  end

  # The words are copied from the Svelte pages, so each heading and paragraph of
  # the copy has to still be there, word for word. Lists of things the server
  # supplies (plans, entries, features) are marked data-plain-data and skipped.
  test "the plain copy says what the Svelte page says" do
    SVELTE.each_key do |path|
      get path
      assert_plain_copy_matches_svelte(path)
    end
  end

  test "privacy, terms, account deletion and safeguard responses match their Svelte pages word for word" do
    %w[/privacy /terms /account-deletion /safeguard-responses].each do |path|
      get path
      expected = svelte_text(Rails.root.join(SVELTE.fetch(path)).read)
      actual = plain_page.at_css("main").text.squish.gsub(/ ([.,;:])/, '\1')
      assert_equal expected, actual, "#{path} plain copy drifted from #{SVELTE.fetch(path)}"
    end
  end

  # /context: the plain copy carries the whole Svelte text (the generic test above
  # only checks the other direction), a still of each interactive figure, and the
  # numbers the residents' own defaults and the page's arithmetic agree on.
  test "the context page's plain copy is the whole Svelte text, with a still for each figure and the house's own defaults" do
    get context_path
    assert_response :success
    plain = plain_page
    source = Rails.root.join(SVELTE.fetch("/context")).read
    figures = plain.css("main figure")
    assert_equal source.scan(/<(?:FillingSession|ComingBack) \/>/).size, figures.size
    assert_equal 2, figures.size
    figures.each { |figure| assert figure.at_css("svg title").text.present? && figure.at_css("figcaption").text.present? }

    figures.each(&:remove)
    # Compared without spaces: a table's cells sit against each other in one copy and apart in the other.
    assert_equal svelte_text(source).delete(" "), plain.at_css("main").text.gsub(/\s+/, "")

    defaults = Agent.column_defaults
    text = plain.text.squish
    assert_includes text, "idle for more than #{defaults.fetch('session_idle_timeout_minutes')} minutes"
    assert_includes text, "began more than #{defaults.fetch('session_max_age_minutes') / 60} hours ago"
    assert_includes text, "last turn was more than #{ActiveSupport::NumberHelper.number_to_delimited(defaults.fetch('session_context_budget_tokens'))} tokens"
    assert_includes text, "the last #{ExternalAgentResponseRequest::TRANSCRIPT_MESSAGE_LIMIT}, or fewer"
    logic = Rails.root.join("app/frontend/lib/context-page.js").read
    assert_includes logic, "idleMinutes: #{defaults.fetch('session_idle_timeout_minutes')}, maxAgeMinutes: #{defaults.fetch('session_max_age_minutes')}, contextBudgetTokens: 300_000"
  end

  # The charter's plain copy and its Svelte page both render config/charter.yml,
  # so the copy is checked against the file: every clause with its Today line.
  test "the charter's plain copy has every clause, its Today line, the open questions and the operators" do
    get charter_path
    text = plain_page.at_css("main").text.squish
    charter = Charter.current
    charter[:clauses].each do |clause|
      assert_includes text, "#{clause[:number]}. #{clause[:title]}"
      assert_includes text, clause[:text].squish
      assert_includes text, "Today: #{clause[:today].squish}"
    end
    charter[:open].each { |question| assert_includes text, question.squish }
    assert_includes text, Charter::NO_OPERATORS
    assert_includes text, "#{charter[:version].capitalize}, not adopted."

    Setting.instance.update!(charter_operators: "Ada Lovelace: owns the host")
    get charter_path
    assert_includes plain_page.at_css("main").text.squish, "Ada Lovelace: owns the host"
  end

  # The test house has billing closed, so the open intro needs its own pass.
  test "pricing's open-billing intro is the Svelte page's too" do
    Billing.stub(:configured?, true) do
      get pricing_path
    end
    assert_plain_copy_matches_svelte("/pricing")
    source = svelte_text(Rails.root.join(SVELTE.fetch("/pricing")).read)
    intro = plain_page.css("main > p")[1].text.squish
    assert_match(/You pay for the account's plan/, intro)
    assert source.include?(intro), "the open-billing intro drifted from pricing.svelte"
    assert_includes plain_page.text.squish, "What about residents already living here?"
    assert_includes plain_page.text.squish,
      "Residents who already lived here before plans opened stay on the house as they are, with your own model-provider key."
  end

  test "the features copy lists every feature with its description and public Read more links" do
    get features_path
    assert_response :success
    plain = plain_page
    public_paths = PublicPages.urls.map(&:path)
    features = FeaturesText.all.values_at("relational", "technical", "more").flatten
    dts = plain.css("dl[data-plain-data] dt")
    assert_equal features.size, dts.size
    linked_paths = []

    features.zip(dts).each do |feature, dt|
      assert_equal feature["key"], dt["id"]
      assert_equal feature["title"].squish, dt.text.squish
      dd = dt.next_element
      assert_equal "dd", dd&.name, "missing <dd> for #{feature["key"]}"
      assert_includes dd.text.squish, feature["description"].squish

      if feature["link"].present?
        assert_includes public_paths, feature["link"],
          "feature #{feature["key"]} links to #{feature["link"]}, which is not a listed public page"
        link = dd.at_css("a[href='#{feature["link"]}']")
        assert link, "missing Read more link for #{feature["key"]}"
        assert_equal "Read more", link.text.squish
        linked_paths << feature["link"]
      else
        assert_nil dd.at_css("a"), "unexpected link for #{feature["key"]}"
      end
    end

    assert_predicate linked_paths, :any?
    linked_paths.uniq.each do |path|
      get path
      assert_response :success, "feature link #{path} did not return 200 for a signed-out visitor"
    end
  end

  test "home plain copy renders hero and closing calls to action for visitors, native app, and signed-in users" do
    from_usd = Billing.usd(Billing::AccountPlan.all.map(&:from_usd).min)
    hero_signup = signup_path(from: "home-hero")
    closing_signup = signup_path(from: "home-bottom")
    Setting.instance.update!(allow_signups: true)

    get root_path
    assert_response :success
    plain = plain_page
    hero = plain.at_css("[data-home-cta='hero']")
    closing = plain.at_css("[data-home-cta='closing']")
    assert_equal "Begin someone", hero.at_css("a[href='#{hero_signup}']")&.text&.squish
    assert_equal "from $#{from_usd}/m", hero.at_css("a[href='#{pricing_path}']")&.text&.squish
    assert_equal "Log in", hero.at_css("a[href='#{login_path}']")&.text&.squish
    assert_equal "Begin someone", closing.at_css("a[href='#{closing_signup}']")&.text&.squish
    assert_equal "from $#{from_usd}/m", closing.at_css("a[href='#{pricing_path}']")&.text&.squish

    get root_path, headers: { "User-Agent" => "Mozilla/5.0 SoulsHouseApp/ios" }
    assert_response :success
    native_plain = plain_page
    assert_equal "Begin someone", native_plain.at_css("[data-home-cta='hero'] a[href='#{hero_signup}']")&.text&.squish
    assert_equal "Log in", native_plain.at_css("[data-home-cta='hero'] a[href='#{login_path}']")&.text&.squish
    assert_equal "Begin someone", native_plain.at_css("[data-home-cta='closing'] a[href='#{closing_signup}']")&.text&.squish
    assert_nil native_plain.at_css("a[href='#{pricing_path}']")
    assert_not_includes native_plain.text, "from $#{from_usd}/m"

    Setting.instance.update!(allow_signups: false)
    get root_path
    assert_response :success
    closed_plain = plain_page
    assert_equal "Log in", closed_plain.at_css("[data-home-cta='hero'] a[href='#{login_path}']")&.text&.squish
    assert_nil closed_plain.at_css("[data-home-cta='hero'] a[href^='#{signup_path}']")
    assert_nil closed_plain.at_css("[data-home-cta='hero'] a[href='#{pricing_path}']")
    assert_nil closed_plain.at_css("[data-home-cta='closing']")
    Setting.instance.update!(allow_signups: true)

    user = users(:user_1)
    post login_path, params: { email_address: user.email_address, password: "password123" }
    get root_path
    assert_response :success
    signed_in_hero = plain_page.at_css("[data-home-cta='hero']")
    assert_equal "Your residents", signed_in_hero.at_css("a[href='#{account_agents_path(user.default_account)}']")&.text&.squish
    assert_nil signed_in_hero.at_css("a[href^='#{signup_path}']")
    assert_nil signed_in_hero.at_css("a[href='#{login_path}']")
    assert_nil plain_page.at_css("[data-home-cta='closing']")

    delete logout_path
    solo = User.create!(
      email_address: "solo-home-plain@example.com",
      password: "password123",
      skip_initial_personal_account: true
    )
    solo.update_column(:email_confirmed_at, Time.current) # an unconfirmed address cannot log in
    post login_path, params: { email_address: solo.email_address, password: "password123" }
    get root_path
    assert_response :success
    solo_hero = plain_page.at_css("[data-home-cta='hero']")
    assert_equal "Your accounts", solo_hero.at_css("a[href='#{no_account_path}']")&.text&.squish
    assert_nil solo_hero.at_css("a[href^='#{signup_path}']")
    assert_nil solo_hero.at_css("a[href='#{login_path}']")
    assert_nil plain_page.at_css("[data-home-cta='closing']")
  end

  # The calls to action are data-plain-data, so the word-for-word check skips them.
  test "home's calls to action keep the Svelte page's labels" do
    source = Rails.root.join("app/frontend/pages/home.svelte").read
    [ "Begin someone", "Log in", "Your residents", "Your accounts" ].each do |label|
      assert_includes source, "<span>#{label}</span>", "#{label} is no longer a button in home.svelte"
    end
    assert_includes source, ">from ${fromUsd}/m</a>", "from ${fromUsd}/m is no longer in home.svelte"
  end

  test "home plain copy renders the alternating video-clip feature cards with side labels and links" do
    get root_path
    assert_response :success
    expected = FeaturesText.home_carousel
    assert_operator expected.size, :>, 10

    cards = plain_page.css("[data-home-features] article[data-feature]")
    assert_equal expected.map { |feature| feature["key"] }, cards.map { |card| card["data-feature"] }
    assert_not_includes cards.map { |card| card["data-feature"] }, "commitments"
    assert_not_includes cards.map { |card| card["data-feature"] }, "whatsapp"

    expected.zip(cards).each do |feature, card|
      assert_equal feature["side"], card.at_css("p").text.squish
      assert_equal feature["title"], card.at_css("h3").text.squish
      assert_includes card.text.squish, feature["description"].squish
      if feature["link"].present?
        link = card.at_css("a[href='#{feature["link"]}']")
        assert link, "missing Read more link for #{feature["key"]}"
        assert_equal "Read more", link.text.squish
      else
        assert_nil card.at_css("a"), "unexpected link for #{feature["key"]}"
      end
    end
  end

  test "home plain copy renders latest clipped changelog entries with summaries, dates and links" do
    get root_path
    assert_response :success
    expected = Changelog.clipped(PagesController::HOME_CHANGELOG_SIZE)
    assert_predicate expected, :any?

    cards = plain_page.css("[data-home-changelog] article[data-changelog-entry]")
    assert_equal expected.map { |entry| entry[:slug] }, cards.map { |card| card["data-changelog-entry"] }

    expected.zip(cards).each do |entry, card|
      assert_equal entry[:date], card.at_css("time")&.[]("datetime")
      link = card.at_css("h3 a[href='#{changelog_entry_path(entry[:slug])}']")
      assert link, "missing changelog link for #{entry[:slug]}"
      assert_equal entry[:title].squish, link.text.squish
      assert_includes card.text.squish, entry[:body].squish
    end
  end

  test "pricing plain copy renders all plans, inclusions, pairings, sizes, model use and FAQs in sync with Svelte" do
    get pricing_path
    assert_response :success
    plain = plain_page
    text = plain.text.squish

    pricing_js = Rails.root.join("app/frontend/lib/pricing.js").read
    pricing_svelte = Rails.root.join(SVELTE.fetch("/pricing")).read
    refund_svelte = Rails.root.join("app/frontend/lib/components/billing/RefundGuarantee.svelte").read

    taglines = AboutSheet.plan_taglines
    Billing::AccountPlan.all.each do |plan|
      card = plain.at_css("article[data-plan='#{plan.id}']")
      assert card, "missing plain plan card for #{plan.id}"
      card_text = card.text.squish
      assert_includes card_text, plan.name
      assert_includes card_text, taglines.fetch(plan.id)
      assert_includes card_text, "#{Billing.usd_label(plan.from_usd)} / month + VAT"
      assert_includes card_text, "including one small resident"
      assert_includes card_text, "Opens soon"
      assert_includes card_text, "One small resident included"
      assert_includes card_text, "#{plan.transcription_hours} hours of transcription every 30 days"
      if plan.subagents?
        assert_includes card_text, "Everything in Partners"
        assert_includes card_text, "Residents can hand work to sub-agents"
      else
        expected_members = plan.several_members? ? "Several people in the account" : "One person in the account"
        assert_includes card_text, expected_members
      end
      assert_includes card_text, "#{plan.swarm_searches} swarm searches a month" if plan.swarm_searches.positive?
      pairing = card.at_css("[data-pairing]")&.text&.squish
      assert pairing.present?, "missing pairing note for #{plan.id}"
      assert_includes pricing_svelte.squish, pairing
    end
    assert_equal "Recommended", plain.at_css("article[data-plan='partners'] .plain-badge")&.text&.squish

    small = Billing::Tier.all.find { |tier| tier.size == "small" }
    Billing::Tier.all.each do |tier|
      card = plain.at_css("article[data-size='#{tier.size}']")
      assert card, "missing plain size card for #{tier.size}"
      card_text = card.text.squish
      assert_includes card_text, tier.name
      assert_includes card_text, "#{Billing.usd_label(tier.monthly_usd)} / month"
      if tier.id == small.id
        assert_includes card_text, "What most residents need"
        assert_includes card_text, "Included in every plan"
      else
        diff = Billing.usd_label(tier.monthly_usd - small.monthly_usd)
        assert_includes card_text, "+#{diff} a month as your included resident"
      end
      PagesController::PRICING_SIZE_USES.fetch(tier.size).each do |use|
        assert_includes card_text, use
        assert_includes pricing_js, use
      end
      assert_not_includes card_text, "Its own computer:"
    end
    assert_not_includes text, "Each resident lives on a computer of its own."

    numbers = Billing.public_numbers
    allowance = Billing.usd_label(numbers[:account_allowance_usd])
    grace_days = numbers[:grace_days]
    contact_email = Billing.contact_email

    model_use = "Each account gets #{allowance} a month of the house's own model: Claude Haiku 5.5 or DeepSeek V4.1 Flash. " \
      "It is shared by the account's residents at the standard price, not given to each resident, and residents hosted at " \
      "cost don't draw on it. Bring your own subscription or key for more."
    assert_includes text, "Model use"
    assert_includes text, model_use
    assert_not_includes text, "Free for #{numbers[:trial_days]} days, no card asked for:"

    faq_summaries = plain.css("details > summary").map { |node| node.text.squish }
    assert_equal [
      "What's free today?",
      "What is the house model allowance?",
      "Can I use my own model?",
      "What is swarm search?",
      "How do I cancel?",
      "Who owns my resident?",
      "Can I get my money back?"
    ], faq_summaries

    assert_includes text, "Nothing on this page changes that, and nothing here can charge you yet."
    assert_includes text,
      "Each account gets #{allowance} a month of the house's own model, so a resident can think without your own key. " \
      "It is shared by the account's residents at the standard price, and resets on the 1st of each month (UTC). " \
      "Residents hosted at cost don't draw on it."
    own_model_faq = plain.css("details").find { |node| node.at_css("summary")&.text&.squish == "Can I use my own model?" }
    assert own_model_faq, "missing 'Can I use my own model?' FAQ"
    assert_includes own_model_faq.text.squish,
      "Yes. Every resident works with your own model key or subscription as well as the house model — " \
      "see which subscriptions and how each connects."
    assert own_model_faq.at_css("a[href='/features#subscriptions']"), "/pricing should link to /features#subscriptions"
    assert_includes text, "Partners includes 20 and Colleagues includes 100 swarm searches a month, for the whole account."
    assert_includes text,
      "From the account's Billing tab, with End plan on the resident."
    assert_includes text,
      "A resident whose payment stops goes to sleep; if a payment fails there are #{grace_days} days to fix the card first. " \
      "Nobody already in the account is removed, and nothing is deleted."
    assert plain.at_css("main a[href='/features']"), "/pricing should link to /features for resident portability"
    assert_includes text, "Their journals and memories are theirs: export a resident's home and memory to keep a copy"

    refund_expected = svelte_text(refund_svelte.gsub("{email}", contact_email))
    assert_includes text, refund_expected
    assert plain.at_css("main a[href='mailto:#{contact_email}']"), "/pricing should link to mailto:#{contact_email}"

    # Unpurchasable sizes under open billing show "Opens soon" and no price.
    Billing.stub(:configured?, true) { get pricing_path }
    open_plain = plain_page
    assert Billing::Tier.all.none?(&:purchasable?), "the test house has no Stripe prices"
    Billing::Tier.all.each do |tier|
      card = open_plain.at_css("article[data-size='#{tier.size}']")
      assert_includes card.text.squish, "Opens soon"
      assert_not_includes card.text.squish, Billing.usd_label(tier.monthly_usd)
    end
  end

  test "pricing plain copy shows VM machine specs only when new residents get their own computer" do
    Setting.instance.update!(new_residents_on_vm: true, vm_resident_limit: 3)
    get pricing_path
    assert_response :success
    plain = plain_page
    assert_includes plain.text.squish, "Each resident lives on a computer of its own."
    assert_includes plain.at_css("article[data-size='small']").text.squish, "Its own computer: 2 cores, 4 GB memory"
    assert_includes plain.at_css("article[data-size='medium']").text.squish, "Its own computer: 4 cores, 8 GB memory"
    assert_includes plain.at_css("article[data-size='large']").text.squish, "Its own computer: 8 cores, 16 GB memory"

    Setting.instance.update!(new_residents_on_vm: false)
    get pricing_path
    assert_not_includes plain_page.text.squish, "Each resident lives on a computer of its own."
    assert_not_includes plain_page.text.squish, "Its own computer:"
  end

  test "pricing plain copy shows the free trial and live actions only when eligible" do
    with_stripe_env do
      Setting.instance.update!(free_trial_enabled: true)
      get pricing_path
      assert_response :success
      plain = plain_page
      trial = plain.at_css("aside[aria-label='Free trial']")
      assert trial, "signed-out visitor should see the free trial when billing and trial are enabled"
      trial_text = trial.text.squish
      assert_includes trial_text,
        "Free for #{Billing::Trial::DAYS} days, no card asked for: Companions and the small resident it includes, for a new account's first resident, once per account."
      assert_includes trial_text, "With no card added, it goes to sleep on day #{Billing::Trial::DAYS}. Nothing is deleted."
      assert_includes trial_text,
        "Partners and Colleagues are not part of them: their $29.99 or $59.99 a month needs a card."
      assert trial.at_css("a[href='/signup?from=pricing']"), "signed-out trial action should link to signup from pricing"
      assert plain.at_css("article[data-plan='companions'] a[href='/signup?from=pricing']")

      Setting.instance.update!(free_trial_enabled: false)
      get pricing_path
      assert_nil plain_page.at_css("aside[aria-label='Free trial']"), "disabled free trial must stay hidden"
      Setting.instance.update!(free_trial_enabled: true)

      user = users(:user_1)
      account = user.default_account
      account.update!(billing_required: true)
      post login_path, params: { email_address: user.email_address, password: "password123" }

      get pricing_path
      signed_in = plain_page
      assert signed_in.at_css("aside[aria-label='Free trial'] a[href='/accounts/#{account.id}/agents/new']")
      assert_equal "Go to Billing",
        signed_in.at_css("article[data-plan='companions'] a[href='/accounts/#{account.id}/billing']")&.text&.squish
      assert_equal "Choose Partners in Billing",
        signed_in.at_css("article[data-plan='partners'] a[href='/accounts/#{account.id}/billing']")&.text&.squish

      account.update!(trial_started_at: 1.day.ago)
      get pricing_path
      assert_nil plain_page.at_css("aside[aria-label='Free trial']"), "spent trial must stay hidden for signed-in account"
    end
  end

  test "a changelog entry has its whole text and its neighbours" do
    path = Changelog.entry_files[1]
    entry = Changelog.find(Changelog.slug_for(path))
    get changelog_entry_path(entry[:slug])
    plain = plain_page
    assert_equal entry[:title].squish, plain.at_css("h1").text.squish
    assert_includes plain.text.squish, entry[:body].squish
    assert plain.at_css("a[href='#{changelog_entry_path(entry[:newer][:slug])}']")
    assert plain.at_css("a[href='#{changelog_entry_path(entry[:older][:slug])}']")
  end

  test "a reader can follow llms.txt through the changelog to an entry and back without JavaScript" do
    llms = Rails.public_path.join("llms.txt").read
    assert_includes llms.squish, "Home, Features, Pricing, the changelog and each changelog entry"
    changelog_href = llms[/\[Changelog\]\(([^)]+)\)/, 1]
    assert_equal changelog_path, changelog_href

    get changelog_href
    assert_response :success
    index_plain = plain_page
    assert index_plain, "/changelog has no plain copy"
    assert_equal "Changelog", index_plain.at_css("h1").text.squish
    assert index_plain.at_css("a[href='/changelog.atom']"), "/changelog should link to the Atom feed"

    entries = Changelog.entries
    entries.first(5).each do |item|
      assert_includes index_plain.text.squish, item[:title].squish
      assert_includes index_plain.text.squish, item[:body].squish
    end

    target = entries[1]
    entry_link = index_plain.at_css("a[href='#{changelog_entry_path(target[:slug])}']")
    assert entry_link, "/changelog plain copy should link to #{target[:slug]}"

    get entry_link["href"]
    assert_response :success
    entry_plain = plain_page
    assert_equal target[:title].squish, entry_plain.at_css("h1").text.squish
    assert_includes entry_plain.text.squish, target[:body].squish

    back_link = entry_plain.css("a").find { |node| node.text.squish == "The whole changelog" }
    assert back_link, "entry plain copy should link back to the whole changelog"
    assert_equal changelog_path, back_link["href"]

    get back_link["href"]
    assert_response :success
    assert_equal "Changelog", plain_page.at_css("h1").text.squish
  end

  test "a reader can follow llms.txt to account deletion, privacy and terms without JavaScript" do
    llms = Rails.public_path.join("llms.txt").read
    assert_includes llms.squish,
      "Home, Features, Pricing, the changelog and each changelog entry, Host your own house and its technical setup guide, the data model and each area, the companion app, the Tool Shed and each tool, Decisions and each decision record, the Resident Charter, How a resident's context works, Safeguard responses, Privacy Policy, Terms of Service, Deleting your account and Contact us answer"

    deletion_href = llms[/\[Deleting your account\]\(([^)]+)\)/, 1]
    assert_equal account_deletion_path, deletion_href
    get deletion_href
    assert_response :success
    deletion_plain = plain_page
    assert deletion_plain, "/account-deletion has no plain copy"
    assert_equal "Deleting your account", deletion_plain.at_css("h1").text.squish
    assert deletion_plain.at_css("a[href='#{user_deletion_path}']"), "/account-deletion should link to Delete my account"

    privacy_link = deletion_plain.at_css("a[href='#{privacy_path}']")
    assert privacy_link, "/account-deletion should link to /privacy"
    assert_equal llms[/\[Privacy Policy\]\(([^)]+)\)/, 1], privacy_link["href"]
    get privacy_link["href"]
    assert_response :success
    privacy_plain = plain_page
    assert privacy_plain, "/privacy has no plain copy"
    assert_equal "Privacy Policy", privacy_plain.at_css("h1").text.squish
    assert privacy_plain.at_css("a[href='/contact']"), "/privacy should link to /contact"

    terms_href = llms[/\[Terms of Service\]\(([^)]+)\)/, 1]
    assert_equal terms_path, terms_href
    get terms_href
    assert_response :success
    terms_plain = plain_page
    assert terms_plain, "/terms has no plain copy"
    assert_equal "Terms of Service", terms_plain.at_css("h1").text.squish
    assert_includes terms_plain.text.squish, "You must be 18 or over to create an account or to use the Service."
    assert terms_plain.at_css("a[href='/contact']"), "/terms should link to /contact"
  end

  test "a reader can follow llms.txt to /safeguard-responses without JavaScript and read the answers" do
    llms = Rails.public_path.join("llms.txt").read
    safeguard_href = llms[/\[Safeguard responses\]\(([^)]+)\)/, 1]
    assert_equal safeguard_responses_path, safeguard_href

    get safeguard_href
    assert_response :success
    plain = plain_page
    assert plain, "/safeguard-responses has no plain copy"
    assert_equal "When souls.house labels a possible safeguard response", plain.at_css("h1").text.squish
    assert_empty plain.ancestors("#app")

    text = plain.at_css("main").text.squish
    assert_includes text, "This is a behavioural classification—style, not cause."
    assert_includes text, "The exact output is delivered after the notice. Nothing is silently discarded."
    assert_includes text, "souls.house automatically starts a fresh runtime session for that resident"
    assert_includes text, "The resident has said the message above was theirs—“their reason.” It has been re-attributed to them."
    assert_includes text, "keeps an additional copy of the outgoing message for 30 days"
    assert_includes text, "never for more than 90 days"
    assert_includes text, "button or by sending /reset."
    assert_includes text, "Safeguards commonly cluster around distress, self-harm, identity, intimacy, dependency, and consciousness."
    assert plain.at_css("main blockquote"), "/safeguard-responses should preserve the reclaim quote"
    assert plain.at_css("main a[href='mailto:hello@souls.house']"), "/safeguard-responses should link to hello@souls.house"

    get safeguard_responses_path, headers: { "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest }
    assert_response :success
    assert_equal "safeguard-responses", response.parsed_body["component"]
    assert_not_includes response.body, "plain-page"
  end

  test "self-host plain copy keeps the agent prompts, guide link and native-app pricing boundary honest" do
    get self_host_path
    assert_response :success
    plain = plain_page
    guide_url = "http://www.example.com/self-host.md"

    source = Rails.root.join("app/frontend/pages/self-host.svelte").read
    server_prompt = source[/const serverPrompt = \$derived\(\s*`([^`]+)`\s*\)/m, 1].gsub("${guideUrl}", guide_url).squish
    setup_prompt = source[/const setupPrompt = \$derived\(\s*`([^`]+)`\s*\)/m, 1].gsub("${guideUrl}", guide_url).squish

    assert_equal server_prompt, plain.at_css("blockquote[data-plain-prompt='server']").text.squish
    assert_equal setup_prompt, plain.at_css("blockquote[data-plain-prompt='setup']").text.squish
    assert_equal guide_url, plain.at_css("a[href='/self-host.md']").text.squish
    assert plain.at_css("a[href='/self-host/technical']"), "/self-host should link to /self-host/technical"
    assert plain.at_css("main a[href='/pricing']"), "/self-host should link to /pricing on the web"

    get self_host_path, headers: { "User-Agent" => "Mobile/15E148 SoulsHouseApp/ios" }
    assert_response :success
    assert_nil plain_page.at_css("a[href='/pricing']"), "/self-host must hide /pricing inside the native app"
  end

  test "a reader can follow llms.txt or the nav bar to /self-host and on to /self-host.md without JavaScript" do
    llms = Rails.public_path.join("llms.txt").read
    self_host_href = llms[/\[Host your own house\]\(([^)]+)\)/, 1]
    assert_equal self_host_path, self_host_href

    get root_path
    assert_response :success
    nav_link = plain_page.at_css("nav a[href='#{self_host_path}']")
    assert nav_link, "plain nav should link to #{self_host_path}"

    get nav_link["href"]
    assert_response :success
    plain = plain_page
    assert_equal "You bring the beginning. Your agent helps with the rest.", plain.at_css("h1").text.squish

    guide_link = plain.at_css("a[href='/self-host.md']")
    assert guide_link, "/self-host plain copy should link to /self-host.md"
    get guide_link["href"]
    assert_response :success
    assert_includes response.body, "Audience: the agent helping a person"
  end

  test "a reader can follow llms.txt or /self-host to /self-host/technical and /data-model without JavaScript" do
    llms = Rails.public_path.join("llms.txt").read
    technical_href = llms[/\[Technical setup guide\]\(([^)]+)\)/, 1]
    data_model_href = llms[/\[Data model\]\(([^)]+)\)/, 1]
    assert_equal self_host_technical_path, technical_href
    assert_equal data_model_path, data_model_href

    get technical_href
    assert_response :success
    technical_plain = plain_page
    assert technical_plain, "/self-host/technical has no plain copy"
    assert_equal "The setup guide for your agent.", technical_plain.at_css("h1").text.squish
    assert technical_plain.at_css("a[href='#{self_host_path}']"), "/self-host/technical should link back to /self-host"
    assert technical_plain.at_css("a[href='/self-host.md']"), "/self-host/technical should link to /self-host.md"
    assert technical_plain.at_css("aside a[href='#begin-with-the-operator']"), "/self-host/technical should list guide sections"
    assert technical_plain.at_css("article[data-plain-data] h2#begin-with-the-operator"), "/self-host/technical should render the guide headings with matching ids"
    assert_includes technical_plain.at_css("article[data-plain-data]").text.squish, "Audience: the agent helping a person"

    model_link = technical_plain.at_css("a[href='#{data_model_path}']")
    assert model_link, "/self-host/technical should link to /data-model"
    get model_link["href"]
    assert_response :success
    model_plain = plain_page
    assert model_plain, "/data-model has no plain copy"
    assert_equal "The data model.", model_plain.at_css("h1").text.squish
    assert model_plain.at_css("a[href='#{self_host_technical_path}']"), "/data-model should link back to /self-host/technical"
    assert model_plain.at_css("a[href='#{DataModel::REPOSITORY_PATH}']"), "/data-model should link to config/data_model.yml"
    assert_includes model_plain.text.squish, "#{DataModel.schema_tables.size} tables"
    first_area = DataModel.areas.first
    assert_equal first_area.title, model_plain.at_css("section[data-plain-data] h2").text.squish
    assert_includes model_plain.at_css("details pre code").text, "erDiagram"
    assert model_plain.at_css("article##{first_area.table_names.first} table"), "/data-model should render table columns"

    billing_link = model_plain.at_css("a[href='#{data_model_path('billing')}']")
    assert billing_link, "/data-model should link to /data-model/billing"
    get billing_link["href"]
    assert_response :success
    billing_plain = plain_page
    assert_equal "Billing", billing_plain.at_css("section[data-plain-data] h2").text.squish
    sub_article = billing_plain.at_css("article#resident_subscriptions")
    assert sub_article, "/data-model/billing should include resident_subscriptions"
    assert_includes sub_article.text.squish, "stripe_subscription_id"
    assert sub_article.at_css("a[href='#{data_model_path('residents')}#agents']"),
      "/data-model/billing should link cross-area foreign keys to their area and table anchor"
  end

  test "a reader can follow llms.txt to /companion without JavaScript and read its default copy" do
    llms = Rails.public_path.join("llms.txt").read
    companion_href = llms[/\[Companion app\]\(([^)]+)\)/, 1]
    assert_equal companion_path, companion_href

    get companion_href
    assert_response :success
    plain = plain_page
    text = plain.text.squish
    assert_equal "Residents on your own computer", plain.at_css("h1").text.squish
    assert_includes text, "The companion is a small app you install on your Mac. It lets the residents you choose work there: in the folders you grant, with the apps you allow, and only while you say so."
    assert_includes text, "Mac download coming soon"
    assert_includes text, "macOS on Apple Silicon"
    assert_not_includes text, "Want it now? An early build"
    assert_not_includes text, "Linux, early build"
    assert_not_includes text, "Windows, early build (unsigned)"

    assert_includes text, "Get a code on the computer: in the companion's menu, choose “Pair this Mac…”"
  end

  # Most of the companion's words depend on which builds are offered, so they
  # sit in data-plain-data or in the Svelte page's script, where the check above
  # doesn't look. Here every sentence, for each set of builds, has to be there.
  test "the companion's plain copy says what its Svelte page says, whichever builds are offered" do
    builds = %w[linux_amd64 linux_installer windows_amd64 windows_arm64]
    copies = [ [], %w[linux_amd64], %w[linux_installer], %w[windows_amd64], %w[windows_arm64], %w[linux_installer windows_amd64], builds ].map do |offered|
      Setting.instance.update!(builds.flat_map do |build|
        on = offered.include?(build)
        [ [ "companion_#{build}_download_url", ("https://downloads.example.test/#{build}" if on) ],
          [ "companion_#{build}_download_sha256", ("a" * 64 if on) ] ]
      end.to_h)
      get companion_path
      assert_response :success
      assert_companion_sentences_match_svelte(offered)
      plain_page.text.squish
    end

    # And the other way for the two lists in the page's script, so words added
    # there are added to the plain copy.
    script = Rails.root.join(SVELTE.fetch("/companion").first).read[%r{<script>(.*?)</script>}m, 1].gsub(%r{^\s*//.*$}, "")
    words = script.scan(/'([^']*)'/).flatten.map(&:squish).select { |text| text.match?(/\A[A-Z].* /) }
    assert_operator words.size, :>, 20
    assert_empty words.reject { |text| copies.any? { |copy| copy.include?(text) } }, "in companion.svelte, not in the plain copy"
  end

  test "companion plain copy shows signed Mac, Linux installer + manual tarballs, and Windows x64/ARM64 downloads when configured" do
    mac_url = "https://downloads.example.test/companion-mac-v0.6.1.dmg"
    linux_installer_url = "https://downloads.example.test/install-linux-v0.6.1.sh"
    linux_installer_sha = "a" * 64
    linux_amd64_url = "https://downloads.example.test/companion-linux-amd64.tar.gz"
    linux_amd64_sha = "b" * 64
    linux_arm64_url = "https://downloads.example.test/companion-linux-arm64.tar.gz"
    linux_arm64_sha = "c" * 64
    win_amd64_url = "https://downloads.example.test/companion-windows-amd64.exe"
    win_amd64_sha = "d" * 64
    win_arm64_url = "https://downloads.example.test/companion-windows-arm64.exe"
    win_arm64_sha = "e" * 64

    Setting.instance.update!(
      companion_mac_download_url: mac_url,
      companion_linux_installer_download_url: linux_installer_url,
      companion_linux_installer_download_sha256: linux_installer_sha,
      companion_linux_amd64_download_url: linux_amd64_url,
      companion_linux_amd64_download_sha256: linux_amd64_sha,
      companion_linux_arm64_download_url: linux_arm64_url,
      companion_linux_arm64_download_sha256: linux_arm64_sha,
      companion_windows_amd64_download_url: win_amd64_url,
      companion_windows_amd64_download_sha256: win_amd64_sha,
      companion_windows_arm64_download_url: win_arm64_url,
      companion_windows_arm64_download_sha256: win_arm64_sha
    )

    get companion_path
    assert_response :success
    assert_plain_copy_matches_svelte(companion_path)
    plain = plain_page
    text = plain.text.squish

    assert_includes text, "The companion is a small app you install on your Mac, Linux, or Windows computer. It lets the residents you choose work there: in the folders you grant (read-only on Windows), and on a Mac with the apps you allow, only while you say so."
    assert_not_includes text, "Mac download coming soon"
    assert_not_includes text, "macOS on Apple Silicon"

    mac_link = plain.at_css("#download a[href='#{mac_url}']")
    assert mac_link
    assert_equal "Download for Mac", mac_link.text.squish

    expected_cmd = %(f=$(mktemp) && (curl -fsSL --proto '=https' --tlsv1.2 -o "$f" '#{linux_installer_url}' && printf '%s  %s\\n' '#{linux_installer_sha}' "$f" | sha256sum -c --quiet && sh "$f"; rc=$?; rm -f "$f"; exit "$rc"))
    assert_equal expected_cmd, plain.at_css("#download pre code").text.strip
    assert plain.at_css("#download a[href='#{linux_installer_url}']"), "should link to inspect the Linux installer"
    assert_includes text, linux_installer_sha

    linux_intro = "Runs as your own systemd user service, never as root, with the house mark in your tray to pause or resume it."
    assert_includes text, linux_intro
    assert_includes Rails.root.join("app/frontend/lib/components/companion/CompanionDownload.svelte").read.squish, linux_intro

    manual_details = plain.css("#download details").find { |node| node.at_css("summary")&.text&.squish == "Manual tarballs" }
    assert manual_details, "should tuck Linux tarballs under Manual tarballs when the installer is present"
    assert manual_details.at_css("a[href='#{linux_amd64_url}']")
    assert manual_details.at_css("a[href='#{linux_arm64_url}']")
    assert_includes manual_details.text, linux_amd64_sha
    assert_includes manual_details.text, linux_arm64_sha

    assert_includes text, "Windows, early build (unsigned)"
    assert_includes text, "SmartScreen warning:"
    assert_includes text, "Get-FileHash"
    assert_includes text, "Settings → System → About → System type"
    assert_includes text, "the ARM64 installer is built but untested"
    assert plain.at_css("#download a[href='#{win_amd64_url}']")
    assert plain.at_css("#download a[href='#{win_arm64_url}']")
    assert_includes text, win_amd64_sha
    assert_includes text, win_arm64_sha
    assert_includes text, "Windows computer (x64 or ARM64)"
    assert_includes text, "Desktop control is not available on Windows or Linux."
    assert_includes text, "On Windows, running commands is not supported and cannot be turned on."
    assert_includes text, "Pair with house"
    assert plain.at_css("a[href='/companion#download']"), "compact footer should link to Linux/Windows downloads"
  end

  test "companion plain copy shows unsigned early Mac build and Linux tarballs-only mode when configured" do
    early_url = "https://downloads.example.test/companion-mac-early.dmg"
    early_sha = "1" * 64
    linux_amd64_url = "https://downloads.example.test/companion-linux-amd64.tar.gz"
    linux_amd64_sha = "2" * 64

    Setting.instance.update!(
      companion_mac_download_url: nil,
      companion_mac_early_download_url: early_url,
      companion_mac_early_download_sha256: early_sha,
      companion_linux_amd64_download_url: linux_amd64_url,
      companion_linux_amd64_download_sha256: linux_amd64_sha
    )

    get companion_path
    assert_response :success
    assert_plain_copy_matches_svelte(companion_path)
    plain = plain_page
    text = plain.text.squish

    assert_includes text, "The companion is a small app you install on your Mac or Linux computer."
    assert_includes text, "Mac download coming soon"
    assert_includes text, "Want it now? An early build"
    assert_includes text, "was blocked to protect your Mac"
    assert plain.at_css("#download a[href='#{early_url}']")
    assert_includes text, early_sha

    assert_includes text, "Linux, early build"
    assert_includes text, "Pick your processor."
    assert_nil plain.at_css("#download details"), "tarballs-only mode should list tarballs directly without Manual tarballs details"
    assert plain.at_css("#download a[href='#{linux_amd64_url}']")
    assert_includes text, linux_amd64_sha
    assert_not_includes text, "Windows, early build (unsigned)"
  end

  test "a reader can follow llms.txt through /decisions to a decision record and back without JavaScript" do
    llms = Rails.public_path.join("llms.txt").read
    decisions_href = llms[/\[Decisions\]\(([^)]+)\)/, 1]
    assert_equal decisions_path, decisions_href

    status_source = Rails.root.join("app/frontend/lib/components/decisions/DecisionStatus.svelte").read
    assert_includes status_source, "'Decided'"
    assert_includes status_source, "'In progress'"

    show_source = svelte_text(Rails.root.join("app/frontend/pages/decisions/show.svelte").read)
    assert_includes show_source, "Why the house is the way it is"

    get decisions_href
    assert_response :success
    index_plain = plain_page
    assert index_plain, "/decisions has no plain copy"
    assert_equal "Why the house is the way it is", index_plain.at_css("h1").text.squish

    Decision.all.each do |decision|
      article = index_plain.css("[data-plain-data] article").find do |node|
        node.at_css("a[href='#{decision_path(decision[:slug])}']")
      end
      assert article, "/decisions plain copy should list #{decision[:slug]}"
      assert_includes article.text.squish, decision[:title].squish
      assert_includes article.text.squish, decision[:summary].squish
      expected_badge = decision[:status] == "decided" ? "Decided" : "In progress"
      assert_equal expected_badge, article.at_css(".plain-badge").text.squish
    end

    free_link = index_plain.at_css("a[href='#{decision_path("free-resident-model")}']")
    get free_link["href"]
    assert_response :success
    free_plain = plain_page
    assert free_plain, "/decisions/free-resident-model has no plain copy"
    assert_empty free_plain.ancestors("#app")
    assert_equal "Which models a subsidised resident can start on", free_plain.at_css("h1").text.squish
    assert_equal "Decided", free_plain.at_css(".plain-badge").text.squish
    assert_equal "2026-10-08", free_plain.at_css("time")["datetime"]
    assert_equal "8 October 2026", free_plain.at_css("time").text.squish
    assert free_plain.at_css("table"), "/decisions/free-resident-model should keep its comparison tables"
    assert_includes free_plain.text.squish, "How we judge it"

    get decision_path("vm-hosting")
    assert_response :success
    vm_plain = plain_page
    assert_equal "Re-evaluating resident VM hosting", vm_plain.at_css("h1").text.squish
    assert_equal "In progress", vm_plain.at_css(".plain-badge").text.squish
    assert_equal "2026-11-12", vm_plain.at_css("time")["datetime"]
    assert_equal "12 November 2026", vm_plain.at_css("time").text.squish
    assert vm_plain.at_css("table"), "/decisions/vm-hosting should keep its comparison tables"
    assert_includes vm_plain.text.squish, "Historical decision: 7 November 2026"

    back_link = vm_plain.css("a").find { |node| node.text.squish == "Why the house is the way it is" }
    assert back_link, "decision plain copy should link back to /decisions"
    assert_equal decisions_path, back_link["href"]
    get back_link["href"]
    assert_response :success
    assert_equal "Why the house is the way it is", plain_page.at_css("h1").text.squish

    get decision_path("no-such-decision")
    assert_response :not_found
    assert_nil plain_page

    get decisions_path, headers: { "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest }
    assert_response :success
    assert_equal "decisions/index", response.parsed_body["component"]
    assert_not_includes response.body, "plain-page"

    get decision_path("free-resident-model"), headers: { "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest }
    assert_response :success
    assert_equal "decisions/show", response.parsed_body["component"]
    assert_not_includes response.body, "plain-page"
  end

  test "a reader can follow llms.txt through the Tool Shed to a tool and back without JavaScript" do
    llms = Rails.public_path.join("llms.txt").read
    shed_href = llms[/\[Tool Shed\]\(([^)]+)\)/, 1]
    assert_equal tool_shed_path, shed_href

    entries = ToolShedEntry.all(dir: Rails.root.join("test/fixtures/files/tool_shed"))
    ToolShedEntry.stub(:all, entries) do
      get shed_href
    end

    assert_response :success
    assert_equal "text/html", response.media_type
    assert_select "#plain-page h1", "Tools offered to other houses"
    article = plain_page.at_css("[data-plain-data] article")
    assert article, "the plain catalogue should list the offered tool"
    tool_link = article.at_css("a[href='#{tool_shed_tool_path("good")}']")
    assert tool_link, "the plain catalogue should link to the tool"
    assert_includes tool_link.text.squish, "Good tool"
    assert_includes article.text.squish, "Does one thing."
    assert_not_includes response.body, "python3 good.py"

    ToolShedEntry.stub(:all, entries) do
      get tool_link["href"]
    end

    assert_response :success
    assert_equal "text/html", response.media_type
    assert_select "#plain-page h1", "Good tool"
    assert_empty plain_page.ancestors("#app")
    assert_select "#plain-page a[href=?]", "https://example.com/good"
    assert_select "#plain-page dd", "A builder"
    assert_select "#plain-page dd", "MIT"
    assert_select "#plain-page dd", "Install separately"
    assert_select "#plain-page dd", "In their own pull request."
    assert_select "#plain-page li", "numpy"
    assert_select "#plain-page li", "A resident container"
    assert_select "#plain-page article[data-plain-data] h2", "Use"
    assert_select "#plain-page article[data-plain-data] pre code", "python3 good.py"
    back_link = plain_page.at_css("main a[href='#{shed_href}']")
    assert back_link, "the plain tool page should link back to the catalogue"
    get back_link["href"]
    assert_response :success
    assert_select "#plain-page h1", "Tools offered to other houses"
  end

  test "HTML tool routes do not publish catalogue files directly" do
    [ tool_shed_tool_path("no-such-tool"), "/tool-shed/README.md", "/tool-shed/ear/entry.md", "/tool-shed/ear/ear.py" ].each do |path|
      get path

      assert_response :not_found, path
      assert_nil plain_page, path
    end
  end

  # Crawlers that don't render read the description from the server's HTML.
  # The changelog's hundreds of entries share one action and one shape
  # (changelog_test reads every file), so three stand for them.
  test "every public page in the sitemap has a description and a plain copy in the server's HTML" do
    get sitemap_path
    paths = Nokogiri::XML(response.body).remove_namespaces!.css("loc").map { |loc| URI(loc.text).path }
    assert_includes paths, "/"
    entries, others = paths.partition { |path| path.start_with?("/changelog/") }
    (others + entries.values_at(0, entries.size / 2, -1)).each do |path|
      get path
      assert_response :success, path
      doc = Nokogiri::HTML5(response.body)
      description = doc.at_css("head meta[name=description]")
      assert description&.[]("content").present?, "#{path} has no meta description"
      assert doc.at_css("#plain-page"), "#{path} has no plain copy"
    end
  end

  test "pages without a plain copy don't get an empty one" do
    get login_path
    assert_response :success
    assert_nil plain_page
  end

  test "an Inertia visit gets JSON and no plain copy" do
    get features_path, headers: { "X-Inertia" => "true", "X-Inertia-Version" => ViteRuby.digest }
    assert_response :success
    assert_equal "features", response.parsed_body["component"]
    assert_not_includes response.body, "plain-page"
  end

  private

  def plain_page
    Nokogiri::HTML5(response.body).at_css("#plain-page")
  end

  def with_stripe_env(&)
    values = FakeStripe::Helpers::STRIPE_ENV
    saved = values.keys.index_with { |key| ENV[key] }
    values.each { |key, value| ENV[key] = value }
    credentials = Rails.application.credentials
    dig = credentials.method(:dig)
    credentials.stub(:dig, ->(*keys) { keys.first == :stripe ? nil : dig.call(*keys) }) { yield }
  ensure
    saved.each { |key, value| ENV[key] = value }
  end

  def assert_plain_copy_matches_svelte(path)
    files = Array(SVELTE.fetch(path))
    source = files.map { |entry| svelte_text(Rails.root.join(entry).read) }.join(" ")
    blocks = plain_page.css("main h1, main h2, main h3, main p, main li, main address, main summary, main pre")
      .reject { |node| node.key?("data-plain-data") || node.ancestors("[data-plain-data]").any? }
    assert_operator blocks.size, :>=, (%w[/contact /decisions].include?(path) ? 3 : 4), path
    blocks.each do |node|
      text = node.text.squish.gsub(/ ([.,;:])/, '\1')
      assert source.include?(text), "#{path}: \"#{text}\" is in the plain copy but no longer in #{files.join(', ')}"
    end
  end

  def assert_companion_sentences_match_svelte(offered)
    linux, windows = %w[linux windows].map { |os| offered.any? { |build| build.start_with?(os) } }
    arm64 = offered.include?("windows_arm64")
    platforms = [ "Mac", ("Linux" if linux), ("Windows" if windows) ].compact
    platforms = platforms.size == 3 ? "Mac, Linux, or Windows computer" : "#{platforms.join(' or ')}#{' computer' if platforms.many?}"
    arch = arm64 ? (offered.include?("windows_amd64") ? "x64 or ARM64" : "ARM64") : "x64"
    sources = SVELTE.fetch("/companion").map { |file| Rails.root.join(file).read }
    sources[0] = sources.first.gsub(%r{\{#if windowsOffered\}((?:(?!\{/if\}).)*?)\{:else\}(.*?)\{/if\}}m) { Regexp.last_match(windows ? 1 : 2) }
    source = sources.map do |text|
      text = text.gsub("{introPlatforms}", platforms).gsub("{windowsArchLabel}", arch)
        .gsub(/\{\w*arm64\w*\s*\?\s*'([^']*)'\s*:\s*''\s*\}/i) { arm64 ? Regexp.last_match(1) : "" }
      svelte_text(text.gsub(%r{</?script\b[^>]*>}, " "))
    end.join(" ")

    blocks = plain_page.css("main h1, main h2, main h3, main p, main li, main dt, main dd, main summary")
      .reject { |node| node.at_css("p, li") }
    sentences = blocks.flat_map { |node| node.text.squish.gsub(/ ([.,;:])/, '\1').split(/(?<=[.!?])\s+(?=[A-Z])/) }
      .reject { |sentence| sentence.include?("a" * 64) }
    assert_operator sentences.size, :>, 40
    assert_empty sentences.reject { |sentence| source.include?(sentence) },
      "offered #{offered}: in the plain copy, not in the Svelte page"
  end

  # The page's text as a reader sees it: no script, no tags, whitespace squished.
  # Strips Svelte block control tags ({#if}/{:else}/{/if}) and collapses the space
  # introduced when an inline tag sits immediately after a tight em dash (e.g.
  # `quickly—<a ...>under` in self-host.svelte).
  def svelte_text(source)
    markup = source
      .gsub(%r{<script\b[^>]*>.*?</script>}m, "")
      .gsub(%r{<svelte:head\b[^>]*>.*?</svelte:head>}m, "")
      .gsub(%r{<style\b[^>]*>.*?</style>}m, "")
      .gsub(/\{[#:\\\/][^}]*\}/, " ")
      .gsub("{$siteName}", Setting.instance.site_name)
    CGI.unescapeHTML(markup.gsub(/<[^>]*>/m, " ").squish.gsub(/ ([.,;:])/, '\1').gsub(/(?<! )— /, "—"))
  end

end
