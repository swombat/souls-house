require "test_helper"

class Backup::LocalAgentRuntimeImageTest < ActiveSupport::TestCase

  test "default provenance comes from the reviewed file without resolving a remote branch" do
    service = Backup::LocalAgentRuntimeImage.new(capture3: ->(*) { flunk "No network resolution" })
    assert_equal File.read(Rails.root.join("agent-runtime/chaos-ref")).strip,
      service.send(:pinned_chaos_ref)
  end

  test "keeps a local image matching the latest recorded production version" do
    builds = []
    service = build_service(
      production_version: "chaos-cli 47.0.0.200",
      local_versions: [ "chaos-cli 47.0.0.200" ],
      local_refs: [ desired_ref ],
      builds: builds
    )

    assert_equal false, service.ensure_current!
    assert_empty builds
  end

  test "keeps a local image newer than the latest recorded production version" do
    builds = []
    service = build_service(
      production_version: "chaos-cli 47.0.0.200",
      local_versions: [ "chaos-cli 47.0.0.201" ],
      local_refs: [ desired_ref ],
      builds: builds
    )

    assert_equal false, service.ensure_current!
    assert_empty builds
  end

  test "rebuilds an older local image and verifies the result" do
    builds = []
    service = build_service(
      production_version: "chaos-cli 47.0.0.200",
      local_versions: [ "chaos-cli 47.0.0.100", "chaos-cli 47.0.0.200" ],
      local_refs: [ desired_ref, desired_ref ],
      builds: builds
    )

    assert_equal true, service.ensure_current!
    assert_equal [
      [
        "docker", "build",
        "--build-arg", "CHAOS_HEAD=#{desired_ref}",
        "-t", "helixkit-agent-runtime:local",
        "/tmp/agent-runtime"
      ]
    ], builds
  end

  test "rebuilds a missing local image" do
    builds = []
    service = build_service(
      production_version: "chaos-cli 47.0.0.200",
      local_versions: [ nil, "chaos-cli 47.0.0.200" ],
      local_refs: [ nil, desired_ref ],
      builds: builds
    )

    assert_equal true, service.ensure_current!
    assert_equal 1, builds.length
  end

  test "fails when the rebuilt image is still older than production" do
    service = build_service(
      production_version: "chaos-cli 47.0.0.200",
      local_versions: [ "chaos-cli 47.0.0.100", "chaos-cli 47.0.0.150" ],
      local_refs: [ desired_ref, desired_ref ],
      builds: []
    )

    error = assert_raises(Backup::LocalAgentRuntimeImage::BuildError) do
      service.ensure_current!
    end
    assert_match(/older than production/, error.message)
  end

  test "rebuilds a numerically newer image when its Chaos ref is incompatible" do
    builds = []
    service = build_service(
      production_version: "chaos-cli 47.0.0.200",
      local_versions: [ "chaos-cli 47.0.0.300", "chaos-cli 47.0.0.400" ],
      local_refs: [ "b" * 40, desired_ref ],
      builds: builds
    )

    assert_equal true, service.ensure_current!
    assert_equal 1, builds.length
  end

  test "accepts Chaos SemVer build metadata when comparing against older timestamp versions" do
    builds = []
    service = build_service(
      production_version: "chaos 47.15.0.1795125776",
      local_versions: [ "chaos 47.17.0+91be45ed" ],
      local_refs: [ desired_ref ],
      builds: builds
    )

    assert_equal false, service.ensure_current!
    assert_empty builds
  end

  test "treats two builds of the same release with different SemVer metadata as equal" do
    builds = []
    service = build_service(
      production_version: "chaos 47.17.0+d1bee185",
      local_versions: [ "chaos 47.17.0+91be45ed" ],
      local_refs: [ desired_ref ],
      builds: builds
    )

    assert_equal false, service.ensure_current!
    assert_empty builds
  end

  test "rebuilds an older SemVer release when production is newer" do
    builds = []
    service = build_service(
      production_version: "chaos 47.17.0+91be45ed",
      local_versions: [ "chaos 47.16.0+deadbeef", "chaos 47.17.0+91be45ed" ],
      local_refs: [ desired_ref, desired_ref ],
      builds: builds
    )

    assert_equal true, service.ensure_current!
    assert_equal 1, builds.length
  end

  test "pinned chaos-ref is an upstream 40-hex commit" do
    ref = File.read(Rails.root.join("agent-runtime/chaos-ref")).strip
    assert_match(/\A[0-9a-f]{40}\z/, ref)
  end

  test "fallback_drift is nil when recorded Chaos commit matches pinned chaos-ref" do
    service = Backup::LocalAgentRuntimeImage.new(
      production_version: -> { "chaos 47.19.3+b172fd58" },
      desired_chaos_ref: -> { "b172fd58106d2e250f6ebdd1c472e359190f08a4" }
    )

    assert_nil service.fallback_drift
  end

  test "fallback_drift is nil when recorded Chaos version has no commit metadata" do
    service = Backup::LocalAgentRuntimeImage.new(
      production_version: -> { "chaos 47.15.0.1795125776" },
      desired_chaos_ref: -> { desired_ref }
    )

    assert_nil service.fallback_drift
  end

  test "fallback_drift reports when pinned chaos-ref differs from live Chaos commit" do
    service = Backup::LocalAgentRuntimeImage.new(
      production_version: -> { "chaos 47.19.3+b172fd58" },
      desired_chaos_ref: -> { "853a26217f4ccdc0e8ea5768f64f593d330160dd" }
    )

    assert_equal(
      {
        pinned_ref: "853a26217f4ccdc0e8ea5768f64f593d330160dd",
        pinned_short: "853a2621",
        recorded_version: "chaos 47.19.3+b172fd58",
        recorded_short: "b172fd58"
      },
      service.fallback_drift
    )
  end

  test "fallback_drift reports a missing or invalid chaos-ref file without raising" do
    Dir.mktmpdir("missing-chaos-ref") do |dir|
      service = Backup::LocalAgentRuntimeImage.new(
        runtime_dir: Pathname(dir),
        production_version: -> { "chaos 47.19.3+b172fd58" }
      )

      drift = service.fallback_drift
      assert_nil drift[:pinned_ref]
      assert_equal "chaos 47.19.3+b172fd58", drift[:recorded_version]
    end
  end

  private

  def desired_ref
    "a" * 40
  end

  def build_service(production_version:, local_versions:, local_refs:, builds:)
    versions = local_versions.dup
    refs = local_refs.dup
    successful_status = Object.new
    successful_status.define_singleton_method(:success?) { true }
    missing_status = Object.new
    missing_status.define_singleton_method(:success?) { false }

    capture3 = lambda do |*command|
      if command.include?("--entrypoint")
        version = versions.shift
        [ version.to_s, "", version ? successful_status : missing_status ]
      else
        assert_equal(
          [
            "docker", "image", "inspect",
            "--format", '{{ index .Config.Labels "house.souls.chaos-ref" }}',
            "helixkit-agent-runtime:local"
          ],
          command
        )
        ref = refs.shift
        [ ref.to_s, "", ref ? successful_status : missing_status ]
      end
    end
    system = lambda do |*command|
      builds << command
      true
    end

    Backup::LocalAgentRuntimeImage.new(docker_guard: -> { true },
      image: "helixkit-agent-runtime:local",
      runtime_dir: Pathname("/tmp/agent-runtime"),
      production_version: -> { production_version },
      desired_chaos_ref: -> { desired_ref },
      capture3: capture3,
      system: system
    )
  end

end
