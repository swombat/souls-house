class PagesController < ApplicationController

  include CompressedWhenPublic

  allow_unauthenticated_access
  after_action only: :home do
    SignupCounts.page(request, "home_view") if response.ok? && !authenticated?
  end
  # No pricing inside the phone app (NativeApp).
  refuse_in_native_app only: :pricing

  HOME_CHANGELOG_SIZE = 10
  PRICING_PLAN_TAGLINES = {
    "companions" => "Someone to talk with.",
    "partners" => "Helps you with your life.",
    "colleagues" => "Does serious work beside you."
  }.freeze
  PRICING_PLAN_PAIRINGS = {
    "companions" => "The house model is plenty for conversation.",
    "partners" => "Pairs well with a subscription of your own, such as Claude Max 5x, ChatGPT Pro, Google AI or a Kimi Code plan.",
    "colleagues" => "Pairs well with a top-tier subscription, such as Claude Max 20x, the largest ChatGPT Pro plan or a top-tier Google AI plan."
  }.freeze
  PRICING_SIZE_USES = {
    "small" => [ "Talking and thinking", "Writing", "Looking things up" ].freeze,
    "medium" => [ "Everything small does", "Writing code", "Driving a browser" ].freeze,
    "large" => [ "Everything medium does", "Heavy building", "Several sub-agents at once" ].freeze
  }.freeze

  def home
    @share_video = true
    changelog = Changelog.clipped(HOME_CHANGELOG_SIZE)
    from_usd = Billing.usd(Billing::AccountPlan.all.map(&:from_usd).min)
    plain_page :home, changelog: changelog, features: FeaturesText.home_carousel,
      from_usd: from_usd, allow_signups: shared_site_settings[:allow_signups]
    render inertia: "home", props: { changelog:, from_usd: }
  end

  def features
    @link_preview = LinkPreview.for(:features)
    changelog = Changelog.recent
    plain_page :features, features: FeaturesText.all, changelog: changelog
    render inertia: "features", props: { changelog: }
  end

  def companion
    @link_preview = LinkPreview.for(:companion)
    plain_page :companion, **companion_plain_locals
    render inertia: "companion"
  end

  def changelog
    respond_to do |format|
      format.html do
        @link_preview = LinkPreview.for(:changelog)
        entries = Changelog.entries
        plain_page :changelog, entries: entries
        render inertia: "changelog", props: { changelog: entries }
      end

      format.atom do
        xml = Changelog::AtomFeed.render(
          entries: Changelog.latest(Changelog::FEED_LIMIT),
          base_url: request.base_url,
          site_name: Setting.instance.site_name,
          subtitle: LinkPreview.for(:changelog).description
        )

        if stale?(etag: xml, public: true)
          render body: xml, content_type: "application/atom+xml; charset=utf-8"
        end
      end
    end
  end

  # Public: one changelog entry, so a post about one change can link to that change.
  def changelog_entry
    entry = Changelog.find(params[:slug])
    raise ActiveRecord::RecordNotFound, "no changelog entry #{params[:slug]}" unless entry

    @link_preview = LinkPreview.for_changelog_entry(entry)
    plain_page :changelog_entry, entry: entry
    render inertia: "changelog-entry", props: { entry:, description: @link_preview.description }
  end

  def privacy
    @link_preview = LinkPreview.for(:privacy)
    plain_page :privacy
    render inertia: "privacy"
  end

  # Public: the Resident Charter (Charter), for people and for residents. The
  # .md form is the one a resident reads with curl from inside a home.
  def charter
    charter = Charter.current
    respond_to do |format|
      format.html do
        @link_preview = LinkPreview.for(:charter)
        plain_page :charter, charter: charter
        render inertia: "charter", props: { charter:, no_operators: Charter::NO_OPERATORS }
      end
      format.md { render plain: Charter.markdown(charter), content_type: "text/markdown; charset=utf-8" }
    end
  end

  # Public: how a resident's session fills, is compacted with notice, and is
  # resumed or replaced when a message arrives (docs: the page itself). The
  # figures' arithmetic is app/frontend/lib/context-page.js.
  def context
    @link_preview = LinkPreview.for(:context)
    plain_page :context
    render inertia: "context"
  end

  # Public: how to delete an account and what happens when you do. App
  # stores ask for this address (Google Play's data deletion link).
  def account_deletion
    @link_preview = LinkPreview.for(:account_deletion)
    plain_page :account_deletion
    render inertia: "account-deletion"
  end

  def self_host
    @link_preview = LinkPreview.for(:self_host)
    plain_page :self_host, guide_url: "#{request.base_url}/self-host.md"
    render inertia: "self-host"
  end

  def self_host_technical
    @link_preview = LinkPreview.for(:self_host_technical)
    plain_page :self_host_technical, guide: SelfHostGuide.rendered
    render inertia: "self-host-technical"
  end

  # Public: the live schema by concern, for people reading the open source. The
  # areas come from config/data_model.yml; the tables from the database.
  def data_model
    area = params[:area] ? DataModel.find(params[:area]) : DataModel.areas.first
    raise ActiveRecord::RecordNotFound, "no data-model area #{params[:area]}" unless area

    @link_preview = params[:area].present? ? LinkPreview.for_data_model_area(area) : LinkPreview.for(:data_model)
    @canonical_path = data_model_path(area.id)
    areas = DataModel.areas_json
    area_payload = DataModel.area_json(area)
    table_count = DataModel.schema_tables.size
    plain_page :data_model,
      areas: areas.map(&:deep_symbolize_keys),
      area: area_payload.deep_symbolize_keys,
      table_count: table_count,
      map_url: DataModel::REPOSITORY_PATH
    render inertia: "data-model", props: {
      areas: areas,
      area: area_payload,
      table_count: table_count,
      map_url: DataModel::REPOSITORY_PATH,
      preview: { title: @link_preview.title, description: @link_preview.description }
    }
  end

  # Public, unlinked for now. Plans come from the catalogue, never from copy, and the
  # page must stay true with no Stripe keys: an unpriced plan offers no checkout.
  # What each plan includes is shown as what it gets when plans open; today's
  # hosting is a free container with your own key, and the page says so.
  def pricing
    @link_preview = LinkPreview.for(:pricing)
    account_plans = Billing::AccountPlan.all
    tiers = Billing::Tier.all
    billing_open = Billing.configured?
    free_trial_enabled = Setting.instance.free_trial_enabled?
    trial = authenticated? && current_account ? Billing::Trial.as_json_for(current_account) : nil
    contact_email = Billing.contact_email

    plain_page :pricing, **pricing_plain_locals(
      account_plans: account_plans,
      tiers: tiers,
      billing_open: billing_open,
      trial: trial
    )
    render inertia: "pricing", props: {
      tiers: tiers.map { |tier| pricing_tier_json(tier) },
      account_plans: account_plans.as_json,
      billing_open: billing_open,
      # Site Admin's switch: off, the page doesn't mention the free trial.
      free_trial_enabled: free_trial_enabled,
      # Whether a signed-in visitor's account would get it, so one that has
      # had it, or can't, is never told it's free.
      trial: trial,
      contact_email: contact_email
    }
  end

  def terms
    @link_preview = LinkPreview.for(:terms)
    plain_page :terms
    render inertia: "terms"
  end

  def safeguard_responses
    @link_preview = LinkPreview.for(:safeguard_responses)
    plain_page :safeguard_responses
    render inertia: "safeguard-responses"
  end

  private

  def pricing_tier_json(tier)
    {
      id: tier.id,
      name: tier.name,
      size: tier.size,
      monthly_usd: Billing.usd(tier.monthly_usd),
      allowance_usd: Billing.usd(Billing::Tier::ACCOUNT_ALLOWANCE_USD),
      purchasable: tier.purchasable?,
      features: tier.features
    }.merge(pricing_machine(tier))
  end

  # The computer a size runs on, only while new residents are born on a VM of
  # their own, of their size's type (CloudProcurement#vm_birth_server_type).
  # A house that keeps residents on its own server doesn't claim it.
  def pricing_machine(tier)
    return {} unless Setting.instance.new_residents_on_vm?

    { machine: tier.machine.slice(:vcpus, :ram_gb) }
  end

  def pricing_plain_locals(account_plans:, tiers:, billing_open:, trial:)
    numbers = Billing.public_numbers
    small_tier = tiers.find { |tier| tier.size == "small" }
    own_computers = Setting.instance.new_residents_on_vm?

    {
      billing_open: billing_open,
      own_computers: own_computers,
      plan_cards: pricing_plan_cards(account_plans, small_tier: small_tier, billing_open: billing_open),
      size_cards: pricing_size_cards(tiers, small_tier: small_tier, billing_open: billing_open, own_computers: own_computers),
      allowance_label: Billing.usd_label(numbers[:account_allowance_usd]),
      trial_days: numbers[:trial_days],
      grace_days: numbers[:grace_days],
      show_trial: pricing_show_trial?(billing_open: billing_open, small_tier: small_tier, trial: trial),
      trial_plan_name: account_plans.first&.name || "Companions",
      paid_plans: account_plans.drop(1),
      trial_action: pricing_trial_action,
      swarm_plans: account_plans.select { |plan| plan.swarm_searches.positive? },
      contact_email: Billing.contact_email
    }
  end

  def pricing_plan_cards(account_plans, small_tier:, billing_open:)
    small_purchasable = small_tier&.purchasable? == true
    account_plans.map do |plan|
      {
        id: plan.id,
        name: plan.name,
        featured: plan.id == "partners",
        tagline: PRICING_PLAN_TAGLINES[plan.id],
        price_label: Billing.usd_label(plan.from_usd),
        action: pricing_plan_action(plan, open: billing_open && small_purchasable && plan.purchasable?),
        includes: pricing_plan_includes(plan),
        pairing: PRICING_PLAN_PAIRINGS[plan.id]
      }
    end
  end

  def pricing_size_cards(tiers, small_tier:, billing_open:, own_computers:)
    tiers.map do |tier|
      {
        id: tier.id,
        name: tier.name,
        size: tier.size,
        is_small: tier.size == "small",
        opens_soon: billing_open && !tier.purchasable?,
        price_label: Billing.usd_label(tier.monthly_usd),
        included_label: pricing_size_included(tier, small_tier),
        uses: PRICING_SIZE_USES.fetch(tier.size, []),
        machine_line: pricing_machine_line(tier, own_computers: own_computers)
      }
    end
  end

  def pricing_show_trial?(billing_open:, small_tier:, trial:)
    return false unless billing_open && Setting.instance.free_trial_enabled? && small_tier&.purchasable?

    authenticated? ? trial&.dig(:eligible) == true : true
  end

  def pricing_account_admin?
    authenticated? && current_account&.manageable_by?(Current.user) || false
  end

  def pricing_signed_out_action
    if shared_site_settings[:allow_signups]
      { kind: :link, label: "Begin someone", href: signup_path(from: "pricing") }
    else
      { kind: :link, label: "Sign in", href: "/login" }
    end
  end

  def pricing_plan_includes(plan)
    lines = []
    if plan.subagents?
      lines << "Everything in Partners"
      lines << "Residents can hand work to sub-agents"
    else
      lines << (plan.several_members? ? "Several people in the account" : "One person in the account")
    end
    lines << "#{plan.swarm_searches} swarm searches a month" if plan.swarm_searches.positive?
    lines << "#{plan.transcription_hours} hours of transcription every 30 days" if plan.transcription_hours.positive?
    lines << "One small resident included"
    lines
  end

  def pricing_plan_action(plan, open:)
    return { kind: :soon, label: "Opens soon" } unless open
    return pricing_signed_out_action unless authenticated?
    return { kind: :note, label: "The account's owner chooses its plan, on the Billing tab." } unless pricing_account_admin?

    label = plan.id == "companions" ? "Go to Billing" : "Choose #{plan.name} in Billing"
    { kind: :link, label: label, href: "/accounts/#{current_account.id}/billing" }
  end

  def pricing_trial_action
    return pricing_signed_out_action unless authenticated?
    return { kind: :note, label: "The account's owner can start it when creating its first resident." } unless pricing_account_admin?

    { kind: :link, label: "Start free", href: "/accounts/#{current_account.id}/agents/new" }
  end

  def pricing_size_included(tier, small_tier)
    return nil unless small_tier
    return "Included in every plan" if tier.id == small_tier.id

    "+#{Billing.usd_label(tier.monthly_usd - small_tier.monthly_usd)} a month as your included resident"
  end

  def pricing_machine_line(tier, own_computers:)
    return nil unless own_computers

    machine = tier.machine
    return nil unless machine&.dig(:vcpus) && machine&.dig(:ram_gb)

    "Its own computer: #{machine[:vcpus]} cores, #{machine[:ram_gb]} GB memory"
  end

  def companion_plain_locals(settings = Setting.instance)
    mac_url = settings.companion_mac_download_url.presence
    mac_early = if settings.companion_mac_early_download_url.present? && settings.companion_mac_early_download_sha256.present?
      { url: settings.companion_mac_early_download_url, sha: settings.companion_mac_early_download_sha256 }
    end

    linux_installer = if settings.companion_linux_installer_download_url.present? && settings.companion_linux_installer_download_sha256.present?
      url = settings.companion_linux_installer_download_url
      sha = settings.companion_linux_installer_download_sha256
      command = if /\A[0-9a-f]{64}\z/i.match?(sha)
        escaped_url = url.gsub("'", "'\\\\''")
        %(f=$(mktemp) && (curl -fsSL --proto '=https' --tlsv1.2 -o "$f" '#{escaped_url}' && printf '%s  %s\\n' '#{sha.downcase}' "$f" | sha256sum -c --quiet && sh "$f"; rc=$?; rm -f "$f"; exit "$rc"))
      end
      { url:, sha:, command: }
    end

    linux_tarballs = [
      { key: "amd64", label: "Linux x86-64", url: settings.companion_linux_amd64_download_url.presence, sha: settings.companion_linux_amd64_download_sha256.presence },
      { key: "arm64", label: "Linux ARM64", url: settings.companion_linux_arm64_download_url.presence, sha: settings.companion_linux_arm64_download_sha256.presence }
    ].select { |item| item[:url] && item[:sha] }

    linux_offered = linux_installer.present? || linux_tarballs.any?

    windows_items = [
      { key: "amd64", label: "Windows 64-bit (x64)", url: settings.companion_windows_amd64_download_url.presence, sha: settings.companion_windows_amd64_download_sha256.presence },
      { key: "arm64", label: "Windows ARM64", url: settings.companion_windows_arm64_download_url.presence, sha: settings.companion_windows_arm64_download_sha256.presence }
    ].select { |item| item[:url] && item[:sha] }

    windows_amd64_offered = windows_items.any? { |item| item[:key] == "amd64" }
    windows_arm64_offered = windows_items.any? { |item| item[:key] == "arm64" }
    windows_offered = windows_items.any?
    windows_arch_label = if windows_amd64_offered && windows_arm64_offered
      "x64 or ARM64"
    elsif windows_amd64_offered
      "x64"
    else
      "ARM64"
    end

    intro_platforms = if linux_offered && windows_offered
      "Mac, Linux, or Windows computer"
    elsif linux_offered
      "Mac or Linux computer"
    elsif windows_offered
      "Mac or Windows computer"
    else
      "Mac"
    end

    {
      site_name: settings.site_name,
      mac_url:,
      mac_early:,
      linux_installer:,
      linux_tarballs:,
      linux_offered:,
      windows_items:,
      windows_offered:,
      windows_arm64_offered:,
      windows_arch_label:,
      intro_platforms:
    }
  end

end
