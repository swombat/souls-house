class PagesController < ApplicationController

  allow_unauthenticated_access
  # No pricing inside the phone app (NativeApp).
  refuse_in_native_app only: :pricing

  HOME_CHANGELOG_SIZE = 10

  def home
    @share_video = true
    changelog = Changelog.clipped(HOME_CHANGELOG_SIZE)
    plain_page :home, changelog: changelog
    render inertia: "home", props: { changelog:,
      from_usd: Billing.usd(Billing::AccountPlan.all.map(&:from_usd).min) }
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
    plain_page :pricing, account_plans: Billing::AccountPlan.all, tiers: Billing::Tier.all, billing_open: Billing.configured?
    render inertia: "pricing", props: {
      tiers: Billing::Tier.all.map { |tier| pricing_tier_json(tier) },
      account_plans: Billing::AccountPlan.all.as_json,
      billing_open: Billing.configured?,
      # Site Admin's switch: off, the page doesn't mention the free trial.
      free_trial_enabled: Setting.instance.free_trial_enabled?,
      # Whether a signed-in visitor's account would get it, so one that has
      # had it, or can't, is never told it's free.
      trial: authenticated? && current_account ? Billing::Trial.as_json_for(current_account) : nil,
      contact_email: Billing.contact_email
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
