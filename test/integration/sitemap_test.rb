require "test_helper"

class SitemapTest < ActionDispatch::IntegrationTest

  test "the sitemap lists the public pages, and each one answers" do
    get "/sitemap.xml"
    assert_response :success
    assert_equal "application/xml", response.media_type
    locs = Nokogiri::XML(response.body).remove_namespaces!.css("url > loc").map(&:text)
    paths = locs.map { |loc| URI(loc).path }
    assert locs.all? { |loc| loc.start_with?("http://www.example.com/") }
    assert_equal paths.uniq, paths

    %w[/ /features /pricing /changelog /self-host /decisions /tool-shed].each { |path| assert_includes paths, path }
    entries, others = paths.partition { |path| path.start_with?("/changelog/") }
    assert_equal Changelog.entry_files.size, entries.size

    # Every page but the changelog's hundreds of entries, which share one
    # action: the first, a middle one and the last stand for them.
    (others + entries.values_at(0, entries.size / 2, -1)).each do |path|
      get path
      assert_response :success, "#{path} is in the sitemap but answers #{response.status}"
    end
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

  test "robots.txt names this house's sitemap" do
    get "/robots.txt"
    assert_response :success
    assert_equal "text/plain", response.media_type
    assert_includes response.body, "Sitemap: http://www.example.com/sitemap.xml"
    assert_not_includes response.body, "Disallow: /\n"
  end

end
