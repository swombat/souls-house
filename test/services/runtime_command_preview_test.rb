require "test_helper"

class RuntimeCommandPreviewTest < ActiveSupport::TestCase

  test "production image packages the shared policy in build and final stages" do
    dockerfile = Rails.root.join("Dockerfile").read
    assert_includes dockerfile, "COPY agent-runtime/command_preview_policy.json agent-runtime/command_preview_policy.json"
    assert_includes dockerfile, "COPY --from=build --chown=rails:rails /rails/agent-runtime /rails/agent-runtime"
  end

  test "ordinary paths and search arguments survive" do
    [ "git status --short", "cat app/models/agent.rb", "ls -la /home/agent",
      "bundle exec rails test test/models/agent_test.rb", "grep -n runtime app/services/agent_dispatch.rb",
      'rg "two words" app', "cd /home/agent && ls -la" ].each do |preview|
      assert_equal preview, RuntimeCommandPreview.validated(preview)
    end
    [ nil, {}, "git status\n--short", "git status\t--short",
      "git status \e[31m", "git status\u202eSECRET",
      "git status " + "--short " * 300 ].each do |preview|
      assert_nil RuntimeCommandPreview.validated(preview), preview.inspect
    end
  end

  # The runtime redacts first and marks what it dropped; a person should read
  # those marks here, not a second, blanker one.
  test "what the runtime sends is shown as it sent it" do
    commands = [ "rg 'two words' app | head", "python3 - <<'EOF'\nSECRET\nEOF", "curl -H 'A: SECRET' example.test",
      "echo '#{"a long message " * 100}'" ]
    sent = JSON.parse(IO.popen([ "python3", "-B", "-c", <<~PYTHON, commands.to_json, chdir: Rails.root.join("agent-runtime").to_s ], &:read))
      import json, sys
      from command_preview import preview
      print(json.dumps([preview(command) for command in json.loads(sys.argv[1])]))
    PYTHON
    assert_equal "python3 - << [payload hidden]", sent.second
    sent.first(3).each { |preview| assert_equal preview, RuntimeCommandPreview.validated(preview) }
    assert_operator RuntimeCommandPreview.validated(sent.last), :start_with?, 'echo "a long message a long message'
    assert_operator RuntimeCommandPreview.validated(sent.last), :end_with?, "…"
  end

  test "server redacts credential fields and script bodies independently" do
    [ "curl --token SECRET", 'curl -H "Authorization: Bearer SECRET"',
      "curl https://user:SECRET@example.test/status?token=SECRET",
      "python3 -c SECRET", "ruby -eSECRET", "echo password=SECRET",
      "curl --data SECRET", "env KEY=SECRET git status", "echo Bearer SECRET",
      "curl -uuser:SECRET", "bash -lc SECRET", "node --eval=SECRET", "awk SECRET file",
      "timeout 60 python3 -c SECRET", "sudo curl -uuser:SECRET", "docker exec web bash -lc SECRET",
      "timeout 60 bin/rails runner SECRET", "curl --token SECRET << [payload hidden]", 'curl --token "SECRET …' ].each do |preview|
      assert_not_includes RuntimeCommandPreview.validated(preview), "SECRET"
    end
    assert_equal "curl --token [REDACTED]", RuntimeCommandPreview.validated("curl --token SECRET")
  end

end
