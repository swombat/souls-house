# Every page of the house that anyone can read without an account, for
# /sitemap.xml. One list, so a new public page is either here or named in
# NOT_LISTED, and test/integration/sitemap_test.rb fails until it is one or the other.
module PublicPages

  # GET actions of the public-page controllers, and where their pages come from.
  LISTED = {
    "pages#home" => "/",
    "pages#features" => "/features",
    "pages#pricing" => "/pricing",
    "pages#companion" => "/companion",
    "pages#changelog" => "/changelog",
    "pages#changelog_entry" => :changelog_entries,
    "pages#self_host" => "/self-host",
    "pages#self_host_technical" => "/self-host/technical",
    "pages#data_model" => :data_model_areas,
    "pages#charter" => "/charter",
    "pages#context" => "/context",
    "pages#privacy" => "/privacy",
    "pages#account_deletion" => "/account-deletion",
    "pages#terms" => "/terms",
    "contacts#show" => "/contact",
    "pages#safeguard_responses" => "/safeguard-responses",
    "decisions#index" => "/decisions",
    "decisions#show" => :decisions,
    "tool_shed#index" => "/tool-shed",
    "tool_shed#show" => :tools
  }.freeze

  # Public, but not pages to send a reader to.
  NOT_LISTED = %w[pages#create_flash contacts#thanks].freeze

  CONTROLLERS = %w[pages decisions tool_shed contacts].freeze

  Url = Data.define(:path, :lastmod)

  def self.urls
    LISTED.values.flat_map { |source| source.is_a?(String) ? [ Url.new(path: source, lastmod: nil) ] : send(source) }
  end

  def self.changelog_entries
    Changelog.entry_files.filter_map do |path|
      match = Changelog::FILENAME.match(File.basename(path))
      Url.new(path: "/changelog/#{match[:slug]}", lastmod: match[:date]) if match
    end
  end

  def self.data_model_areas
    DataModel.areas.map { |area| Url.new(path: "/data-model/#{area.id}", lastmod: nil) }
  end

  def self.decisions
    Decision.all.map { |decision| Url.new(path: "/decisions/#{decision[:slug]}", lastmod: nil) }
  end

  def self.tools
    ToolShedEntry.all.map { |tool| Url.new(path: "/tool-shed/#{tool[:slug]}", lastmod: nil) }
  end

end
