xml.instruct! :xml, version: "1.0", encoding: "UTF-8"
xml.urlset xmlns: "http://www.sitemaps.org/schemas/sitemap/0.9" do
  @urls.each do |url|
    xml.url do
      xml.loc "#{request.base_url}#{url.path}"
      xml.lastmod url.lastmod if url.lastmod
    end
  end
end
