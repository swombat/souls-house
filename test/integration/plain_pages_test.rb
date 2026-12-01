require "test_helper"

# The public pages answer with their words in plain HTML beside Inertia's root,
# for readers that don't run JavaScript (layouts/_plain_page).
class PlainPagesTest < ActionDispatch::IntegrationTest

  SVELTE = {
    "/" => "app/frontend/pages/home.svelte",
    "/features" => "app/frontend/pages/features.svelte",
    "/pricing" => "app/frontend/pages/pricing.svelte"
  }.freeze

  test "home, features and pricing have their words outside data-page" do
    { "/" => "Your AI friends belong with you, not to a company.",
      "/features" => "Features",
      "/pricing" => "A home for someone, by the month." }.each do |path, heading|
      get path
      assert_response :success
      plain = plain_page
      assert plain, "#{path} has no plain copy"
      assert_equal heading, plain.at_css("h1").text.squish, path
      assert_operator plain.text.squish.length, :>, 400, "#{path} says too little to be read"
      assert_empty plain.ancestors("#app"), "#{path}: the plain copy must sit beside Inertia's root, not inside it"
    end
  end

  # The words are copied from the Svelte pages, so each heading and paragraph of
  # the copy has to still be there, word for word. Lists of things the server
  # supplies (plans, entries, features) are marked data-plain-data and skipped.
  test "the plain copy says what the Svelte page says" do
    SVELTE.each do |path, file|
      get path
      source = svelte_text(Rails.root.join(file).read)
      blocks = plain_page.css("main h1, main h2, main h3, main p").reject { |node| node.ancestors("[data-plain-data]").any? }
      assert_operator blocks.size, :>, 3, path
      blocks.each do |node|
        text = node.text.squish.gsub(/ ([.,;:])/, '\1')
        assert source.include?(text), "#{path}: \"#{text}\" is in the plain copy but no longer in #{file}"
      end
    end
  end

  # The test house has billing closed, so the open intro needs its own pass.
  test "pricing's open-billing intro is the Svelte page's too" do
    Billing.stub(:configured?, true) do
      get pricing_path
    end
    source = svelte_text(Rails.root.join(SVELTE.fetch("/pricing")).read)
    intro = plain_page.css("main > p")[1].text.squish
    assert_match(/You pay for the account's plan/, intro)
    assert source.include?(intro), "the open-billing intro drifted from pricing.svelte"
  end

  test "the features copy lists every feature with its description" do
    get features_path
    text = plain_page.text.squish
    FeaturesText.all.values_at("relational", "technical", "more").flatten.each do |feature|
      assert_includes text, feature["title"].squish
      assert_includes text, feature["description"].squish
    end
  end

  test "pricing lists each plan and size with its price" do
    get pricing_path
    text = plain_page.text.squish
    Billing::AccountPlan.all.each do |plan|
      assert_includes text, "#{plan.name}: #{Billing.usd_label(plan.from_usd)} a month"
    end
    Billing::Tier.all.each { |tier| assert_includes text, tier.name }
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

  test "pages without a plain copy yet don't get an empty one" do
    get companion_path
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

  # The page's text as a reader sees it: no script, no tags, whitespace squished.
  def svelte_text(source)
    markup = source.gsub(%r{<script\b[^>]*>.*?</script>}m, "").gsub(%r{<style\b[^>]*>.*?</style>}m, "")
    CGI.unescapeHTML(markup.gsub(/<[^>]*>/m, " ").squish.gsub(/ ([.,;:])/, '\1'))
  end

end
