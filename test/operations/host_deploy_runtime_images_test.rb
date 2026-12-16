require "test_helper"

# ops/deploy/runtime-images.rb (#1352): the runtime images the house still
# names, read by the host worker before it untags old deploy images. Whatever
# a runner may still fetch or last ran must be on the list, healthy or not.
class HostDeployRuntimeImagesTest < ActiveSupport::TestCase

  RAN = "sha256:#{'1' * 64}".freeze
  RAN_BEFORE = "sha256:#{'2' * 64}".freeze
  RAN_LONG_AGO = "sha256:#{'3' * 64}".freeze
  SENT = "sha256:#{'4' * 64}".freeze
  TRUST = "sha256:#{'5' * 64}".freeze
  FAILED = "sha256:#{'6' * 64}".freeze

  setup do
    @agent = agents(:research_assistant)
    @agent.update!(runtime: "external", container_name: "hk-agent-vm-images", container_image: "stock:deploy-vm",
      trigger_bearer_token: "trig", runtime_ready_at: Time.current, uuid: SecureRandom.uuid_v7)
    @placement = AgentPlacement.create!(agent: @agent, backend: "hetzner_cloud", state: "ready", provider_server_id: 4343)
    @enrollment, token = RunnerEnrollment.mint!(placement: @placement)
    @enrollment.confirm_provider_server!(4343)
    @enrollment.enroll!(token:, public_key: Base64.strict_encode64("k" * 32), reported_server_id: 4343, facts: {},
      nonce: SecureRandom.hex(16))
  end

  def command(kind, image)
    RunnerCommand.enqueue!(enrollment: @enrollment, kind:, payload: { "image" => image })
  end

  def answer(command, outcome, image)
    command.deliver!(now: Time.current)
    result = { "outcome" => outcome }
    result["result"] = { "state" => "running", "image" => image }
    result["error"] = "boom" unless outcome == "done"
    command.record_result!(result, now: Time.current)
  end

  def named
    output, = capture_io { load Rails.root.join("ops/deploy/runtime-images.rb") }
    JSON.parse(output.lines.last)
  end

  test "names every resident's tag, the images a runner may still fetch, and its last two starts" do
    [ RAN_LONG_AGO, RAN_BEFORE, RAN ].each do |image|
      travel 1.minute
      answer(command("start_resident", image), "done", image)
    end
    answer(command("start_resident", FAILED), "failed", FAILED)
    command("start_resident", SENT)
    command("check_runtime_trust", TRUST).deliver!(now: Time.current)
    # Unreachable and unhealthy: it still owns its images.
    @placement.update!(state: "failed")

    result = named
    assert_includes result.fetch("tags"), "stock:deploy-vm"
    assert_equal [ RAN, RAN_BEFORE, SENT, TRUST ].sort, result.fetch("image_ids")
  end

  test "an outstanding command it cannot read fails the whole answer, naming nothing from it" do
    answer(command("start_resident", RAN), "done", RAN)
    # Three that decrypt but don't parse to an image ID, and one that doesn't
    # decrypt (written past the encryption).
    [ "{not json", { "image" => "latest" }.to_json, { "other" => 1 }.to_json, :raw ].each do |payload|
      sent = command("start_resident", SENT)
      if payload == :raw
        # update_columns would still encrypt; go under the attribute.
        RunnerCommand.where(id: sent.id).update_all(Arel.sql("payload_json = 'not ciphertext'"))
        assert_raises(ActiveRecord::Encryption::Errors::Decryption) { RunnerCommand.find(sent.id).payload_json }
      else
        sent.payload_json = payload
        sent.save!(validate: false)
        assert_equal payload, sent.reload.payload_json
      end
      error = assert_raises(RuntimeError) { named }
      assert_equal "Unreadable outstanding runner command", error.message
      sent.destroy!
    end
  end

end
