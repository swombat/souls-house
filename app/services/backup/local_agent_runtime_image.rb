module Backup
  class LocalAgentRuntimeImage

    class BuildError < StandardError; end

    # ChaOS >= 47.17.0 emits SemVer build metadata (`chaos 47.17.0+<sha>`);
    # comparing only the numeric prefix treats two builds of the same release
    # as equal (commit provenance is still checked via `house.souls.chaos-ref`).
    VERSION_PATTERN = /\Achaos(?:-cli)?\s+(\d+(?:\.\d+)+)(?:\+([0-9A-Za-z.-]+))?\z/
    COMMIT_METADATA = /\A[0-9a-f]{7,40}\z/

    def self.ensure_current!
      new.ensure_current!
    end

    def self.fallback_drift
      new.fallback_drift
    end

    def initialize(
      image: Agents::Config.default_image,
      runtime_dir: Rails.root.join("agent-runtime"),
      production_version: nil,
      desired_chaos_ref: nil,
      capture3: Open3.method(:capture3),
      system: Kernel.method(:system),
      docker_guard: Agents::DockerLocalGuard.method(:check!)
    )
      @docker_guard = docker_guard
      @image = image
      @runtime_dir = runtime_dir
      @production_version = production_version || method(:latest_recorded_chaos_version)
      @desired_chaos_ref = desired_chaos_ref || method(:pinned_chaos_ref)
      @capture3 = capture3
      @system = system
    end

    def ensure_current!
      @docker_guard.call
      expected_version = production_version.call
      expected_ref = desired_chaos_ref.call
      current_version = local_version
      current_ref = local_chaos_ref

      if current_version.present? && current_ref != expected_ref
        reason = if current_ref.present?
          "its Chaos ref #{current_ref} does not match reviewed commit #{expected_ref}"
        else
          "it has no Chaos ref provenance"
        end
        puts "Rebuilding #{image} because #{reason}..."
        return build_and_verify!(expected_version, expected_ref)
      end

      if current_version.present? && expected_version.blank?
        puts "Could not determine the production Chaos version; keeping local runtime #{current_version}."
        return false
      end

      if current_version.present? && version_at_least?(current_version, expected_version)
        comparison = current_version == expected_version ? "matches" : "is newer than"
        puts "Local agent runtime #{current_version} #{comparison} production #{expected_version}."
        return false
      end

      reason = current_version.present? ? "#{current_version} is older than production #{expected_version}" : "the image is missing"
      puts "Rebuilding #{image} because #{reason}..."
      build_and_verify!(expected_version, expected_ref)
    end

    def fallback_drift
      recorded = production_version.call.to_s
      pinned = safe_pinned_chaos_ref
      return invalid_ref_drift(recorded) unless pinned

      recorded_ref = recorded[VERSION_PATTERN, 2]
      return nil unless recorded_ref&.match?(COMMIT_METADATA)
      return nil if pinned.start_with?(recorded_ref)

      {
        pinned_ref: pinned,
        pinned_short: pinned.first(8),
        recorded_version: recorded,
        recorded_short: recorded_ref.first(8)
      }
    end

    private

    attr_reader :image, :runtime_dir, :production_version, :desired_chaos_ref, :capture3, :system

    def build_and_verify!(expected_version, expected_ref)
      build!(expected_ref)
      rebuilt_version = local_version
      raise BuildError, "Built #{image}, but could not read its Chaos version" if rebuilt_version.blank?
      if expected_version.present? && !version_at_least?(rebuilt_version, expected_version)
        raise BuildError, "Built #{image} with #{rebuilt_version}, older than production #{expected_version}"
      end
      rebuilt_ref = local_chaos_ref
      unless rebuilt_ref == expected_ref
        raise BuildError, "Built #{image} with Chaos ref #{rebuilt_ref.presence || 'unknown'}, expected #{expected_ref}"
      end

      puts "Built #{image} with #{rebuilt_version}."
      true
    end

    def latest_recorded_chaos_version
      AgentRuntimeInteraction
        .where.not(chaos_version: [ nil, "" ])
        .order(finished_at: :desc, id: :desc)
        .pick(:chaos_version)
    end

    def local_version
      stdout, _stderr, status = capture3.call(
        "docker", "run", "--rm", "--entrypoint", "chaos", image, "--version"
      )
      status.success? ? stdout.strip.presence : nil
    end

    def local_chaos_ref
      stdout, _stderr, status = capture3.call(
        "docker", "image", "inspect",
        "--format", '{{ index .Config.Labels "house.souls.chaos-ref" }}',
        image
      )
      status.success? ? stdout.strip.presence : nil
    end

    def safe_pinned_chaos_ref
      desired_chaos_ref.call
    rescue BuildError, Errno::ENOENT
      nil
    end

    def invalid_ref_drift(recorded)
      {
        pinned_ref: nil,
        pinned_short: nil,
        recorded_version: recorded.presence,
        recorded_short: recorded[VERSION_PATTERN, 2]&.first(8)
      }
    end

    def pinned_chaos_ref
      ref = File.read(File.join(runtime_dir, "chaos-ref")).strip
      return ref if ref.match?(/\A[0-9a-f]{40}\z/)

      raise BuildError, "Invalid reviewed Chaos commit in agent-runtime/chaos-ref"
    end

    def version_at_least?(candidate, expected)
      return true if expected.blank?
      return candidate == expected unless candidate.match?(VERSION_PATTERN) && expected.match?(VERSION_PATTERN)

      Gem::Version.new(candidate.match(VERSION_PATTERN)[1]) >=
        Gem::Version.new(expected.match(VERSION_PATTERN)[1])
    end

    def build!(chaos_head)
      success = system.call(
        "docker", "build",
        "--build-arg", "CHAOS_HEAD=#{chaos_head}",
        "-t", image,
        runtime_dir.to_s
      )
      raise BuildError, "Could not build #{image}" unless success
    end

  end
end
