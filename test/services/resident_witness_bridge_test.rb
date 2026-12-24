require "test_helper"
require "tmpdir"

# Runs a stand-in for the bridge's Python through the real subprocess call.
class ResidentWitnessBridgeTest < ActiveSupport::TestCase

  test "returns the bridge's answer" do
    assert_equal({ "receipt" => "x" }, call_with(%(echo '{"receipt":"x"}')))
  end

  test "a calendar failure and a timeout are worth retrying" do
    assert_raises(ResidentWitnessBridge::Unavailable) { call_with(%(echo '{"error":"calendar_unavailable"}'; exit 2)) }
    assert_raises(ResidentWitnessBridge::Unavailable) { call_with("exit 124") }
    assert_raises(ResidentWitnessBridge::Unavailable) { call_with("exit 137") }
    assert_raises(ResidentWitnessBridge::Unavailable) { call_with("kill -KILL $$") }
  end

  test "a rejected exchange, a crash and a bridge that can't run are ours" do
    assert_raises(ResidentWitnessBridge::Rejected) { call_with(%(echo '{"error":"invalid_witness_exchange"}'; exit 2)) }
    assert_raises(ResidentWitnessBridge::Rejected) { call_with("exit 2") }
    assert_raises(ResidentWitnessBridge::Rejected) { call_with("echo Traceback >&2; exit 1") }
    assert_raises(ResidentWitnessBridge::Rejected) { call_with("echo not json") }
    assert_raises(ResidentWitnessBridge::Rejected) { call_with("ulimit -c 0; kill -ABRT $$") }
    assert_raises(ResidentWitnessBridge::Rejected) { with_python("/nonexistent/python3") { ResidentWitnessBridge.call({}) } }
  end

  private

  def call_with(body)
    Dir.mktmpdir do |dir|
      python = File.join(dir, "python3")
      File.write(python, "#!/bin/sh\n/bin/cat >/dev/null\n#{body}\n", perm: 0o755)
      with_python(python) { ResidentWitnessBridge.call({ operation: "advance" }) }
    end
  end

  def with_python(path)
    before = ENV["RESIDENT_WITNESS_PYTHON"]
    ENV["RESIDENT_WITNESS_PYTHON"] = path
    yield
  ensure
    ENV["RESIDENT_WITNESS_PYTHON"] = before
  end

end
