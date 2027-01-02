# The public pages, the feed and the sitemap go over the wire gzipped, but only
# when the response holds nothing private. Compressing a body that mixes a
# secret with text someone else chose lets its size give the secret away
# (BREACH), and every Inertia page repeats the request's own URL. So nothing is
# compressed unless a controller includes this and the request passes below;
# Rack::Deflater (config/application.rb) only acts on the mark left here.
#
# What is left in a signed-out body is the same for everyone, apart from the
# CSRF token, which Rails masks afresh in each response. Before sharing
# anything new with signed-out visitors, read test/integration/compressed_pages_test.rb.
module CompressedWhenPublic

  extend ActiveSupport::Concern

  MARK = "souls_house.compressible"

  included { after_action :allow_compression, if: :nothing_private? }

  private

  def allow_compression
    request.env[MARK] = true
  end

  # authenticated? reads the session cookie itself: a public action never ran
  # require_authentication. Flash and Inertia's errors are the two things a
  # signed-out visitor's session puts in the page, and both are still there now.
  def nothing_private?
    (request.get? || request.head?) && !authenticated? && flash.empty? && session[:inertia_errors].blank?
  end

end
