require "test_helper"
require "open3"
require "socket"
require "tempfile"

class HelixkitGwsTest < ActiveSupport::TestCase

  SCRIPT = Rails.root.join("agent-runtime/soulshouse-gws")

  test "passes a brokered access token to gws without printing it" do
    request = capture_request do |endpoint|
      manifest = Tempfile.new([ "services", ".yml" ])
      manifest.write({
        "version" => 1,
        "services" => [
          {
            "connection_id" => "svc_123",
            "provider" => "google_workspace",
            "credentials" => { "access_token_endpoint" => endpoint }
          }
        ]
      }.to_yaml)
      manifest.close

      fake_gws = Tempfile.new("gws")
      fake_gws.write(<<~PYTHON)
        #!/usr/bin/env python3
        import os
        import sys
        print("token-present=" + str(bool(os.environ.get("GOOGLE_WORKSPACE_CLI_TOKEN"))))
        print("args=" + " ".join(sys.argv[1:]))
      PYTHON
      fake_gws.close
      File.chmod(0o755, fake_gws.path)

      stdout, stderr, status = Open3.capture3(
        {
          "HELIXKIT_BEARER_TOKEN" => "hx_test",
          "HELIXKIT_SERVICES_FILE" => manifest.path,
          "HELIXKIT_GWS_BINARY" => fake_gws.path
        },
        "python3",
        SCRIPT.to_s,
        "drive",
        "files",
        "list"
      )

      assert status.success?, stderr
      assert_includes stdout, "token-present=True"
      assert_includes stdout, "args=drive files list"
      assert_not_includes stdout, "short-lived-google-token"
    ensure
      manifest&.unlink
      fake_gws&.unlink
    end

    assert_equal "Bearer hx_test", request[:headers]["authorization"]
  end

  # The fake gws does what the real one does: it reaches Google through
  # HTTPS_PROXY and trusts only SSL_CERT_FILE.
  FAKE_GWS = <<~PYTHON
    #!/usr/bin/env python3
    import os, ssl, sys, urllib.error, urllib.request
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({"https": os.environ["HTTPS_PROXY"]}),
        urllib.request.HTTPSHandler(context=ssl.create_default_context(cafile=os.environ["SSL_CERT_FILE"])))
    request = urllib.request.Request(sys.argv[1], data=sys.argv[2].encode() if len(sys.argv) > 2 else None,
        headers={"Authorization": "Bearer " + os.environ["GOOGLE_WORKSPACE_CLI_TOKEN"], "Content-Type": "application/json"})
    try:
        answer = opener.open(request)
        print(answer.status, answer.headers["Content-Type"], answer.read().decode())
    except urllib.error.HTTPError as error:
        print(error.code, error.read().decode())
    except urllib.error.URLError as error:
        print("unreachable", error)
    print("trust=" + os.environ["SSL_CERT_FILE"])
    raise SystemExit(7)
  PYTHON

  test "with a relay address, gws reaches Google through the house and holds no token" do
    answer = [ "200 OK", { "X-Google-Status" => "200", "X-Google-Content-Type" => "application/json" }, '{"id":"1"}' ]
    out, err, status, request = run_through_house(answer, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send", "words")

    assert_equal 7, status.exitstatus, err
    assert_includes out, '200 application/json {"id":"1"}'
    assert_equal "Bearer hx_test", request[:headers]["authorization"]
    assert_equal "POST", request[:headers]["x-google-method"]
    assert_equal "https://gmail.googleapis.com/gmail/v1/users/me/messages/send", request[:headers]["x-google-url"]
    assert_equal "application/json", request[:headers]["x-google-content-type"]
    assert_equal "application/octet-stream", request[:headers]["content-type"]
    assert_equal "words", request[:body]
    assert_not File.exist?(out[/trust=(.+)/, 1]), "the certificate made for the run is gone"
  end

  test "the house's refusal is shown in its own words" do
    answer = [ "403 Forbidden", {}, '{"error":"Not allowed here"}' ]
    out, = run_through_house(answer, "https://docs.googleapis.com/v1/documents/1")

    assert_includes out, "403"
    assert_includes out, "souls.house: Not allowed here"
  end

  test "the relay reaches nothing but Google Workspace" do
    out, _err, _status, request = run_through_house([ "200 OK", {}, "" ], "https://example.com/")

    assert_includes out, "unreachable"
    assert_nil request
  end

  RECORDING = "01234567-89ab-cdef-0123-456789abcdef"

  test "a recording's pieces are asked for in turn and joined" do
    pieces = [
      [ "200 OK", { "X-Google-Status" => "206", "X-Google-Content-Range" => "bytes 0-3/6" }, "abcd" ],
      [ "200 OK", { "X-Google-Status" => "206", "X-Google-Content-Range" => "bytes 4-5/6" }, "ef" ]
    ]
    Dir.mktmpdir do |dir|
      _out, err, status, *requests = run_through_house(pieces, "recorder", "download", "https://recorder.google.com/#{RECORDING}", "#{dir}/a.m4a")

      assert status.success?, err
      assert_equal "abcdef", File.read("#{dir}/a.m4a")
      assert_equal %w[bytes=0- bytes=4-], requests.map { |request| request[:headers]["x-google-range"] }
      assert_equal [ "https://usercontent.recorder.google.com/download/playback/#{RECORDING}" ], requests.map { |request| request[:headers]["x-google-url"] }.uniq
    end
  end

  test "a recording Google won't finish leaves no file behind" do
    pieces = [
      [ "200 OK", { "X-Google-Status" => "206", "X-Google-Content-Range" => "bytes 0-3/6" }, "abcd" ],
      [ "200 OK", { "X-Google-Status" => "403" }, "no" ]
    ]
    out_of_step = [
      [ "bytes 4-4/5", "e", "a total that changes" ],
      [ "bytes 4-5/6", "e", "fewer bytes than announced" ],
      [ "bytes 4-6/6", "efg", "more bytes than the whole" ]
    ].map { |range, bytes, _why| [ pieces.first, [ "200 OK", { "X-Google-Status" => "206", "X-Google-Content-Range" => range }, bytes ] ] }

    [ pieces, *out_of_step ].each do |answers|
      Dir.mktmpdir do |dir|
        _out, err, status = run_through_house(answers, "recorder", "download", "https://recorder.google.com/#{RECORDING}", "#{dir}/a.m4a")

        assert_equal 1, status.exitstatus
        assert_match(/Google answered (403|206) at byte 4/, err)
        assert_empty Dir.children(dir)
      end
    end
  end

  test "a download that can't be written says so, not that a token failed" do
    _out, err, status = run_through_house([], "recorder", "download", "https://recorder.google.com/#{RECORDING}", "/nonexistent/a.m4a")

    assert_equal 1, status.exitstatus
    assert_includes err, "The recording was not downloaded: [Errno 2]"
  end

  test "requires an explicit choice when several Drive identities are present" do
    manifest = Tempfile.new([ "services", ".yml" ])
    manifest.write({
      "services" => [
        { "connection_id" => "svc_1", "provider" => "google_workspace" },
        { "connection_id" => "svc_2", "provider" => "google_workspace" }
      ]
    }.to_yaml)
    manifest.close

    _stdout, stderr, status = Open3.capture3(
      {
        "HELIXKIT_BEARER_TOKEN" => "hx_test",
        "HELIXKIT_SERVICES_FILE" => manifest.path
      },
      "python3",
      SCRIPT.to_s,
      "drive",
      "files",
      "list"
    )

    assert_not status.success?
    assert_includes stderr, "--connection"
  ensure
    manifest&.unlink
  end

  private

  def run_through_house(answer, *gws_args)
    answers = answer.first.is_a?(Array) ? answer : [ answer ]
    server = TCPServer.new("127.0.0.1", 0)
    captured = Queue.new
    thread = Thread.new do
      answers.each do |status_line, headers, payload|
        socket = server.accept
        socket.gets
        received = {}
        while (line = socket.gets&.strip).present?
          name, value = line.split(":", 2)
          received[name.downcase] = value.to_s.strip
        end
        captured << { headers: received, body: socket.read(received["content-length"].to_i) }
        lines = headers.merge("Content-Length" => payload.bytesize, "Connection" => "close").map { |name, value| "#{name}: #{value}\r\n" }
        socket.write("HTTP/1.1 #{status_line}\r\n#{lines.join}\r\n#{payload}")
        socket.close
      end
    rescue IOError
      nil
    end

    Dir.mktmpdir do |dir|
      base = "http://127.0.0.1:#{server.addr[1]}/api/v1/service_connections/svc_123"
      File.write("#{dir}/services.yml", { "services" => [ {
        "connection_id" => "svc_123", "provider" => "google_workspace",
        "credentials" => { "access_token_endpoint" => "#{base}/access_token", "request_endpoint" => "#{base}/google_request" }
      } ] }.to_yaml)
      File.write("#{dir}/gws", FAKE_GWS, perm: 0o755)
      out, err, status = Open3.capture3(
        { "SOULSHOUSE_BEARER_TOKEN" => "hx_test", "SOULSHOUSE_SERVICES_FILE" => "#{dir}/services.yml",
          "SOULSHOUSE_GWS_BINARY" => "#{dir}/gws" }, "python3", SCRIPT.to_s, *gws_args
      )
      [ out, err, status, *Array.new(captured.size) { captured.pop } ]
    end
  ensure
    server&.close
    thread&.join(2)
  end

  def capture_request
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    captured = Queue.new
    thread = Thread.new do
      socket = server.accept
      request_line = socket.gets&.strip
      headers = {}
      while (line = socket.gets)
        line = line.strip
        break if line.empty?
        name, value = line.split(":", 2)
        headers[name.downcase] = value.to_s.strip
      end
      captured << { request_line: request_line, headers: headers }
      payload = '{"access_token":"short-lived-google-token","expires_at":"2026-08-28T18:30:00Z"}'
      socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{payload.bytesize}\r\nConnection: close\r\n\r\n#{payload}")
      socket.close
    ensure
      server.close
    end

    yield "http://127.0.0.1:#{port}/api/v1/service_connections/svc_123/access_token"
    captured.pop
  ensure
    thread&.join(2)
    server&.close unless server&.closed?
  end

end
