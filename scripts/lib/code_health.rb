# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"
require "yaml"

# The code-health ratchet (docs/code-health.md). It takes three measures of the
# Ruby under app/ and lib/ and compares them with config/code_health.yml:
#
#   * offenders per RuboCop Metrics cop, with the limits in .rubocop-metrics.yml
#   * duplicated lines found by jscpd
#   * the number of Ruby files under app/services, which shrinks and never grows
#
# Three things fail it: a measure above its baseline, a baseline above the one
# on the base commit (so a change cannot raise its own ceiling), and a
# measurement that did not really run (a run that saw too few files would
# otherwise look like an improvement).
module CodeHealth

  BASELINE_PATH = "config/code_health.yml"
  RUBOCOP_CONFIG = ".rubocop-metrics.yml"
  # Passed to RuboCop explicitly. Left to itself it also picks up every Ruby
  # executable in bin/ and scripts/ by its shebang, and a change to those does
  # not run the suite this check lives in.
  RUBOCOP_PATHS = %w[app lib].freeze
  # A measurement that inspects fewer files than this share of the baseline's
  # file count is treated as broken, not as a smaller code base.
  FILE_FLOOR = 0.9

  class MeasurementError < StandardError; end

  # One comparable number. `definition` is whatever decides what the number
  # means; two readings are only compared when their definitions are equal.
  Reading = Struct.new(:name, :value, :definition, keyword_init: true)

  module_function

  # ---- measuring ----------------------------------------------------------

  def measure(root, baseline)
    {
      "rubocop_metrics" => measure_rubocop(root),
      "duplication" => measure_duplication(root, baseline.fetch("duplication").fetch("settings")),
      "structure" => { "services_files" => services_files(root) }
    }
  end

  def services_files(root)
    Dir.glob("app/services/**/*.rb", base: root).size
  end

  def measure_rubocop(root)
    out, err, status = Open3.capture3(
      "bundle", "exec", "rubocop", "--config", RUBOCOP_CONFIG, "--format", "json", "--cache", "false",
      *RUBOCOP_PATHS, chdir: root
    )
    # RuboCop exits 0 with no offenses and 1 with offenses; anything else is an error.
    raise MeasurementError, "rubocop exited #{status.exitstatus}: #{err.strip[0, 500]}" unless [ 0, 1 ].include?(status.exitstatus)

    rubocop_result(JSON.parse(out), enabled_cops(root))
  rescue JSON::ParserError => e
    raise MeasurementError, "rubocop did not print JSON: #{e.message[0, 200]}"
  end

  def rubocop_config(root)
    YAML.safe_load_file(File.join(root, RUBOCOP_CONFIG))
  end

  def enabled_cops(root)
    rubocop_config(root).select { |name, settings| name.start_with?("Metrics/") && settings["Enabled"] }.keys.sort
  end

  def rubocop_result(report, cops)
    counts = cops.to_h { |cop| [ cop, 0 ] }
    report.fetch("files").each do |file|
      file.fetch("offenses").each do |offense|
        cop = offense.fetch("cop_name")
        # A file RuboCop cannot parse reports Lint/Syntax and no metrics at all.
        raise MeasurementError, "#{file['path']}: #{cop}: #{offense['message']}" unless counts.key?(cop)

        counts[cop] += 1
      end
    end
    { "files" => report.fetch("summary").fetch("inspected_file_count"), "offenders" => counts }
  end

  def measure_duplication(root, settings)
    Dir.mktmpdir("code-health-jscpd") do |dir|
      command = [
        File.join(root, "node_modules/.bin/jscpd"), *settings.fetch("paths"),
        "--format", settings.fetch("format"),
        "--min-tokens", settings.fetch("min_tokens").to_s, "--min-lines", settings.fetch("min_lines").to_s,
        "--reporters", "json", "--output", dir, "--silent"
      ]
      _out, err, status = Open3.capture3(*command, chdir: root)
      raise MeasurementError, "jscpd exited #{status.exitstatus}: #{err.strip[0, 500]}" unless status.success?

      duplication_result(JSON.parse(File.read(File.join(dir, "jscpd-report.json"))), settings)
    end
  rescue Errno::ENOENT, JSON::ParserError, KeyError => e
    raise MeasurementError, "jscpd gave no usable report (#{e.class}: #{e.message[0, 200]}); run `bun install` first"
  end

  def duplication_result(report, settings)
    total = report.fetch("statistics").fetch("total")
    {
      "settings" => settings,
      "files" => total.fetch("sources"),
      "lines" => total.fetch("lines"),
      "duplicated_lines" => total.fetch("duplicatedLines")
    }
  end

  # ---- comparing ----------------------------------------------------------

  # The comparable numbers in a baseline or a measurement. `config` is the
  # parsed .rubocop-metrics.yml the numbers were taken under: a cop's definition
  # is its own settings plus AllCops, so a comment changes nothing and a changed
  # limit redefines that one cop.
  def readings(data, config = {})
    offenders = data.fetch("rubocop_metrics").fetch("offenders").map do |cop, count|
      Reading.new(name: cop, value: count, definition: [ config[cop], config["AllCops"] ])
    end
    duplication = data.fetch("duplication")
    offenders << Reading.new(
      name: "duplicated_lines", value: duplication.fetch("duplicated_lines"), definition: duplication.fetch("settings")
    )
    offenders << Reading.new(
      name: "app/services files", value: data.fetch("structure").fetch("services_files"), definition: "app/services/**/*.rb"
    )
  end

  # Problems that mean the measurement itself cannot be trusted.
  def measurement_problems(measured, baseline)
    %w[rubocop_metrics duplication].filter_map do |section|
      seen = measured.fetch(section).fetch("files")
      expected = baseline.fetch(section).fetch("files")
      next if seen >= expected * FILE_FLOOR

      "#{section}: only #{seen} files were measured against #{expected} in the baseline. " \
        "That is a broken measurement, not an improvement."
    end
  end

  # Measures that are worse than the committed baseline, or missing from it.
  def regressions(measured, baseline)
    allowed = readings(baseline).to_h { |reading| [ reading.name, reading.value ] }
    problems = readings(measured).filter_map do |reading|
      ceiling = allowed.delete(reading.name)
      next "#{reading.name}: measured #{reading.value}, and the baseline has no number for it" if ceiling.nil?
      next if reading.value <= ceiling

      "#{reading.name}: #{reading.value}, baseline #{ceiling} (+#{reading.value - ceiling})"
    end
    problems + allowed.keys.map { |name| "#{name}: the baseline has a number for it, and it is no longer measured" }
  end

  # Baseline numbers that are higher than on the base commit. A number whose
  # definition changed is not comparable and is reported as a note instead, and
  # so is a measure that was dropped: neither may pass without being named.
  def raised_ceilings(head_readings, base_readings)
    base = base_readings.to_h { |reading| [ reading.name, reading ] }
    problems = []
    notes = []
    head_readings.each do |reading|
      before = base[reading.name]
      if before.nil? || before.definition != reading.definition
        notes << "#{reading.name}: new or redefined, so not compared with the base commit"
      elsif reading.value > before.value
        problems << "#{reading.name}: baseline raised from #{before.value} to #{reading.value}"
      end
    end
    gone = base.keys - head_readings.map(&:name)
    notes += gone.map { |name| "#{name}: measured on the base commit and no longer measured here" }
    [ problems, notes ]
  end

  # Baseline file counts that fell below FILE_FLOOR of the base commit's. The
  # floor in `measurement_problems` trusts the baseline's own count, so a change
  # that shrank that count to fit a broken reading would pass without this.
  def shrunk_file_counts(head, base)
    comparable = {
      "rubocop_metrics" => head[:config]["AllCops"] == base[:config]["AllCops"],
      "duplication" => head[:data].dig("duplication", "settings") == base[:data].dig("duplication", "settings")
    }
    comparable.select { |_section, same| same }.keys.filter_map do |section|
      now = head[:data].fetch(section).fetch("files")
      before = base[:data].fetch(section).fetch("files")
      "#{section}: the baseline's file count fell from #{before} to #{now}" if now < before * FILE_FLOOR
    end
  end

  def improvements(measured, baseline)
    allowed = readings(baseline).to_h { |reading| [ reading.name, reading.value ] }
    readings(measured).filter_map do |reading|
      ceiling = allowed[reading.name]
      "#{reading.name}: #{reading.value}, baseline #{ceiling}" if ceiling && reading.value < ceiling
    end
  end

  # ---- git ----------------------------------------------------------------

  # The baseline and the RuboCop limits committed at `ref`, or nil when that
  # commit has no baseline at all. Any other git failure raises: "could not
  # look" must never be read as "there was nothing there".
  def base_snapshot(root, ref)
    baseline = git_file(root, ref, BASELINE_PATH)
    return nil if baseline.nil?

    { data: YAML.safe_load(baseline), config: YAML.safe_load(git_file(root, ref, RUBOCOP_CONFIG).to_s) || {} }
  end

  def git_file(root, ref, path)
    listing = git(root, "ls-tree", "--name-only", ref, "--", path)
    return nil if listing.strip.empty?

    git(root, "show", "#{ref}:#{path}")
  end

  def git(root, *args)
    out, err, status = Open3.capture3("git", "-c", "safe.directory=#{File.expand_path(root)}", *args, chdir: root)
    raise MeasurementError, "git #{args.join(' ')} failed: #{err.strip[0, 300]}" unless status.success?

    out
  end

  # ---- the command --------------------------------------------------------

  def load_baseline(root)
    YAML.safe_load_file(File.join(root, BASELINE_PATH))
  rescue Errno::ENOENT
    raise MeasurementError, "#{BASELINE_PATH} is missing"
  end

  # `measurer` is the seam the tests use: anything that answers
  # call(root, baseline) with what `measure` would return.
  def run(argv, root:, out: $stdout, measurer: method(:measure))
    command = argv.first&.start_with?("-") ? "check" : (argv.shift || "check")
    case command
    when "check" then check(root, measurer, base: option(argv, "--base"), out: out)
    when "update" then update(root, measurer, rebaseline: argv.include?("--rebaseline"), out: out)
    else
      out.puts "usage: scripts/code-health [check [--base REF] | update [--rebaseline]]"
      2
    end
  rescue MeasurementError => e
    out.puts "code-health could not measure: #{e.message}"
    1
  end

  def option(argv, name)
    index = argv.index(name)
    index && argv[index + 1]
  end

  def check(root, measurer, base:, out:)
    baseline = load_baseline(root)
    measured = measurer.call(root, baseline)
    report(measured, baseline, out)
    problems = measurement_problems(measured, baseline) + regressions(measured, baseline)
    problems += base_problems(root, base, baseline, out) if base
    return finish(problems, out) if problems.any?

    better = improvements(measured, baseline)
    out.puts "", "Better than the baseline; lower it with `scripts/code-health update`:", *better.map { |line| "  #{line}" } if better.any?
    out.puts "", "Code health: no measure is worse than the baseline."
    0
  end

  def base_problems(root, base, baseline, out)
    before = base_snapshot(root, base)
    if before.nil?
      out.puts "", "#{base} has no #{BASELINE_PATH}; this change introduces the baseline."
      return []
    end

    current = { data: baseline, config: rubocop_config(root) }
    problems, notes = raised_ceilings(readings(current[:data], current[:config]), readings(before[:data], before[:config]))
    out.puts "", *notes if notes.any?
    problems + shrunk_file_counts(current, before)
  end

  def finish(problems, out)
    out.puts "", "Code health check failed:", *problems.map { |line| "  #{line}" }
    out.puts "", "The count of offenders goes down and never up. See docs/code-health.md."
    1
  end

  def report(measured, baseline, out)
    allowed = readings(baseline).to_h { |reading| [ reading.name, reading.value ] }
    out.puts format("%-32s %9s %9s", "measure", "measured", "baseline")
    readings(measured).each do |reading|
      out.puts format("%-32s %9d %9s", reading.name, reading.value, allowed[reading.name] || "none")
    end
    duplication = measured.fetch("duplication")
    share = 100.0 * duplication.fetch("duplicated_lines") / duplication.fetch("lines")
    out.puts format("duplicated lines are %.2f%% of %d Ruby lines", share, duplication.fetch("lines"))
  end

  def update(root, measurer, rebaseline:, out:)
    baseline = load_baseline(root)
    measured = measurer.call(root, baseline)
    problems = measurement_problems(measured, baseline)
    problems += regressions(measured, baseline) unless rebaseline
    return finish(problems, out) if problems.any?

    File.write(File.join(root, BASELINE_PATH), render_baseline(measured))
    out.puts "Wrote #{BASELINE_PATH}."
    0
  end

  def render_baseline(measured)
    header = <<~TEXT
      # The code-health baseline: what scripts/code-health measured when this file
      # was last written. A measure may be lower than its number here and never
      # higher, and a number here may not rise against the same file on the base
      # commit. Lower it with `scripts/code-health update`. docs/code-health.md
      # says what each measure is and why.
    TEXT
    header + measured.to_yaml.delete_prefix("---\n")
  end

end
