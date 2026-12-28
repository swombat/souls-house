# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "stringio"
require "open3"
require "yaml"
require_relative "../../scripts/lib/code_health"

# The ratchet's own rules (docs/code-health.md). The measuring is stubbed so
# these say what the check does with a number, whatever today's numbers are.
class CodeHealthTest < Minitest::Test

  SETTINGS = { "paths" => %w[app lib], "format" => "ruby", "min_tokens" => 40, "min_lines" => 5 }.freeze

  CONFIG = <<~YAML
    Metrics/AbcSize: { Enabled: true, Max: 30 }
    Metrics/MethodLength: { Enabled: true, Max: 25 }
  YAML

  def data(abc: 10, length: 4, duplicated: 100, files: 1000, settings: SETTINGS, services: 20)
    {
      "structure" => { "services_files" => services },
      "rubocop_metrics" => { "files" => files, "offenders" => { "Metrics/AbcSize" => abc, "Metrics/MethodLength" => length } },
      "duplication" => { "settings" => settings, "files" => files, "lines" => 50_000, "duplicated_lines" => duplicated }
    }
  end

  def setup
    @root = Dir.mktmpdir("code-health")
    write(CodeHealth::RUBOCOP_CONFIG, CONFIG)
    write_baseline(data)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
    File.write(File.join(@root, path), text)
  end

  def write_baseline(baseline)
    write(CodeHealth::BASELINE_PATH, CodeHealth.render_baseline(baseline))
  end

  def git(*args)
    out, status = Open3.capture2e("git", "-c", "user.name=t", "-c", "user.email=t@example.test", *args, chdir: @root)
    assert status.success?, out
  end

  def commit_base
    git("init", "-q")
    git("add", "-A")
    git("commit", "-q", "-m", "base")
  end

  # Runs the real command with the measurement replaced by `measured`.
  def run_check(measured, *argv)
    out = StringIO.new
    measurer = measured.respond_to?(:call) ? measured : ->(*) { measured }
    [ CodeHealth.run(argv, root: @root, out: out, measurer: measurer), out.string ]
  end

  def test_passes_when_every_measure_is_at_its_baseline
    code, out = run_check(data, "check")
    assert_equal 0, code, out
    assert_includes out, "no measure is worse than the baseline"
  end

  def test_fails_when_one_measure_is_above_its_baseline
    code, out = run_check(data(abc: 11), "check")
    assert_equal 1, code
    assert_includes out, "Metrics/AbcSize: 11, baseline 10 (+1)"
  end

  def test_fails_on_new_duplicated_lines
    code, out = run_check(data(duplicated: 106), "check")
    assert_equal 1, code
    assert_includes out, "duplicated_lines: 106, baseline 100 (+6)"
  end

  def test_fails_on_a_new_file_under_app_services
    code, out = run_check(data(services: 21), "check")
    assert_equal 1, code
    assert_includes out, "app/services files: 21, baseline 20 (+1)"
  end

  def test_counts_the_ruby_files_under_app_services
    write("app/services/a.rb", "")
    write("app/services/deep/b.rb", "")
    write("app/services/notes.md", "")
    assert_equal 2, CodeHealth.services_files(@root)
  end

  def test_one_measure_falling_does_not_pay_for_another_rising
    code, out = run_check(data(abc: 5, length: 5), "check")
    assert_equal 1, code
    assert_includes out, "Metrics/MethodLength: 5, baseline 4 (+1)"
  end

  def test_an_improvement_passes_and_asks_for_the_baseline_to_be_lowered
    code, out = run_check(data(abc: 7), "check")
    assert_equal 0, code, out
    assert_includes out, "Metrics/AbcSize: 7, baseline 10"
    assert_includes out, "scripts/code-health update"
  end

  def test_a_measurement_that_saw_too_few_files_fails_though_every_count_fell
    code, out = run_check(data(abc: 0, length: 0, duplicated: 0, files: 12), "check")
    assert_equal 1, code
    assert_includes out, "only 12 files were measured against 1000"
    assert_includes out, "broken measurement"
  end

  def test_a_measurement_that_raises_fails
    code, out = run_check(->(*) { raise CodeHealth::MeasurementError, "rubocop exited 2: boom" }, "check")
    assert_equal 1, code
    assert_includes out, "could not measure: rubocop exited 2: boom"
  end

  def test_a_cop_measured_without_a_baseline_number_fails_and_so_does_a_stale_number
    measured = data
    measured["rubocop_metrics"]["offenders"] = { "Metrics/AbcSize" => 10, "Metrics/ClassLength" => 0 }
    code, out = run_check(measured, "check")
    assert_equal 1, code
    assert_includes out, "Metrics/ClassLength: measured 0, and the baseline has no number for it"
    assert_includes out, "Metrics/MethodLength: the baseline has a number for it, and it is no longer measured"
  end

  def test_a_change_cannot_raise_its_own_baseline
    commit_base
    write_baseline(data(abc: 11))
    code, out = run_check(data(abc: 11), "check", "--base", "HEAD")
    assert_equal 1, code
    assert_includes out, "Metrics/AbcSize: baseline raised from 10 to 11"
  end

  def test_the_same_raise_passes_without_base_which_is_why_ci_passes_it
    write_baseline(data(abc: 11))
    code, _out = run_check(data(abc: 11), "check")
    assert_equal 0, code
  end

  def test_a_lowered_baseline_passes_against_the_base
    commit_base
    write_baseline(data(abc: 8, duplicated: 90))
    code, out = run_check(data(abc: 8, duplicated: 90), "check", "--base", "HEAD")
    assert_equal 0, code, out
  end

  def test_a_changed_limit_redefines_that_cop_only_and_is_said_out_loud
    commit_base
    write(CodeHealth::RUBOCOP_CONFIG, CONFIG.sub("Max: 30", "Max: 20"))
    write_baseline(data(abc: 40))
    code, out = run_check(data(abc: 40), "check", "--base", "HEAD")
    assert_equal 0, code, out
    assert_includes out, "Metrics/AbcSize: new or redefined, so not compared with the base commit"
    refute_includes out, "Metrics/MethodLength: new or redefined"
    refute_includes out, "duplicated_lines: new or redefined"

    write_baseline(data(abc: 40, length: 5))
    code, out = run_check(data(abc: 40, length: 5), "check", "--base", "HEAD")
    assert_equal 1, code
    assert_includes out, "Metrics/MethodLength: baseline raised from 4 to 5"
  end

  def test_a_dropped_measure_is_named
    commit_base
    write(CodeHealth::RUBOCOP_CONFIG, CONFIG.lines.first)
    kept = data
    kept["rubocop_metrics"]["offenders"].delete("Metrics/MethodLength")
    write_baseline(kept)
    code, out = run_check(kept, "check", "--base", "HEAD")
    assert_equal 0, code, out
    assert_includes out, "Metrics/MethodLength: measured on the base commit and no longer measured here"
  end

  def test_a_comment_or_reordering_in_the_limits_file_unlocks_nothing
    commit_base
    write(CodeHealth::RUBOCOP_CONFIG, "# a comment\n" + CONFIG.lines.reverse.join)
    write_baseline(data(abc: 11))
    code, out = run_check(data(abc: 11), "check", "--base", "HEAD")
    assert_equal 1, code
    assert_includes out, "Metrics/AbcSize: baseline raised from 10 to 11"
    refute_includes out, "new or redefined"
  end

  def test_a_changed_all_cops_section_redefines_every_cop
    commit_base
    write(CodeHealth::RUBOCOP_CONFIG, CONFIG + "AllCops: { Exclude: [ 'app/models/**/*' ] }\n")
    code, out = run_check(data, "check", "--base", "HEAD")
    assert_equal 0, code, out
    assert_includes out, "Metrics/AbcSize: new or redefined"
    assert_includes out, "Metrics/MethodLength: new or redefined"
  end

  def test_a_baseline_cannot_shrink_its_file_count_to_fit_a_broken_reading
    commit_base
    broken = data(abc: 0, length: 0, duplicated: 0, files: 12)
    write_baseline(broken)
    code, out = run_check(broken, "check")
    assert_equal 0, code, "without the base commit the shrunk baseline fits its own reading"

    code, out = run_check(broken, "check", "--base", "HEAD")
    assert_equal 1, code
    assert_includes out, "rubocop_metrics: the baseline's file count fell from 1000 to 12"
    assert_includes out, "duplication: the baseline's file count fell from 1000 to 12"
  end

  def test_changed_duplication_settings_do_not_unlock_the_rubocop_numbers
    commit_base
    loose = SETTINGS.merge("min_tokens" => 200)
    write_baseline(data(abc: 11, settings: loose))
    code, out = run_check(data(abc: 11, settings: loose), "check", "--base", "HEAD")
    assert_equal 1, code
    assert_includes out, "Metrics/AbcSize: baseline raised from 10 to 11"
    assert_includes out, "duplicated_lines: new or redefined"
  end

  def test_a_base_without_a_baseline_is_said_and_a_base_that_cannot_be_read_fails
    commit_base
    git("rm", "-q", "--cached", CodeHealth::BASELINE_PATH)
    git("commit", "-q", "-m", "no baseline")
    code, out = run_check(data, "check", "--base", "HEAD")
    assert_equal 0, code, out
    assert_includes out, "HEAD has no config/code_health.yml; this change introduces the baseline."

    code, out = run_check(data, "check", "--base", "no-such-ref")
    assert_equal 1, code
    assert_includes out, "could not measure: git ls-tree"
  end

  def test_update_lowers_the_baseline_and_refuses_to_raise_it
    code, = run_check(data(abc: 7), "update")
    assert_equal 0, code
    assert_equal 7, CodeHealth.load_baseline(@root).dig("rubocop_metrics", "offenders", "Metrics/AbcSize")

    code, out = run_check(data(abc: 9), "update")
    assert_equal 1, code
    assert_includes out, "Metrics/AbcSize: 9, baseline 7 (+2)"
    assert_equal 7, CodeHealth.load_baseline(@root).dig("rubocop_metrics", "offenders", "Metrics/AbcSize")
  end

  def test_update_refuses_a_broken_measurement_even_when_rebaselining
    code, out = run_check(data(abc: 0, files: 3), "update", "--rebaseline")
    assert_equal 1, code
    assert_includes out, "broken measurement"
    assert_equal 10, CodeHealth.load_baseline(@root).dig("rubocop_metrics", "offenders", "Metrics/AbcSize")
  end

  def test_an_unparsable_file_is_a_failed_measurement_not_zero_offenders
    report = {
      "summary" => { "inspected_file_count" => 1 },
      "files" => [ { "path" => "app/models/x.rb", "offenses" => [ { "cop_name" => "Lint/Syntax", "message" => "unexpected token" } ] } ]
    }
    error = assert_raises(CodeHealth::MeasurementError) { CodeHealth.rubocop_result(report, [ "Metrics/AbcSize" ]) }
    assert_includes error.message, "app/models/x.rb: Lint/Syntax"
  end

  # The real RuboCop, in a scratch tree: an executable outside app/ and lib/
  # is Ruby by its shebang, and must not be measured.
  def test_rubocop_measures_app_and_lib_and_not_executables_elsewhere
    offender = "def tangle(a, b, c, d, e, f, g)\n  a\nend\n"
    write(CodeHealth::RUBOCOP_CONFIG, "AllCops: { DisabledByDefault: true }\nMetrics/ParameterLists: { Enabled: true, Max: 5 }\n")
    write("app/models/thing.rb", offender)
    write("lib/tasks/thing.rake", offender)
    write("scripts/tool", "#!/usr/bin/env ruby\n#{offender}")
    gemfile, ENV["BUNDLE_GEMFILE"] = ENV["BUNDLE_GEMFILE"], File.expand_path("../../Gemfile", __dir__)
    assert_equal({ "files" => 2, "offenders" => { "Metrics/ParameterLists" => 2 } }, CodeHealth.measure_rubocop(@root))
  ensure
    ENV["BUNDLE_GEMFILE"] = gemfile
  end

  def test_every_enabled_metrics_cop_in_the_real_config_has_a_number_in_the_real_baseline
    root = File.expand_path("../..", __dir__)
    assert_equal CodeHealth.enabled_cops(root), CodeHealth.load_baseline(root).dig("rubocop_metrics", "offenders").keys.sort
  end

end
