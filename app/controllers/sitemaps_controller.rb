# /sitemap.xml and /robots.txt, both built per request so a self-hosted house
# names its own host (robots.txt's Sitemap line has to be an absolute URL).
class SitemapsController < ApplicationController

  include CompressedWhenPublic

  allow_unauthenticated_access

  def show
    @urls = PublicPages.urls
    expires_in 1.hour, public: true
    render formats: :xml
  end

  def robots
    expires_in 1.hour, public: true
    render plain: "User-agent: *\nAllow: /\n\nSitemap: #{sitemap_url}\n"
  end

end
