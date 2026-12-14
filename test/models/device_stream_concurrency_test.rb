require "test_helper"

# Each race holds the first writer inside an open transaction and waits until
# Postgres shows the second one blocked, so a missing row lock cannot pass by
# the two threads simply not overlapping (as the earlier start-together
# version did: with append!'s lock removed it stayed green).
class DeviceStreamConcurrencyTest < ActiveSupport::TestCase

  self.use_transactional_tests = false

  setup do
    @stream = DeviceStream.create!(account: accounts(:team_account), subject_user: users(:user_1), name: "Synthetic race")
    @token = @stream.issue_credential!
    @payload = {
      "schema" => "rr.v1", "session_id" => SecureRandom.uuid, "sequence" => 0,
      "observed_at" => Time.current.iso8601(6), "rr_ms" => [ 800.0 ]
    }
    @ready = Queue.new
    @release = Queue.new
  end

  teardown do
    @release.push(true)
    @threads&.each { |thread| thread.join(5) }
    @stream&.destroy!
  end

  test "a duplicate append waiting on the first produces exactly one batch" do
    first = held { append }
    second = in_thread { append }
    wait_until_blocked
    @release.push(true)
    assert_equal :created, first.value
    assert_equal :ok, second.value
    assert_equal 1, @stream.reload.batches_count
    assert_equal 1, @stream.device_stream_batches.count
  end

  test "an append waiting on a session erase cannot resurrect its payload" do
    append
    first = held { DeviceStream.find(@stream.id).erase_session!(@payload["session_id"]) }
    second = in_thread { append(@payload.merge("sequence" => 1)) }
    wait_until_blocked
    @release.push(true)
    first.value
    assert_equal :gone, second.value
    assert_empty @stream.visible_batches
    assert_equal 1, @stream.device_stream_batches.count
    assert_equal @stream.device_stream_batches.count, @stream.reload.batches_count
  end

  test "an append waiting on a bulk erase stores nothing" do
    first = held { DeviceStream.find(@stream.id).erase! }
    second = in_thread { append }
    wait_until_blocked
    @release.push(true)
    first.value
    assert_equal :gone, second.value
    assert @stream.reload.erased_at
    assert_empty @stream.device_stream_batches
    assert_equal 0, @stream.batches_count
  end

  test "revoke committed while append waits is enforced on cached credential" do
    ready = Queue.new
    thread = nil
    @stream.with_lock do
      thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          credential = DeviceStreamCredential.authenticate(@token)
          ready << true
          begin
            DeviceStream.find(@stream.id).append!(credential, @payload)
          rescue DeviceStream::Rejected => error
            error.status
          end
        end
      end
      ready.pop
      @stream.device_stream_credentials.update_all(revoked_at: Time.current)
    end
    assert_equal :unauthorized, thread.value
    assert_empty @stream.device_stream_batches
  end

  private

  def append(payload = @payload)
    stream = DeviceStream.find(@stream.id)
    credential = stream.device_stream_credentials.first
    stream.append!(credential, payload)
  rescue DeviceStream::Rejected => error
    error.status
  end

  # Runs the block in its own transaction on another connection and keeps that
  # transaction open, with whatever it locked, until the test releases it.
  def held(&block)
    thread = in_thread do
      DeviceStream.transaction { block.call.tap { @ready.push(true); @release.pop } }
    end
    @ready.pop(timeout: 5) or flunk "the first writer never ran"
    thread
  end

  def in_thread(&block)
    thread = Thread.new { ActiveRecord::Base.connection_pool.with_connection(&block) }
    (@threads ||= []) << thread
    thread
  end

  def wait_until_blocked
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    until ActiveRecord::Base.uncached {
      ActiveRecord::Base.connection.select_value(
        "SELECT count(*) FROM pg_locks WHERE NOT granted AND locktype IN ('transactionid', 'tuple')"
      ).to_i.positive?
    }
      flunk "timed out waiting for row contention" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.02
    end
  end

end
