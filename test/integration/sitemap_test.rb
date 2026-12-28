require "test_helper"

class SitemapTest < ActionDispatch::IntegrationTest

  # That each page answers is plain_pages_test's: it visits them for more.
  test "the sitemap lists the public pages, once each" do
    get "/sitemap.xml"
    assert_response :success
    assert_equal "application/xml", response.media_type
    locs = Nokogiri::XML(response.body).remove_namespaces!.css("url > loc").map(&:text)
    paths = locs.map { |loc| URI(loc).path }
    assert locs.all? { |loc| loc.start_with?("http://www.example.com/") }
    assert_equal paths.uniq, paths

    %w[/ /features /pricing /changelog /self-host /decisions /tool-shed].each { |path| assert_includes paths, path }
    assert_equal Changelog.entry_files.size, paths.count { |path| path.start_with?("/changelog/") }
  end

  test "a changelog entry carries the date in its filename as lastmod" do
    get "/sitemap.xml"
    xml = Nokogiri::XML(response.body).remove_namespaces!
    file = Changelog.entry_files.first
    match = Changelog::FILENAME.match(File.basename(file))
    url = xml.css("url").find { |node| node.at_css("loc").text.end_with?("/changelog/#{match[:slug]}") }
    assert_equal match[:date], url.at_css("lastmod").text
  end

  # A new public page has to be in the sitemap or say why it isn't.
  test "every GET action of a public-page controller is listed or named as not listed" do
    actions = Rails.application.routes.routes.filter_map do |route|
      next unless route.verb == "GET" && PublicPages::CONTROLLERS.include?(route.defaults[:controller])

      "#{route.defaults[:controller]}##{route.defaults[:action]}"
    end.uniq
    assert_equal (PublicPages::LISTED.keys + PublicPages::NOT_LISTED).sort, actions.sort
  end

  # The list above only watches the controllers PublicPages names, so a new
  # controller open to anyone has to be named there or here.
  test "every page controller anyone can read signed out is watched, or named as not for the sitemap" do
    not_for_readers = %w[favicon ownership_transfers passwords registrations sessions shared_transcripts sitemaps]
    open_controllers = Rails.application.routes.routes.filter_map do |route|
      name, action = route.defaults.values_at(:controller, :action)
      next if route.verb != "GET" || name.nil? || name.start_with?("test_support/")

      controller = "#{name}_controller".camelize.safe_constantize
      next unless controller.respond_to?(:allow_unauthenticated_access)

      name unless requires_sign_in?(controller, action)
    end.uniq
    assert_equal (PublicPages::CONTROLLERS + not_for_readers).sort, open_controllers.sort
  end

  test "robots.txt names this house's sitemap" do
    get "/robots.txt"
    assert_response :success
    assert_equal "text/plain", response.media_type
    assert_includes response.body, "Sitemap: http://www.example.com/sitemap.xml"
    assert_not_includes response.body, "Disallow: /\n"
  end

  private

  def requires_sign_in?(controller, action)
    probe = controller.new
    probe.action_name = action
    controller._process_action_callbacks.any? do |callback|
      callback.filter == :require_authentication && callback.instance_variable_get(:@unless).none? { |check| check.respond_to?(:match?) && check.match?(probe) }
    end
  end

end
