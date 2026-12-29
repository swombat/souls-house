require "test_helper"

class CargoBackupExcludesTest < ActiveSupport::TestCase

  setup do
    @agent = agents(:research_assistant)
    @agent.update_columns(runtime: "external", uuid: SecureRandom.uuid)
    @ok = Struct.new(:success?).new(true)
    @failed = Struct.new(:success?).new(false)
  end

  test "walk script identifies only untagged Cargo targets and spares tagged dirs, volume roots and crates" do
    Dir.mktmpdir do |dir|
      work = File.join(dir, "data", "work")
      repo = File.join(dir, "data", "repo")
      FileUtils.mkdir_p([ work, repo ])

      tagged = File.join(work, "tagged", "target")
      FileUtils.mkdir_p(File.join(tagged, "debug", ".fingerprint"))
      File.write(File.join(tagged, "CACHEDIR.TAG"), "Signature: 8a477f597d28d172789f06886806bc55\n")
      File.write(File.join(tagged, ".rustc_info.json"), "{}\n")

      untagged = File.join(work, "chaos-target")
      FileUtils.mkdir_p(File.join(untagged, "debug", ".fingerprint"))
      File.write(File.join(untagged, ".rustc_info.json"), "{}\n")

      cross = File.join(repo, "cross-target")
      FileUtils.mkdir_p(File.join(cross, "x86_64-unknown-linux-gnu", "release", ".fingerprint"))
      File.write(File.join(cross, ".rustc_info.json"), "{}\n")
      File.write(File.join(cross, ".cargo-lock"), "")

      fp_only = File.join(work, "fp-only")
      FileUtils.mkdir_p(File.join(fp_only, "release", ".fingerprint"))

      not_cargo = File.join(work, "not-cargo")
      FileUtils.mkdir_p(not_cargo)
      File.write(File.join(not_cargo, ".rustc_info.json"), "{}\n")

      crate_dot = File.join(repo, "my-crate")
      FileUtils.mkdir_p(File.join(crate_dot, "debug", ".fingerprint"))
      File.write(File.join(crate_dot, "Cargo.toml"), "[package]\nname = \"my-crate\"\n")
      File.write(File.join(crate_dot, ".rustc_info.json"), "{}\n")

      git_dot = File.join(work, "git-repo")
      FileUtils.mkdir_p(File.join(git_dot, ".git"))
      FileUtils.mkdir_p(File.join(git_dot, "debug", ".fingerprint"))
      File.write(File.join(git_dot, ".rustc_info.json"), "{}\n")

      # CARGO_TARGET_DIR pointed directly at a volume root must never exclude the volume.
      FileUtils.mkdir_p(File.join(work, "debug", ".fingerprint"))
      File.write(File.join(work, ".rustc_info.json"), "{}\n")

      out, err, status = Open3.capture3("sh", "-c", CargoBackupExcludes::WALK_SCRIPT, "cargo-excludes", repo, work)
      assert status.success?
      assert_empty err

      normalized = out.gsub(File.join(dir, "data"), "/data")
      assert_equal [
        "/data/repo/cross-target",
        "/data/work/chaos-target",
        "/data/work/fp-only"
      ], CargoBackupExcludes.parse_walk_output(normalized)
    end
  end

  test "escapes Restic wildcards, dollar variables and trailing whitespace without line injection" do
    raw = [
      "cargo\t/data/work/$RESTIC_PASSWORD/target",
      "cargo\t/data/work/a[1]*?\\b/target ",
      "cargo\t/data/work/inject\n/data/identity/target",
      "cargo\t/data/work/bad-\xFF/target".b
    ].join("\0") + "\0"

    assert_equal [
      "/data/work/$$RESTIC_PASSWORD/target",
      "/data/work/a\\[1\\]\\*\\?\\\\b/target[ ]"
    ], CargoBackupExcludes.parse_walk_output(raw)
  end

  test "creates no carrier volume when no untagged Cargo targets exist" do
    commands = []
    Open3.stub(:capture3, ->(*cmd) { commands << cmd; [ "", "", @ok ] }) do
      CargoBackupExcludes.with_volume(@agent) do |mounts, args|
        assert_empty mounts
        assert_empty args
      end
    end
    assert_equal 1, commands.size
    assert_includes commands.sole, "--read-only"
  end

  test "copies a private exclude file into a labelled carrier and cleans up on failure" do
    cid = "b" * 64
    commands = []
    copied_body = nil
    capture = lambda do |*cmd|
      commands << cmd
      case cmd[1]
      when "run"
        [ "cargo\t/data/work/chaos-target\0", "", @ok ]
      when "create"
        [ cid, "", @ok ]
      when "cp"
        assert_equal 0o600, File.stat(cmd[2]).mode & 0o777
        copied_body = File.read(cmd[2])
        [ "", "", @ok ]
      else
        [ "", "", @ok ]
      end
    end

    Open3.stub(:capture3, capture) do
      assert_raises(RuntimeError) do
        CargoBackupExcludes.with_volume(@agent) do |mounts, args|
          assert_equal [ "--volumes-from", "#{cid}:ro" ], mounts
          assert_equal [ "--exclude-file", "/exclude/cargo.excludes" ], args
          raise "Synthetic backup failure"
        end
      end
    end

    assert_equal "/data/work/chaos-target\n", copied_body
    assert_equal [ "docker", "rm", "-v", cid ], commands[-2]
    assert_equal %w[run volume create cp rm volume], commands.map { |cmd| cmd[1] }
  end

  test "fails closed when the walk exits with stderr or non-zero status" do
    [ [ "", "find: error", @ok ], [ "", "", @failed ] ].each do |response|
      Open3.stub(:capture3, response) do
        assert_raises(CargoBackupExcludes::Error) do
          CargoBackupExcludes.with_volume(@agent) { flunk "must not yield" }
        end
      end
    end
  end

end
