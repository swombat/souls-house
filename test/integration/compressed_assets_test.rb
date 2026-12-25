require "test_helper"
require "open3"

# bin/compress-assets writes the copies at image build; the app's own static
# file middleware has to pick them. Both halves run here, over a real request.
class CompressedAssetsTest < ActionDispatch::IntegrationTest

  SCRIPT = "export const greeting = 'hello from the house';\n" * 200

  setup do
    @directory = Rails.public_path.join("vite-test", "compressed-#{SecureRandom.hex(6)}")
    FileUtils.mkdir_p(@directory.join("assets"))
    @directory.join("assets/page.js").write(SCRIPT)
    @directory.join("assets/tiny.js").write("1")
    output, status = Open3.capture2e(Rails.root.join("bin/compress-assets").to_s, @directory.to_s)
    assert status.success?, output
  end

  teardown { FileUtils.rm_rf(@directory) }

  test "a browser that accepts brotli or gzip gets the compressed script" do
    fetch "page.js", "gzip, deflate, br, zstd"
    assert_equal "br", response.headers["content-encoding"]
    assert_operator response.body.bytesize, :<, SCRIPT.bytesize / 4

    fetch "page.js", "gzip"
    assert_equal "gzip", response.headers["content-encoding"]
    assert_equal SCRIPT, ActiveSupport::Gzip.decompress(response.body)
    assert_equal "text/javascript", response.media_type
    assert_equal "accept-encoding", response.headers["vary"]
  end

  test "a client that accepts neither gets the plain script, marked as varying" do
    fetch "page.js", "identity"

    assert_nil response.headers["content-encoding"]
    assert_equal SCRIPT, response.body
    assert_equal "accept-encoding", response.headers["vary"]
  end

  test "a file that would not shrink is served as it is" do
    fetch "tiny.js", "gzip, br"

    assert_nil response.headers["content-encoding"]
    assert_equal "1", response.body
  end

  private

  def fetch(name, accept_encoding)
    get "/vite-test/#{@directory.basename}/assets/#{name}", headers: { "Accept-Encoding" => accept_encoding }
    assert_response :success
  end

end
