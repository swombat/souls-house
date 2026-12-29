require "open3"
require "tempfile"

# Builds a Restic `--exclude-file` for untagged Cargo target directories (#1189)
# inside the backup pause, using the same marker checks as Agents::StorageUsage
# so an exclusion is never broader than the detector that justifies it.
class CargoBackupExcludes

  class Error < StandardError; end

  ROLES = %i[repo work].freeze
  WALK_SECONDS = 300
  HELPER_MEMORY = "256m"
  EXCLUDE_DIR = "/exclude"
  EXCLUDE_PATH = "/exclude/cargo.excludes"
  ROW_PATTERN = %r{\A(cachedir_tag|cargo)\t(/data/(?:repo|work)/[^\0]+)\z}n
  TRAILING_SPACE = /\A(?:\p{Space}|\u0085)\z/

  def self.walk_script(measure_sizes: false)
    emit = if measure_sizes
      <<~'EMIT'
        case "$p" in *"$nl"*) echo "cache-du: newline in path" >&2; exit 4 ;; esac
        out=$(du -sk "$dir") || { echo "cache-du: du failed" >&2; exit 5; }
        printf "%s\t%s\n" "$marker" "$out"
      EMIT
    else
      'printf "%s\t%s\0" "$marker" "$dir"'
    end
    format(WALK_TEMPLATE, emit: emit)
  end

  WALK_TEMPLATE = <<~'SH'.freeze
    status=0
    for root in "$@"; do
      [ -d "$root" ] || { echo "cache-dirs: missing root" >&2; exit 3; }
      find "$root" -xdev \( \
        \( -type f \( -name CACHEDIR.TAG -o -name .rustc_info.json \) \) \
        -o \( -type d -name .fingerprint -prune \) \
      \) -exec sh -c '
        root=$1; shift
        nl="
    "
        real_file() { [ -f "$1" ] && [ ! -L "$1" ]; }
        real_dir() { [ -d "$1" ] && [ ! -L "$1" ]; }
        cargo_root() {
          [ "$1" != "$root" ] || return 1
          [ ! -e "$1/Cargo.toml" ] && [ ! -L "$1/Cargo.toml" ] || return 1
          [ ! -e "$1/.git" ] && [ ! -L "$1/.git" ] || return 1
        }
        for p; do
          case "$p" in *"$nl"*) ;; esac
          case "$p" in
            */CACHEDIR.TAG)
              dir=${p%%/CACHEDIR.TAG}
              [ "$dir" != "$root" ] || continue
              marker=cachedir_tag
              ;;
            */.rustc_info.json)
              dir=${p%%/.rustc_info.json}
              real_file "$dir/CACHEDIR.TAG" && continue
              cargo_root "$dir" || continue
              real_dir "$dir/debug" || real_dir "$dir/release" || real_file "$dir/.cargo-lock" || continue
              marker=cargo
              ;;
            */debug/.fingerprint|*/release/.fingerprint)
              parent=${p%%/.fingerprint}
              real_dir "$parent" || continue
              dir=${parent%%/*}
              real_dir "$dir" || continue
              if real_file "$dir/CACHEDIR.TAG" || real_file "$dir/.rustc_info.json"; then continue; fi
              cargo_root "$dir" || continue
              up=${dir%%/*}
              if real_file "$up/CACHEDIR.TAG"; then continue; fi
              if real_file "$up/.rustc_info.json" && cargo_root "$up" && { real_dir "$up/debug" || real_dir "$up/release" || real_file "$up/.cargo-lock"; }; then continue; fi
              case "$parent" in
                */release) real_dir "$dir/debug/.fingerprint" && continue ;;
              esac
              marker=cargo
              ;;
            *)
              continue
              ;;
          esac
          %{emit}
        done
      ' cache-du "$root" {} + || { echo "cache-dirs: find failed" >&2; status=1; }
    done
    exit "$status"
  SH

  WALK_SCRIPT = walk_script.freeze

  def self.with_volume(agent, &block)
    new(agent).with_volume(&block)
  end

  # Escapes Restic `--exclude-file` syntax: filepath.Match wildcards, `$`
  # environment expansion in readPatternsFromFiles, and trailing TrimSpace.
  def self.escape_pattern(path)
    escaped = path.gsub(/[\\*?\[\]]/) { |ch| "\\#{ch}" }.gsub("$", "$$")
    return escaped unless escaped[-1]&.match?(TRAILING_SPACE)

    "#{escaped[0...-1]}[#{escaped[-1]}]"
  end

  def self.parse_walk_output(raw)
    rows = raw.to_s.b.split("\0").reject(&:empty?).map do |entry|
      match = ROW_PATTERN.match(entry)
      raise Error, "Unreadable Cargo cache walk" unless match

      [ match[1], match[2] ]
    end
    dedupe_cargo_paths(rows).filter_map { |path| encode_pattern(path) }.uniq.sort
  end

  def self.dedupe_cargo_paths(rows)
    by_path = {}
    rows.each do |marker, path|
      by_path[path] = marker if by_path[path] != "cachedir_tag"
    end
    all_paths = by_path.keys
    by_path.filter_map do |path, marker|
      next unless marker == "cargo"
      next if all_paths.any? { |other| path.start_with?("#{other}/".b) }

      path
    end
  end

  def self.encode_pattern(raw_path)
    utf8 = raw_path.dup.force_encoding(Encoding::UTF_8)
    return nil unless utf8.valid_encoding?
    return nil if utf8.include?("\n") || utf8.include?("\r")

    escape_pattern(utf8)
  end

  def initialize(agent)
    @agent = agent
    @resources = Agents::Resources.new(agent)
  end

  def with_volume
    list = patterns
    return yield([], []) if list.empty?

    with_carrier_file("#{list.join("\n")}\n") do |container|
      yield [ "--volumes-from", "#{container}:ro" ], [ "--exclude-file", EXCLUDE_PATH ]
    end
  end

  def patterns
    volumes = Backup::AgentRestic.backed_up_volumes(@agent).slice(*ROLES)
    return [] if volumes.empty?

    out, err, status = Open3.capture3(*walk_command(volumes))
    unless status.success? && err.to_s.empty?
      raise Error, "Cannot inspect resident volumes for untagged Cargo caches"
    end

    self.class.parse_walk_output(out)
  end

  private

  def walk_command(volumes)
    mounts = volumes.flat_map { |role, name| [ "--mount", "type=volume,src=#{name},dst=/data/#{role},readonly" ] }
    roots = volumes.keys.map { |role| "/data/#{role}" }
    [
      "docker", "run", "--rm", "--init", *Backup::AgentRestic.backup_label(@agent),
      "--network", "none", "--read-only", "--memory", HELPER_MEMORY, "--cpus", "1", "--pids-limit", "32",
      *mounts, Backup::AgentRestic::INSPECT_IMAGE,
      "nice", "-n", "19", "timeout", WALK_SECONDS.to_s, "sh", "-c", WALK_SCRIPT, "cargo-excludes", *roots
    ]
  end

  def with_carrier_file(body)
    labels = [ *@resources.labels, "--label", "house.souls.purpose=cargo-excludes" ]
    volume = "#{@resources.container}-excludes-#{SecureRandom.hex(6)}"
    created_volume = false
    container = nil
    begin
      docker!("volume", "create", *labels, volume)
      created_volume = true
      container = create_carrier(labels, volume, body)
      yield container
    ensure
      teardown_carrier(container, created_volume ? volume : nil, $!)
    end
  end

  def create_carrier(labels, volume, body)
    cid = docker!("create", *labels, "--volume", "#{volume}:#{EXCLUDE_DIR}",
      Backup::AgentRestic::INSPECT_IMAGE, "true").strip
    raise Error, "Invalid Cargo exclude carrier identity" unless cid.match?(/\A[0-9a-f]{64}\z/)

    Tempfile.create([ "cargo-excludes-", ".txt" ]) do |file|
      file.chmod(0o600)
      file.write(body)
      file.flush
      docker!("cp", file.path, "#{cid}:#{EXCLUDE_PATH}")
    end
    cid
  end

  def teardown_carrier(container, volume, active_error)
    first_error = drop_docker_object("rm", "-v", container) if container&.match?(/\A[0-9a-f]{64}\z/)
    second_error = drop_docker_object("volume", "rm", volume) if volume
    cleanup_error = first_error || second_error
    raise cleanup_error if cleanup_error && !active_error
  end

  def drop_docker_object(*args)
    docker!(*args)
    nil
  rescue StandardError => error
    Rails.logger.error("Cargo exclude carrier cleanup failed: #{args.join(' ')}")
    error
  end

  def docker!(*args)
    output, _err, status = Open3.capture3("docker", *args)
    raise Error, "Cargo exclude Docker operation failed" unless status.success?

    output
  end

end
