require "test_helper"
require "tmpdir"

# Exercises trigger_shim.py's persistent-session machinery (sidecar records,
# JSONL event parsing, resume-or-fresh decision, stale-marker guard) by
# driving the Python module directly, with CHAOS_BIN pointed at a fake chaos
# script. Mirrors the harness style of trigger_shim_prompt_test.rb.
class TriggerShimSessionTest < ActiveSupport::TestCase

  test "a model the CLI refuses is classified before quota and auth" do
    out = run_shim_python(<<~PY)
      refused = (
          'antigravity_runtime_failed: Print mode: invalid model selection (--model "gemini-4-argon-medium" --effort ""): '
          'model gemini-4-argon-medium is not recognized as a known model or custom model in settings\\n'
          'Available models:\\nGemini 3.8 Flash (High)'
      )
      results = [
          mod.classify_provider_error({"status": "error", "stdout": refused}, "gemini"),
          mod.classify_provider_error({"status": "error", "stdout": refused + "\\nfailed: 401 unauthorized"}, "gemini"),
          mod.classify_provider_error({"status": "ok", "stdout": refused}, "gemini"),
          mod.classify_provider_error({"status": "error", "stdout": "429 too many requests"}, "gemini"),
      ]
      print(json.dumps(results))
    PY
    assert_equal [ "model_unavailable", "model_unavailable", nil, "subscription_limit" ], JSON.parse(out)
  end

  test "Antigravity inherits the remaining turn budget on fresh and resumed runs only" do
    out = run_shim_python(<<~PY)
      import types
      calls = []
      mod.subprocess.run = lambda *args, **kwargs: calls.append(kwargs)
      mod.time.monotonic = lambda: 100
      mod._activity_context.turn_deadline = 86500
      for resume in (None, "synthetic-session"):
          mod.run_chaos("gemini-3.8-flash", 86400, "hello", True,
                        provider="gemini", auth_mode="oauth_account", resume_id=resume)
          assert calls[-1]["env"]["CHAOS_AGY_PRINT_TIMEOUT_SECONDS"] == "86365"
          assert calls[-1]["timeout"] == 86400
      mod.time.monotonic = lambda: 86500 - 120
      mod.run_chaos("gemini-3.8-flash", 86400, "fallback", True,
                    provider="gemini", auth_mode="oauth_account")
      assert calls[-1]["timeout"] == 120
      assert calls[-1]["env"]["CHAOS_AGY_PRINT_TIMEOUT_SECONDS"] == "85"
      for provider, auth in (("gemini", "api_key"), ("openai", "api_key"), ("anthropic", "oauth_account")):
          mod.run_chaos("synthetic", 86400, "hello", True, provider=provider, auth_mode=auth)
          assert "CHAOS_AGY_PRINT_TIMEOUT_SECONDS" not in calls[-1]["env"]
      mod.time.monotonic = lambda: 86501
      count = len(calls)
      try:
          mod.run_chaos("synthetic", 86400, "late fallback", True)
          raise AssertionError("expired turn was allowed to start")
      except mod.subprocess.TimeoutExpired:
          pass
      assert len(calls) == count
      print(json.dumps(True))
    PY
    assert_equal true, JSON.parse(out)
  end

  test "trigger validates timeout and clears its invocation-local deadline" do
    out = run_shim_python(<<~PY)
      import types
      mod.graph_memory_notice = lambda payload: None
      mod.time.monotonic = lambda: 100
      def capture(*args, **kwargs):
          assert mod._activity_context.turn_deadline == 86500
          return {"status": "ok"}
      mod.legacy_trigger = capture
      payload = {"session_id": "test", "request": "hello", "timeout_secs": 86400}
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: payload)
      assert mod.trigger() == {"status": "ok"}
      assert mod._activity_context.turn_deadline is None
      for invalid in (0, -1, 86401, True, 1.5, "86400", None):
          payload["timeout_secs"] = invalid
          assert mod.trigger()[1] == 400
      print(json.dumps(True))
    PY
    assert_equal true, JSON.parse(out)
  end

  test "concurrent session registration is atomic and excludes itself" do
    out = run_shim_python(<<~PY)
      import concurrent.futures, threading
      barrier = threading.Barrier(8)
      def register(i):
          barrier.wait()
          return mod._register_running_session(f"private-session-{i}")
      with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
          counts = list(pool.map(register, range(8)))
      assert sorted(counts) == list(range(8)), counts
      assert mod._register_running_session("private-session-0") == 7
      notice = mod.sibling_sessions_notice(7)
      assert "private-session" not in notice
      for i in range(8):
          mod._unregister_running_session(f"private-session-{i}")
      mod._unregister_running_session("already-gone")
      assert not mod._running_sessions
      assert mod.sibling_sessions_notice(0) is None
      print(json.dumps(True))
    PY

    assert_equal true, JSON.parse(out)
  end

  test "a heartbeat trigger carries no usage forecast; other triggers do" do
    out = run_shim_python(<<~PY)
      import types
      mod.graph_memory_notice = lambda payload: None
      snapshot = {"provider": "anthropic", "status": "ok", "windows": []}
      mod.subscription_usage = lambda provider, model: snapshot
      seen = {}
      def capture(*args, **kwargs):
          seen[kind] = kwargs.get("subscription_snapshot", "missing")
          return {"status": "ok"}
      mod.legacy_trigger = capture
      mod.persistent_trigger = capture
      for kind in ("wake", "conversation"):
          payload = {
              "session_id": f"usage-{kind}", "request": "full", "trigger_kind": kind,
              "auth_mode": "oauth_account", "provider": "anthropic",
          }
          mod.request = types.SimpleNamespace(
              headers={"Authorization": "Bearer tr_test"},
              get_json=lambda silent=True: payload,
          )
          assert mod.trigger() == {"status": "ok"}
      print(json.dumps({"wake": seen["wake"], "conversation": seen["conversation"] is snapshot}))
    PY

    result = JSON.parse(out)
    assert_nil result["wake"], "a heartbeat carries no usage forecast (JoXGbY)"
    assert result["conversation"], "other triggers keep the usage notice"
  end

  test "trigger still refuses a limited subscription on a heartbeat" do
    out = run_shim_python(<<~PY)
      import types
      mod.graph_memory_notice = lambda payload: None
      mod.subscription_usage = lambda provider, model: {"provider": "anthropic", "status": "limited", "windows": []}
      called = []
      mod.legacy_trigger = lambda *a, **k: called.append(1) or {"status": "ok"}
      payload = {"session_id": "usage-limited", "request": "full", "trigger_kind": "wake",
                 "auth_mode": "oauth_account", "provider": "anthropic"}
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: payload,
      )
      response, code = mod.trigger()
      print(json.dumps({"code": code, "called": bool(called)}))
    PY

    assert_equal({ "code" => 429, "called" => false }, JSON.parse(out))
  end

  test "trigger includes sibling count in full and resume prompts and cleans up" do
    out = run_shim_python(<<~PY)
      import types
      mod._register_running_session("private-sibling")
      mod.graph_memory_notice = lambda payload: None
      calls = []
      def capture(*args, **kwargs):
          calls.append(args)
          return {"status": "ok"}
      mod.legacy_trigger = capture
      mod.persistent_trigger = capture
      for persistent in (False, True):
          payload = {
              "session_id": "current", "request": "full", "request_delta": "delta",
              "persistent_session": persistent,
              "conversation_id": "private-room", "requested_by": "private-person",
          }
          mod.request = types.SimpleNamespace(
              headers={"Authorization": "Bearer tr_test"},
              get_json=lambda silent=True: payload,
          )
          assert mod.trigger() == {"status": "ok"}
          args = calls[-1]
          assert "trigger start: 1." in args[1]
          assert "private-" not in args[1]
          if persistent:
              assert "trigger start: 1." in args[2]
          assert mod._running_sessions == {"private-sibling"}
          lock = mod._lock_for("current")
          assert lock.acquire(blocking=False)
          before = len(calls)
          try:
              assert mod.trigger()[1] == 409
              assert len(calls) == before
              assert mod._running_sessions == {"private-sibling"}
          finally:
              lock.release()
      mod._unregister_running_session("private-sibling")
      mod.trigger()
      assert calls[-1][1:3] == ("full", "delta")
      print(json.dumps(True))
    PY

    assert_equal true, JSON.parse(out)
  end

  test "trigger failures clear sibling registration and release the session lock" do
    out = run_shim_python(<<~PY)
      import types
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {"session_id": "current", "request": "full"},
      )
      def fail(*args, **kwargs):
          raise RuntimeError("synthetic failure")
      for stage in ("notice", "memory", "execution"):
          mod.sibling_sessions_notice = fail if stage == "notice" else lambda count: None
          mod.graph_memory_notice = fail if stage == "memory" else lambda payload: None
          mod.legacy_trigger = fail
          try:
              mod.trigger()
              raise AssertionError("failure expected")
          except RuntimeError as error:
              assert str(error) == "synthetic failure"
          assert not mod._running_sessions
          lock = mod._lock_for("current")
          assert lock.acquire(blocking=False)
          lock.release()
      print(json.dumps(True))
    PY

    assert_equal true, JSON.parse(out)
  end

  test "runtime image includes the journald companion required for resume" do
    dockerfile = Rails.root.join("agent-runtime/Dockerfile").read
    entrypoint = Rails.root.join("agent-runtime/entrypoint.sh").read
    assert_match(/cargo build .*--bin chaos_journald/, dockerfile)
    assert_includes dockerfile, "COPY --from=builder /usr/local/bin/chaos_journald /usr/local/bin/chaos_journald"
    assert_includes entrypoint, "gosu agent chaos_journald"
    assert_includes entrypoint, '--db "$CHAOS_JOURNALD_DB"'
  end

  test "first boot hands the directories it creates to the agent user" do
    # On a brand-new state volume the ownership pass must come after the
    # directories it covers exist, or state/antigravity stays root-owned 0700
    # and the Antigravity sign-in fails with PermissionError (Reed, 23 Nov).
    entrypoint = Rails.root.join("agent-runtime/entrypoint.sh").read
    chown_loop = entrypoint.index('for path in "$AGENT_HOME/identity" "$AGENT_HOME/.chaos" "$AGENT_REPO_PATH" "$AGENT_HOME/state"; do')
    assert chown_loop, "the boot ownership pass is missing"
    assert_match(/for path in [^\n]*; do\n\s+if \[ -d "\$path" \]; then\n\s+chown -R 1000:1000 "\$path"/, entrypoint[chown_loop..])

    # The work volume is owned at its top before the shim, and repaired in the
    # background below it: never walked recursively on the boot path (#1254).
    work_top = entrypoint.index('chown -h 1000:1000 "$AGENT_HOME/work"')
    assert work_top, "the work volume's top directory is no longer handed over at boot"
    assert_operator entrypoint.index('"$AGENT_HOME/work"'), :<, work_top, "work is created after it is handed over"
    repair = entrypoint.index("work_ownership_repair.py")
    assert_operator work_top, :<, repair
    assert_match(/nice -n 19 ionice -c 3 python3 [^\n]*work_ownership_repair\.py \\\n\s+"\$AGENT_HOME\/work" "\$AGENT_HOME\/state" "\$WORK_REPAIR_BOOT" <\/dev\/null >\/dev\/null &\n/, entrypoint)
    assert_operator repair, :<, entrypoint.index('exec gosu agent "$@"')
    assert_operator entrypoint.index('rm -f "$AGENT_HOME/state/work-ownership-repair.json"'), :<, repair, "an old receipt survives into this boot"
    entrypoint.scan(/^\s*chown -R [^\n]*/).each do |line|
      refute_includes line, "$AGENT_HOME/work", "a recursive chown walks the work volume at boot again"
    end
    assert_includes Rails.root.join("agent-runtime/Dockerfile").read, "work_ownership_repair.py resident_on_boot.py /usr/local/share/helixkit-agent/"

    [
      '"$AGENT_HOME/state/claude"',
      '"$AGENT_HOME/state/antigravity"',
      '"$AGENT_REPO_PATH/.chaos"',
      '"$AGENT_HOME/work"',
      '"$AGENT_HOME/identity/automation"'
    ].each do |dir|
      created = entrypoint.index(dir)
      assert created, "#{dir} is no longer created at boot"
      assert_operator created, :<, chown_loop, "#{dir} is created after the ownership pass"
    end
    assert_operator entrypoint.index("chmod 0700 \"$AGENT_HOME/state\""), :<, chown_loop
  end

  test "runtime config installs missing providers through database settings" do
    entrypoint = Rails.root.join("agent-runtime/entrypoint.sh").read
    settings = Rails.root.join("agent-runtime/runtime_settings.py").read

    assert_includes entrypoint, "gosu agent python3 /usr/local/share/helixkit-agent/runtime_settings.py"
    Agents::Sandbox::CHAOS_RUNTIME_PROVIDER_IDS.each do |provider|
      if provider == "house"
        assert_includes settings, '"model_providers.house"'
        assert_includes settings, '"env_key": "SOULSHOUSE_BEARER_TOKEN"'
      else
        assert_includes settings, %Q("#{provider}":)
      end
    end
    assert_includes settings, "https://generativelanguage.googleapis.com/v1beta/openai"
    assert_includes settings, "https://openrouter.ai/api/v1"
    assert_includes settings, 'run(home, "set", f"model_providers.{name}"'
  end

  test "Claude subscription usage uses CodexBar's OAuth fetcher" do
    out = run_shim_python(<<~PY)
      calls = []
      mod._anthropic_account_status = lambda: {"status": "connected"}
      mod._anthropic_subscription_env = lambda: {"CLAUDE_CONFIG_DIR": "/tmp/claude"}
      def capture(provider, env, source="cli"):
          calls.append({"provider": provider, "source": source, "env": env})
          return {"usage": {}}
      mod._codexbar_usage = capture
      mod.probe_claude_usage("anthropic", "claude-opus-5")
      print(json.dumps(calls))
    PY

    calls = JSON.parse(out)
    assert_equal "claude", calls.dig(0, "provider")
    assert_equal "oauth", calls.dig(0, "source")
    assert_equal "/tmp/claude", calls.dig(0, "env", "CLAUDE_CONFIG_DIR")
  end

  test "Gemini subscription usage reads Antigravity /usage JSON directly" do
    out = run_shim_python(<<~PY)
      import subprocess
      calls = []
      mod._agy_available = lambda: True
      mod._antigravity_oauth_token_fingerprint = lambda: (1, 10)
      payload = {
          "status": "SUCCESS",
          "command": {
              "name": "usage",
              "data": {
                  "groups": [{
                      "name": "Gemini Models",
                      "buckets": [
                          {"id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.98, "reset_time": "2026-11-30T20:05:33Z"},
                          {"id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 0.94, "reset_time": "2026-11-24T01:05:33Z"},
                      ],
                  }],
              },
          },
      }
      def fake_run(cmd, **kwargs):
          calls.append(cmd)
          return subprocess.CompletedProcess(cmd, 0, json.dumps(payload), "")
      mod.subprocess.run = fake_run
      raw = mod.probe_antigravity_usage("gemini", "gemini-4-neon")
      normalized = mod.normalize_subscription_usage(raw, "gemini", "gemini-4-neon")
      print(json.dumps({"cmd": calls[0], "normalized": normalized}))
    PY

    result = JSON.parse(out)
    assert_includes result["cmd"], "/usage"
    assert_equal "available", result.dig("normalized", "status")
    assert_equal [ "Gemini 5-hour", "Gemini weekly" ], result.dig("normalized", "windows").map { |w| w["label"] }
  end

  test "subscription notice uses the selected Gemini pool and repeats only hourly per session" do
    out = run_shim_python(<<~PY)
      from datetime import datetime, timedelta, timezone
      now = datetime(2026, 8, 31, 8, 0, tzinfo=timezone.utc)
      snapshot = {
          "provider": "gemini",
          "model": "gemini-2.5-pro",
          "status": "available",
          "windows": [
              {
                  "id": "gemini-weekly",
                  "label": "Gemini weekly",
                  "remaining_percent": 15,
                  "resets_at": (now + timedelta(days=3)).isoformat(),
                  "blocking": True,
              },
              {
                  "id": "claude-weekly",
                  "label": "Claude/GPT weekly",
                  "remaining_percent": 100,
                  "resets_at": (now + timedelta(days=6)).isoformat(),
                  "blocking": False,
              },
          ],
      }
      recent = {"subscription_notice_at": (now - timedelta(minutes=59)).isoformat()}
      old = {"subscription_notice_at": (now - timedelta(minutes=61)).isoformat()}
      print(json.dumps({
          "notice": mod.subscription_usage_notice(snapshot, now=now),
          "recent": mod.due_subscription_usage_notice(snapshot, recent, now=now),
          "old": mod.due_subscription_usage_notice(snapshot, old, now=now),
      }))
    PY

    result = JSON.parse(out)
    assert_includes result["notice"], "15% remaining"
    assert_not_includes result["notice"], "Claude/GPT"
    assert_nil result["recent"]
    assert_includes result["old"], "15% remaining"
  end

  test "subscription notice appears when projected weekly usage exceeds one hundred percent" do
    out = run_shim_python(<<~PY)
      from datetime import datetime, timedelta, timezone
      now = datetime(2026, 8, 31, 8, 0, tzinfo=timezone.utc)
      snapshot = {
          "provider": "anthropic",
          "model": "claude-sonnet-4-5",
          "status": "available",
          "windows": [{
              "id": "weekly",
              "label": "Weekly",
              "remaining_percent": 40,
              "resets_at": (now + timedelta(days=3.5)).isoformat(),
              "blocking": True,
          }],
      }
      print(json.dumps(mod.subscription_usage_notice(snapshot, now=now)))
    PY

    notice = JSON.parse(out)
    assert_includes notice, "Predicted seven-day usage: 120%"
  end

  test "auth mode changes roll persistent sessions" do
    out = run_shim_python(<<~PY)
      record = {
        "schema_version": mod.SIDECAR_SCHEMA_VERSION,
        "provider": "openai",
        "model": "gpt-5",
        "auth_mode": "api_key",
        "identity_fingerprint": mod.identity_fingerprint(),
        "runtime_context_fingerprint": mod.runtime_context_fingerprint(),
      }
      print(json.dumps({
        "same": mod.roll_reason(record, "gpt-5", "openai", auth_mode="api_key"),
        "changed": mod.roll_reason(record, "gpt-5", "openai", auth_mode="oauth_account"),
      }))
    PY

    result = JSON.parse(out)
    assert_nil result["same"]
    assert_equal "auth-mode-changed", result["changed"]
  end

  test "explicit safeguard rolls and generation changes roll persistent sessions" do
    out = run_shim_python(<<~PY)
      record = {
        "schema_version": mod.SIDECAR_SCHEMA_VERSION,
        "provider": "openai",
        "model": "gpt-5",
        "auth_mode": "api_key",
        "runtime_session_generation": 2,
        "identity_fingerprint": mod.identity_fingerprint(),
        "runtime_context_fingerprint": mod.runtime_context_fingerprint(),
      }
      print(json.dumps({
        "same": mod.roll_decision(
          record, "gpt-5", "openai", runtime_session_generation=2
        )[0],
        "generation_changed": mod.roll_decision(
          record, "gpt-5", "openai", runtime_session_generation=3
        )[0],
        "safeguard": mod.roll_decision(
          record, "gpt-5", "openai",
          roll_session=True, runtime_session_generation=2
        )[0],
      }))
    PY

    result = JSON.parse(out)
    assert_nil result["same"]
    assert_equal "requested-generation-changed", result["generation_changed"]
    assert_equal "safeguard-detected", result["safeguard"]
  end

  test "API key and subscription runs share the one Chaos home; only subscription credentials move" do
    out = run_shim_python(<<~PY)
      import types
      calls = []
      def capture_run(*args, **kwargs):
          calls.append({
            "home": kwargs["env"].get("CHAOS_HOME", mod.os.environ.get("CHAOS_HOME")),
            "auth_home": kwargs["env"].get("CHAOS_AUTH_HOME"),
            "openai_key": kwargs["env"].get("OPENAI_API_KEY"),
          })
          return types.SimpleNamespace(stdout="", stderr="", returncode=0)
      mod.os.environ["OPENAI_API_KEY"] = "metered-key"
      mod.os.environ["CHAOS_HOME"] = str(mod.CHAOS_HOME)
      mod.subprocess.run = capture_run
      mod.run_chaos("gpt-5", 5, "prompt", False, provider="openai", auth_mode="api_key")
      mod.run_chaos("gpt-5", 5, "prompt", False, provider="openai", auth_mode="oauth_account")
      print(json.dumps(calls))
    PY

    calls = JSON.parse(out)
    assert_equal calls.first.fetch("home"), calls.second.fetch("home")
    assert_equal "metered-key", calls.first.fetch("openai_key")
    assert_nil calls.first.fetch("auth_home")
    assert calls.second.fetch("auth_home").end_with?("/oauth-runtime")
    assert_nil calls.second.fetch("openai_key")
  end

  test "provider account commands read subscription credentials from oauth-runtime in the one home" do
    out = run_shim_python(<<~PY)
      import types
      calls = []
      mod.subprocess.run = lambda *args, **kwargs: (
          calls.append([kwargs["env"]["CHAOS_HOME"], kwargs["env"]["CHAOS_AUTH_HOME"]]) or
          types.SimpleNamespace(stdout="", stderr="Stored provider accounts: none", returncode=1)
      )
      mod._provider_account_status("openai")
      print(json.dumps(calls))
    PY

    homes = JSON.parse(out)
    assert_equal 1, homes.size
    refute homes.first.first.end_with?("/oauth-runtime")
    assert homes.first.second.end_with?("/oauth-runtime")
  end

  test "expired auth ceremony cannot be overwritten by its monitor thread" do
    out = run_shim_python(<<~PY)
      import types
      class Process:
          def poll(self): return None
          def terminate(self): pass
      process = Process()
      mod._auth_process = process
      mod._auth_state = {
          "status": "pending",
          "provider": "openai",
          "expires_at": "2000-01-01T00:00:00+00:00",
      }
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {},
          args={"provider": "openai"},
      )
      mod.jsonify = lambda value: value
      result = mod.auth_status()
      mod._monitor_auth_process(
          types.SimpleNamespace(stderr=[], wait=lambda: 1),
          "openai",
      )
      mod._provider_account_status = lambda provider: {"status": "connected", "provider": provider}
      print(json.dumps({
          "result": result,
          "again": mod.auth_status(),
          "state": mod._auth_state,
          "process_cleared": mod._auth_process is None,
      }))
    PY

    result = JSON.parse(out)
    assert_equal "expired", result.dig("result", "status")
    assert_equal result["result"], result["again"]
    assert_equal "expired", result.dig("state", "status")
    assert_equal true, result["process_cleared"]
  end

  test "provider auth endpoints require the trigger bearer token" do
    out = run_shim_python(<<~PY)
      import types
      mod.request = types.SimpleNamespace(headers={})
      mod.abort = lambda status: (_ for _ in ()).throw(RuntimeError(str(status)))
      try:
          mod._require_shim_auth("/auth/status")
          result = "accepted"
      except RuntimeError as error:
          result = str(error)
      print(json.dumps(result))
    PY

    assert_equal "401", JSON.parse(out)
  end

  test "starting Gemini auth returns an existing usable connection without launching Antigravity" do
    out = run_shim_python(<<~PY)
      import types
      launched = []
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {"provider": "gemini"},
      )
      mod.jsonify = lambda value: value
      mod._antigravity_oauth_token_fingerprint = lambda: "existing-token"
      mod._antigravity_account_status = lambda: {
          "status": "connected",
          "provider": "gemini",
          "plan": "Google AI",
      }
      mod.subprocess.Popen = lambda *args, **kwargs: launched.append(args) or None

      result = mod.auth_start()
      print(json.dumps({
          "result": result,
          "state": mod._auth_state,
          "process_cleared": mod._auth_process is None,
          "launch_count": len(launched),
      }))
    PY

    result = JSON.parse(out)
    assert_equal "connected", result.dig("result", "status")
    assert_equal "gemini", result.dig("result", "provider")
    assert_equal "Google AI", result.dig("state", "plan")
    assert_equal true, result["process_cleared"]
    assert_equal 0, result["launch_count"]
  end

  test "slow Gemini browser handoff remains a polling ceremony instead of failing" do
    out = run_shim_python(<<~PY)
      import types
      class Process:
          stdin = None
          stdout = []
          def poll(self): return None

      class Thread:
          def __init__(self, *args, **kwargs): pass
          def start(self): pass

      process = Process()
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {"provider": "gemini"},
      )
      mod.jsonify = lambda value: value
      mod._antigravity_oauth_token_fingerprint = lambda: None
      mod.subprocess.Popen = lambda *args, **kwargs: process
      mod.threading.Thread = Thread
      mod._auth_code_ready.wait = lambda timeout: False

      body, status = mod.auth_start()
      print(json.dumps({
          "body": body,
          "status": status,
          "process_preserved": mod._auth_process is process,
      }))
    PY

    result = JSON.parse(out)
    assert_equal 202, result["status"]
    assert_equal "starting", result.dig("body", "status")
    assert_equal "gemini", result.dig("body", "provider")
    assert_equal true, result["process_preserved"]
  end

  test "polled auth state keeps the live verification URL but not a device code" do
    out = run_shim_python(<<~PY)
      mod._auth_state = {
          "status": "awaiting_code",
          "provider": "gemini",
          "verification_url": "https://accounts.example.com/live",
          "user_code": "SECRET-ONCE",
      }
      print(json.dumps(mod._public_auth_state()))
    PY

    result = JSON.parse(out)
    assert_equal "awaiting_code", result["status"]
    assert_equal "https://accounts.example.com/live", result["verification_url"]
    assert_not result.key?("user_code")
  end

  test "a second trigger for the same session is rejected" do
    out = run_shim_python(<<~PY)
      import types
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {
              "session_id": "sess-2",
              "request": "Look at the conversation",
              "persistent_session": True,
          },
      )
      mod.jsonify = lambda value: value
      lock = mod._lock_for("sess-2")
      lock.acquire()
      try:
          body, status = mod.trigger()
      finally:
          lock.release()
      print(json.dumps({"body": body, "status": status}))
    PY

    result = JSON.parse(out)
    assert_equal 409, result["status"]
    assert_equal "already_running", result.dig("body", "status")
    assert_equal "sess-2", result.dig("body", "session_id")
  end

  test "a trigger for another session can run concurrently" do
    out = run_shim_python(<<~PY)
      import types
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {
              "session_id": "sess-2",
              "request": "Look at the other conversation",
              "persistent_session": False,
          },
      )
      mod.jsonify = lambda value: value
      mod.legacy_trigger = lambda *args, **kwargs: ({"status": "ok", "session_id": args[0]}, 200)
      other_session_lock = mod._lock_for("sess-1")
      other_session_lock.acquire()
      try:
          body, status = mod.trigger()
      finally:
          other_session_lock.release()
      print(json.dumps({"body": body, "status": status}))
    PY

    result = JSON.parse(out)
    assert_equal 200, result["status"]
    assert_equal "ok", result.dig("body", "status")
    assert_equal "sess-2", result.dig("body", "session_id")
  end

  test "provider auth routes register named handlers after they are defined" do
    source = Rails.root.join("agent-runtime/trigger_shim.py").read

    {
      "/auth/capabilities" => "auth_capabilities",
      "/auth/start" => "auth_start",
      "/auth/code" => "auth_code",
      "/auth/status" => "auth_status",
      "/auth/cancel" => "auth_cancel",
      "/auth/disconnect" => "auth_disconnect"
    }.each do |path, handler|
      registration = "\"#{path}\")(#{handler})"
      assert_includes source, registration
      assert_operator source.index(registration), :>, source.index("def #{handler}")
    end

    assert_not_includes source, '"/auth/start")(lambda:'
  end

  test "Anthropic subscription runs enable clamp and remove the metered API key" do
    out = run_shim_python(<<~PY)
      import types
      captured = {}
      def capture_run(args, **kwargs):
          captured["args"] = args
          captured["anthropic_key"] = kwargs["env"].get("ANTHROPIC_API_KEY")
          captured["claude_config_dir"] = kwargs["env"].get("CLAUDE_CONFIG_DIR")
          return types.SimpleNamespace(stdout="", stderr="", returncode=0)
      mod.os.environ["ANTHROPIC_API_KEY"] = "metered-key"
      mod.subprocess.run = capture_run
      mod.run_chaos(
          "claude-opus-4-7", 30, "prompt", True,
          provider="anthropic", auth_mode="oauth_account",
      )
      print(json.dumps(captured))
    PY

    result = JSON.parse(out)
    args = result.fetch("args")
    assert_includes args, "clamp=true"
    assert_nil result["anthropic_key"]
    assert result.fetch("claude_config_dir").end_with?("/state/claude")
  end

  test "Gemini subscription runs select Antigravity and remove metered API keys" do
    out = run_shim_python(<<~PY)
      import types
      captured = {}
      def capture_run(args, **kwargs):
          captured["args"] = args
          captured["gemini_key"] = kwargs["env"].get("GEMINI_API_KEY")
          captured["google_key"] = kwargs["env"].get("GOOGLE_API_KEY")
          captured["agy_home"] = kwargs["env"].get("CHAOS_AGY_HOME")
          captured["agy_path"] = kwargs["env"].get("CHAOS_AGY_PATH")
          captured["home"] = kwargs["env"].get("HOME")
          return types.SimpleNamespace(stdout="", stderr="", returncode=0)
      mod.os.environ["GEMINI_API_KEY"] = "metered-gemini"
      mod.os.environ["GOOGLE_API_KEY"] = "metered-google"
      mod.subprocess.run = capture_run
      mod.run_chaos(
          "gemini-3.1-pro-low", 30, "prompt", True,
          provider="gemini", auth_mode="oauth_account",
      )
      print(json.dumps(captured))
    PY

    result = JSON.parse(out)
    args = result.fetch("args")
    assert_includes args, "clamp=true"
    assert_includes args, "clamp_backend=antigravity"
    # #1565: without a window Chaos never sends the compaction notice.
    assert_includes args, "model_context_window=1048576"
    assert_nil result["gemini_key"]
    assert_nil result["google_key"]
    assert result.fetch("agy_home").end_with?("/state/antigravity")
    assert result.fetch("agy_path").end_with?("/fake-agy")
    assert_not_equal result.fetch("agy_home"), result.fetch("home")
  end

  test "Anthropic browser code is written only to the live login process" do
    out = run_shim_python(<<~PY)
      import io, types
      class Process:
          def __init__(self):
              self.stdin = io.StringIO()
          def poll(self): return None
      process = Process()
      mod._auth_process = process
      mod._auth_state = {"status": "awaiting_code", "provider": "anthropic"}
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {
              "provider": "anthropic",
              "code": "http://localhost:54545/callback?code=secret-once&state=browser-state",
          },
      )
      mod.jsonify = lambda value: value
      result = mod.auth_code()
      print(json.dumps({
          "result": result,
          "stdin": process.stdin.getvalue(),
          "state": mod._auth_state,
      }))
    PY

    result = JSON.parse(out)
    assert_equal "finalizing", result.dig("result", "status")
    # Claude Code waits for the rest when it gets the code without its state.
    assert_equal "secret-once#browser-state\n", result["stdin"]
    assert_not_includes result.fetch("state").to_json, "secret-once"
  end

  test "an incomplete Claude code is refused and leaves the sign-in open" do
    out = run_shim_python(<<~PY)
      import io, types
      process = types.SimpleNamespace(stdin=io.StringIO(), poll=lambda: None)
      mod._auth_process = process
      mod._auth_state = {"status": "awaiting_code", "provider": "anthropic"}
      mod.jsonify = lambda value: value
      answers = []
      for code in ("half", "half#", "#half"):
          mod.request = types.SimpleNamespace(
              headers={"Authorization": "Bearer tr_test"},
              get_json=lambda silent=True: {"provider": "anthropic", "code": code},
          )
          answers.append(mod.auth_code())
      print(json.dumps({"answers": answers, "stdin": process.stdin.getvalue(), "state": mod._auth_state}))
    PY

    result = JSON.parse(out)
    assert_equal [ 422, 422, 422 ], result["answers"].map(&:second)
    assert_includes result.dig("answers", 0, 0, "error"), "full code"
    assert_equal "", result["stdin"]
    assert_equal "awaiting_code", result.dig("state", "status")
  end

  test "cancelling one provider leaves another provider's live sign-in alone" do
    out = run_shim_python(<<~PY)
      import types
      terminated = []
      process = types.SimpleNamespace(poll=lambda: None, terminate=lambda: terminated.append(True))
      mod._auth_process = process
      mod._auth_state = {"status": "awaiting_code", "provider": "gemini"}
      mod.jsonify = lambda value: value
      answers = []
      for provider in ("anthropic", "gemini"):
          mod.request = types.SimpleNamespace(
              headers={"Authorization": "Bearer tr_test"},
              get_json=lambda silent=True: {"provider": provider},
              args={},
          )
          answers.append([mod.auth_cancel(), len(terminated)])
      print(json.dumps(answers))
    PY

    (refused, untouched), (cancelled, stopped) = JSON.parse(out)
    assert_equal 409, refused.second
    assert_equal 0, untouched
    assert_equal "none", cancelled["status"]
    assert_equal 1, stopped
  end

  test "a code never reaches another provider's sign-in" do
    out = run_shim_python(<<~PY)
      import io, types
      process = types.SimpleNamespace(stdin=io.StringIO(), poll=lambda: None)
      mod._auth_process = process
      mod._auth_state = {"status": "awaiting_code", "provider": "gemini"}
      mod.jsonify = lambda value: value
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {"provider": "anthropic", "code": "a#b"},
      )
      print(json.dumps([mod.auth_code(), process.stdin.getvalue(), mod._auth_state["status"]]))
    PY

    (_, status), stdin, state = JSON.parse(out)
    assert_equal 409, status
    assert_equal "", stdin
    assert_equal "awaiting_code", state
  end

  test "a rejected sign-in code is reported, not the account already on disk" do
    out = run_shim_python(<<~PY)
      import types
      mod.jsonify = lambda value: value
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {},
          args={"provider": "anthropic"},
      )
      mod._provider_account_status = lambda provider: {"status": "connected", "provider": provider}
      process = types.SimpleNamespace(stdout=[], wait=lambda: 1, poll=lambda: 1)
      mod._auth_process = process
      mod._auth_state = {
          "status": "finalizing",
          "provider": "anthropic",
          "expires_at": "2999-01-01T00:00:00+00:00",
      }
      before_monitor = mod.auth_status()
      mod._monitor_auth_process(process, "anthropic")
      after_monitor = mod.auth_status()
      again = mod.auth_status()
      mod.auth_cancel()
      print(json.dumps([before_monitor, after_monitor, again, mod.auth_status()]))
    PY

    before_monitor, after_monitor, again, cancelled = JSON.parse(out)
    assert_equal "finalizing", before_monitor["status"]
    assert_equal "failed", after_monitor["status"]
    assert_includes after_monitor["message"], "That code wasn't accepted"
    assert_equal after_monitor, again
    assert_equal "connected", cancelled["status"]
  end

  test "Gemini browser code is written only to the live Antigravity process" do
    out = run_shim_python(<<~PY)
      import io, types
      class Process:
          def __init__(self):
              self.stdin = io.StringIO()
          def poll(self): return None
      process = Process()
      mod._auth_process = process
      mod._auth_state = {"status": "awaiting_code", "provider": "gemini"}
      mod.request = types.SimpleNamespace(
          headers={"Authorization": "Bearer tr_test"},
          get_json=lambda silent=True: {
              "provider": "gemini",
              "code": "one-time-antigravity-code",
          },
      )
      mod.jsonify = lambda value: value
      result = mod.auth_code()
      print(json.dumps({
          "result": result,
          "stdin": process.stdin.getvalue(),
          "state": mod._auth_state,
      }))
    PY

    result = JSON.parse(out)
    assert_equal "finalizing", result.dig("result", "status")
    assert_equal "one-time-antigravity-code\r", result["stdin"]
    assert_not_includes result.fetch("state").to_json, "one-time-antigravity-code"
  end

  test "Gemini login uses a PTY without echoing the browser code" do
    out = run_shim_python(<<~PY)
      print(json.dumps({
          "command": mod._antigravity_login_command(),
          "path": mod._antigravity_cli_env()["PATH"],
          "url_path": mod._antigravity_cli_env()["CHAOS_AGY_LOGIN_URL_PATH"],
      }))
    PY

    result = JSON.parse(out)
    command = result.fetch("command")
    assert command.first.end_with?("/script")
    assert_equal "-qefc", command[1]
    assert_match %r{\Astty -echo; exec .*/fake-agy\z}, command[2]
    assert_equal "/dev/null", command[3]
    assert result.fetch("path").start_with?("/usr/local/libexec/helixkit-antigravity-login:")
    assert result.fetch("url_path").end_with?("/state/antigravity/.login-url")
  end

  test "Gemini login captures and removes the browser helper URL" do
    out = run_shim_python(<<~PY)
      import types
      process = types.SimpleNamespace(poll=lambda: None)
      mod._auth_process = process
      mod._auth_state = {"status": "starting", "provider": "gemini"}
      path = mod._antigravity_login_url_path()
      path.parent.mkdir(parents=True, exist_ok=True)
      path.write_text("https://accounts.google.com/o/oauth2/auth?state=private\\n")
      mod._monitor_antigravity_login_url(process)
      print(json.dumps({
          "state": mod._auth_state,
          "path_exists": path.exists(),
      }))
    PY

    result = JSON.parse(out)
    assert_equal "awaiting_code", result.dig("state", "status")
    assert_equal "https://accounts.google.com/o/oauth2/auth?state=private",
                 result.dig("state", "verification_url")
    assert_equal false, result.fetch("path_exists")
  end

  test "Gemini login never takes the sign-in link from the wrapped TUI on stdout" do
    # agy 1.5.9 prints the link inside its TUI, wrapped at about 78 columns.
    # The first wrapped line is a valid-looking but truncated URL; Google then
    # answers "Required parameter is missing: response_type". The helper file
    # carries the whole link and must be the one the house shows.
    out = run_shim_python(<<~PY)
      full = (
          "https://accounts.google.com/o/oauth2/auth?access_type=offline"
          "&client_id=1071006060591-example.apps.googleusercontent.com"
          "&redirect_uri=https%3A%2F%2Fcodeassist.google.com%2Fauthcode"
          "&response_type=code&scope=openid&state=private"
      )
      tui = [
          "\\x1b[2J\\x1b[H  Sign in with Google\\n",
          "  " + full[:76] + "\\n",
          "  " + full[76:152] + "\\n",
          "  " + full[152:] + "\\n",
          "  Paste the authorization code:\\n",
      ]

      class Process:
          stdout = iter(tui)
          def poll(self): return None
          def wait(self): return 1

      process = Process()
      mod._auth_process = process
      mod._auth_state = {"status": "starting", "provider": "gemini"}
      path = mod._antigravity_login_url_path()
      path.parent.mkdir(parents=True, exist_ok=True)

      seen = []
      original_set = mod._auth_code_ready.set
      def record():
          if mod._auth_state.get("verification_url"):
              seen.append(mod._auth_state["verification_url"])
          original_set()
      mod._auth_code_ready.set = record
      mod._provider_account_status = lambda provider: {"status": "failed", "provider": provider}
      mod._antigravity_oauth_token_fingerprint = lambda: None

      mod._monitor_auth_process(process, "gemini", None)
      from_stdout = list(seen)

      mod._auth_process = process
      mod._auth_state = {"status": "starting", "provider": "gemini"}
      path.write_text(full + "\\n")
      mod._monitor_antigravity_login_url(process)
      print(json.dumps({
          "from_stdout": from_stdout,
          "state": mod._auth_state,
          "full": full,
      }))
    PY

    result = JSON.parse(out)
    assert_empty result.fetch("from_stdout"),
                 "a wrapped TUI line must not become the verification URL"
    assert_equal "awaiting_code", result.dig("state", "status")
    assert_equal result.fetch("full"), result.dig("state", "verification_url")
    assert_includes result.dig("state", "verification_url"), "response_type=code"
  end

  test "Gemini login does not delete a URL created after a missed read" do
    out = run_shim_python(<<~PY)
      class Process:
          def __init__(self):
              self.polls = 0
          def poll(self):
              self.polls += 1
              return None if self.polls < 4 else 0

      process = Process()
      mod._auth_process = process
      mod._auth_state = {"status": "starting", "provider": "gemini"}
      mod.time.sleep = lambda _seconds: None
      path = mod._antigravity_login_url_path()
      path.parent.mkdir(parents=True, exist_ok=True)
      path.unlink(missing_ok=True)
      path_type = type(path)
      original_read_text = path_type.read_text
      first_read = True

      def racing_read_text(self, *args, **kwargs):
          global first_read
          if first_read and self == path:
              first_read = False
              self.write_text("https://accounts.google.com/o/oauth2/auth?state=raced\\n")
              raise FileNotFoundError(self)
          return original_read_text(self, *args, **kwargs)

      path_type.read_text = racing_read_text
      try:
          mod._monitor_antigravity_login_url(process)
      finally:
          path_type.read_text = original_read_text

      print(json.dumps({
          "state": mod._auth_state,
          "path_exists": path.exists(),
      }))
    PY

    result = JSON.parse(out)
    assert_equal "awaiting_code", result.dig("state", "status")
    assert_equal "https://accounts.google.com/o/oauth2/auth?state=raced",
                 result.dig("state", "verification_url")
    assert_equal false, result.fetch("path_exists")
  end

  test "Gemini login stops its interactive TUI after credentials are written" do
    out = run_shim_python(<<~PY)
      class Process:
          def __init__(self):
              self.terminated = False
          def poll(self):
              return 0 if self.terminated else None
          def terminate(self):
              self.terminated = True

      process = Process()
      mod._auth_process = process
      mod._auth_state = {"status": "finalizing", "provider": "gemini"}
      token_path = mod._antigravity_oauth_token_path()
      token_path.parent.mkdir(parents=True, exist_ok=True)
      token_path.unlink(missing_ok=True)
      sleeps = 0

      def sleep(_seconds):
          global sleeps
          sleeps += 1
          if sleeps == 1:
              token_path.write_text("oauth-token")

      times = iter((1.0, 1.3))
      mod.time.sleep = sleep
      mod.time.monotonic = lambda: next(times)
      mod._monitor_antigravity_credentials(process, None)
      print(json.dumps({
          "terminated": process.terminated,
          "token_fingerprint": mod._antigravity_oauth_token_fingerprint(),
      }))
    PY

    result = JSON.parse(out)
    assert_equal true, result.fetch("terminated")
    assert result.fetch("token_fingerprint").present?
  end

  test "Gemini login reports connected when the credential watcher stops its TUI" do
    out = run_shim_python(<<~PY)
      class Process:
          stdout = ()
          def wait(self): return -15

      process = Process()
      mod._auth_process = process
      mod._auth_state = {"status": "finalizing", "provider": "gemini"}
      token_path = mod._antigravity_oauth_token_path()
      token_path.parent.mkdir(parents=True, exist_ok=True)
      token_path.write_text("oauth-token")
      mod._provider_account_status = lambda provider: {
          "status": "connected",
          "provider": provider,
          "plan": "Google AI",
      }
      mod._monitor_auth_process(process, "gemini", None)
      print(json.dumps({
          "state": mod._auth_state,
          "process_cleared": mod._auth_process is None,
      }))
    PY

    result = JSON.parse(out)
    assert_equal "connected", result.dig("state", "status")
    assert_equal "Google AI", result.dig("state", "plan")
    assert_equal true, result.fetch("process_cleared")
  end

  test "Gemini login advances only the non-secret onboarding selector" do
    out = run_shim_python(<<~PY)
      import io
      class Process:
          def __init__(self):
              self.stdin = io.StringIO()
          def poll(self): return None
      process = Process()
      mod.time.sleep = lambda _seconds: None
      mod._advance_antigravity_login(process)
      print(json.dumps(process.stdin.getvalue()))
    PY

    assert_equal "\r", JSON.parse(out)
  end

  test "Anthropic login URL parsing stops at OSC-8 terminal hyperlink controls" do
    out = run_shim_python(<<~'PY')
      line = (
          "Visit: \x1b]8;;https://claude.com/oauth?state=hidden\x07"
          "https://claude.com/oauth?state=visible\x1b]8;;\x07"
      )
      print(json.dumps(mod._first_http_url(line)))
    PY

    assert_equal "https://claude.com/oauth?state=hidden", JSON.parse(out)
  end

  test "provider status parsing returns display metadata without token data" do
    out = run_shim_python(<<~PY)
      import types
      mod.subprocess.run = lambda *args, **kwargs: types.SimpleNamespace(
          stdout="",
          stderr="Stored provider accounts:\\n  - OpenAI: ChatGPT account (subscriber@example.com)\\n",
          returncode=0,
      )
      print(json.dumps(mod._provider_account_status("openai")))
    PY

    result = JSON.parse(out)
    assert_equal "connected", result["status"]
    assert_equal "subscriber@example.com", result["email"]
    assert_equal %w[email provider status], result.keys.sort
  end

  test "provider status parsing recognizes xAI subscription accounts" do
    out = run_shim_python(<<~PY)
      import types
      mod.subprocess.run = lambda *args, **kwargs: types.SimpleNamespace(
          stdout="",
          stderr="Stored provider accounts:\\n  - xAI: xAI account (subscriber@example.com)\\n",
          returncode=0,
      )
      print(json.dumps(mod._provider_account_status("xai")))
    PY

    result = JSON.parse(out)
    assert_equal "connected", result["status"]
    assert_equal "xai", result["provider"]
    assert_equal "subscriber@example.com", result["email"]
  end

  test "provider status reads the Claude subscription sign-in from its files without starting Claude Code" do
    out = run_shim_python(<<~PY)
      import pathlib, tempfile, time
      mod._claude_available = lambda: True
      def refuse(*args, **kwargs):
          raise AssertionError("status must not start a Claude process (#816)")
      mod.subprocess.run = refuse
      mod.subprocess.Popen = refuse
      config = pathlib.Path(tempfile.mkdtemp())
      (config / ".credentials.json").write_text(json.dumps({"claudeAiOauth": {
          "accessToken": "fake-access",
          "refreshToken": "fake-refresh",
          "expiresAt": int((time.time() - 3600) * 1000),
      }}))
      (config / ".claude.json").write_text(json.dumps({
          "oauthAccount": {"emailAddress": "subscriber@example.com"},
      }))
      mod.CLAUDE_CONFIG_DIR = config
      print(json.dumps(mod._provider_account_status("anthropic")))
    PY

    result = JSON.parse(out)
    assert_equal "connected", result["status"]
    assert_equal "anthropic", result["provider"]
    assert_equal "subscriber@example.com", result["email"]
    assert_not_includes result.to_json, "token"
  end

  test "provider status recognizes an authenticated Antigravity CLI without exposing credentials" do
    out = run_shim_python(<<~PY)
      import types
      mod._agy_available = lambda: True
      mod.subprocess.run = lambda *args, **kwargs: types.SimpleNamespace(
          stdout="gemini-3.1-pro-low\\ngemini-3-flash\\n",
          stderr="",
          returncode=0,
      )
      print(json.dumps(mod._provider_account_status("gemini")))
    PY

    result = JSON.parse(out)
    assert_equal "connected", result["status"]
    assert_equal "gemini", result["provider"]
    assert_equal "Google AI", result["plan"]
    assert_not_includes result.to_json.downcase, "token"
  end

  test "provider status reports no Claude sign-in when the credentials file is missing" do
    out = run_shim_python(<<~PY)
      import pathlib, tempfile
      mod._claude_available = lambda: True
      mod.CLAUDE_CONFIG_DIR = pathlib.Path(tempfile.mkdtemp())
      print(json.dumps(mod._provider_account_status("anthropic")))
    PY

    result = JSON.parse(out)
    assert_equal "none", result["status"]
    assert_equal "anthropic", result["provider"]
  end

  test "provider status reports no Claude sign-in when the credentials hold no refresh token" do
    out = run_shim_python(<<~PY)
      import pathlib, tempfile
      mod._claude_available = lambda: True
      config = pathlib.Path(tempfile.mkdtemp())
      (config / ".credentials.json").write_text(json.dumps({"claudeAiOauth": {"accessToken": "fake-access"}}))
      (config / ".claude.json").write_text(json.dumps({
          "oauthAccount": {"emailAddress": "stale@example.com"},
      }))
      mod.CLAUDE_CONFIG_DIR = config
      print(json.dumps(mod._provider_account_status("anthropic")))
    PY

    result = JSON.parse(out)
    assert_equal "none", result["status"]
    assert_equal "anthropic", result["provider"]
    assert_not_includes result.to_json, "stale@example.com"
  end

  test "entrypoint does not rewrite historical runtime documentation in identity" do
    entrypoint = Rails.root.join("agent-runtime/entrypoint.sh").read

    assert_not_includes entrypoint, "identity/runtime-instructions.md"
    assert_not_includes entrypoint, "identity/helixkit-api.md"
    assert_not_includes entrypoint, "runtime-instructions.md.new"
    assert_includes entrypoint, "install_memory_scripts.py"
    assert_includes entrypoint, '"$AGENT_HOME/identity/automation"'
    assert_includes entrypoint, 'install_hooks_json "$AGENT_REPO_PATH/.chaos/hooks.json"'
  end

  test "parse_events keeps old cumulative usage explicitly legacy" do
    out = run_shim_python(<<~PY)
      events = "\\n".join([
        '{"type":"process.started","process_id":"pid-123"}',
        'garbage line',
        '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":7}}',
        '{"type":"item.completed","item":{"id":"1","type":"agent_message","text":"hello"}}',
        '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":140,"output_tokens":3}}',
      ])
      parsed = mod.parse_events(events)
      print(json.dumps(parsed))
    PY

    parsed = JSON.parse(out)
    assert_equal "pid-123", parsed["process_id"]
    assert_equal 10, parsed["input_tokens"]
    assert_equal 140, parsed["cached_input_tokens"]
    assert_equal 3, parsed["output_tokens"]
    assert_equal "legacy", parsed["telemetry_status"]
    assert_nil parsed["usage"]
    assert_equal [ "hello" ], parsed["agent_messages"]
  end

  test "parse_events preserves versioned invocation usage and unknown values" do
    out = run_shim_python(<<~PY)
      events = "\\n".join([
        '{"type":"process.started","process_id":"pid-123"}',
        '{"type":"turn.completed","telemetry_schema_version":1,"usage":' +
          '{"scope":"invocation","input_tokens":100,"uncached_input_tokens":10,' +
          '"cache_creation_input_tokens":20,"cache_read_input_tokens":70,' +
          '"output_tokens":7,"provider_request_count":2}}',
      ])
      print(json.dumps(mod.parse_events(events)))
    PY

    parsed = JSON.parse(out)
    assert_equal "detailed", parsed["telemetry_status"]
    assert_equal 1, parsed["telemetry_schema_version"]
    assert_equal "invocation", parsed.dig("usage", "scope")
    assert_equal 20, parsed.dig("usage", "cache_creation_input_tokens")
    assert_equal 70, parsed.dig("usage", "cache_read_input_tokens")
    assert_equal 2, parsed.dig("usage", "provider_request_count")
    assert_nil parsed.dig("usage", "reasoning_output_tokens")
  end

  test "unversioned additive Chaos counters remain available for compatibility subtraction" do
    out = run_shim_python(<<~PY)
      events = mod.parse_events(
        '{"type":"turn.completed","usage":' +
        '{"input_tokens":1000,"cache_creation_input_tokens":40,"cached_input_tokens":700,' +
        '"output_tokens":20,"reasoning_output_tokens":4,"provider_request_count":5}}'
      )
      record = {
        "cumulative_input_tokens": 900,
        "cumulative_cache_creation_input_tokens": 25,
        "cumulative_cached_input_tokens": 650,
        "cumulative_cache_read_input_tokens": 650,
        "cumulative_output_tokens": 18,
        "cumulative_reasoning_output_tokens": 3,
        "cumulative_provider_request_count": 4,
      }
      print(json.dumps({
        "parsed": events["legacy_cumulative_usage"],
        "invocation": mod.usage_since(record, events),
      }))
    PY

    result = JSON.parse(out)
    assert_equal 40, result.dig("parsed", "cache_creation_input_tokens")
    assert_equal 700, result.dig("parsed", "cache_read_input_tokens")
    assert_nil result.dig("parsed", "uncached_input_tokens")
    assert_equal 15, result.dig("invocation", "cache_creation_input_tokens")
    assert_equal 50, result.dig("invocation", "cache_read_input_tokens")
    assert_equal 1, result.dig("invocation", "provider_request_count")
    assert_equal 1, result.dig("invocation", "reasoning_output_tokens")
  end

  test "parse_events selects the final versioned completion and keeps cumulative diagnostics separate" do
    out = run_shim_python(<<~PY)
      events = "\\n".join([
        '{"type":"turn.completed","telemetry_schema_version":1,"usage":' +
          '{"scope":"invocation","input_tokens":10,"output_tokens":1}}',
        '{"type":"invocation.completed","telemetry_schema_version":1,"usage":' +
          '{"scope":"invocation","input_tokens":20,"uncached_input_tokens":0,' +
          '"cache_creation_input_tokens":5,"cache_read_input_tokens":15,"output_tokens":2,' +
          '"provider_request_count":3},"session_usage":' +
          '{"scope":"process_cumulative","input_tokens":200,"output_tokens":20}}',
      ])
      print(json.dumps(mod.parse_events(events)))
    PY

    parsed = JSON.parse(out)
    assert_equal 20, parsed.dig("usage", "input_tokens")
    assert_equal 0, parsed.dig("usage", "uncached_input_tokens")
    assert_equal 3, parsed.dig("usage", "provider_request_count")
    assert_equal "process_cumulative", parsed.dig("session_usage", "scope")
    assert_equal 200, parsed.dig("session_usage", "input_tokens")
  end

  test "parse_events rejects unsupported telemetry versions without inventing usage" do
    out = run_shim_python(<<~PY)
      event = '{"type":"turn.completed","telemetry_schema_version":99,"usage":' + \
        '{"scope":"invocation","input_tokens":100}}'
      print(json.dumps(mod.parse_events(event)))
    PY

    parsed = JSON.parse(out)
    assert_equal "unsupported", parsed["telemetry_status"]
    assert_equal 99, parsed["unsupported_telemetry_schema_version"]
    assert_nil parsed["usage"]
  end

  test "the final completion event replaces earlier detailed telemetry" do
    out = run_shim_python(<<~PY)
      events = "\\n".join([
        '{"type":"turn.completed","telemetry_schema_version":1,"usage":' +
          '{"scope":"invocation","input_tokens":100}}',
        '{"type":"invocation.completed","telemetry_schema_version":99,"usage":' +
          '{"scope":"invocation","input_tokens":200}}',
      ])
      print(json.dumps(mod.parse_events(events)))
    PY

    parsed = JSON.parse(out)
    assert_equal "unsupported", parsed["telemetry_status"]
    assert_equal 99, parsed["telemetry_schema_version"]
    assert_equal 99, parsed["unsupported_telemetry_schema_version"]
    assert_nil parsed["usage"]
    assert_nil parsed["session_usage"]
  end

  test "failed versioned invocations are explicitly incomplete" do
    out = run_shim_python(<<~PY)
      events = mod.parse_events(
        '{"type":"turn.completed","telemetry_schema_version":1,"usage":' +
        '{"scope":"invocation","input_tokens":100,"complete":true}}'
      )
      print(json.dumps({
        "parsed": events["usage"],
        "successful": mod.response_invocation_usage(events, 0),
        "failed": mod.response_invocation_usage(events, 1),
      }))
    PY

    result = JSON.parse(out)
    assert_equal true, result.dig("parsed", "complete")
    assert_equal true, result.dig("successful", "complete")
    assert_equal false, result.dig("failed", "complete")
  end

  test "session records use content hashes and name changed identity files" do
    out = run_shim_python(<<~PY)
      events = mod.parse_events('{"type":"process.started","process_id":"pid-abc"}\\n' +
        '{"type":"turn.completed","usage":{"input_tokens":50,"cached_input_tokens":0,"output_tokens":5}}')
      legacy_runtime = mod.AGENT_IDENTITY_PATH / "runtime-instructions.md"
      legacy_runtime.write_text("OLD PLATFORM COPY\\n")
      mod.save_session_record("sess-1", "claude-opus-4-7", events, provider="anthropic")
      record = mod.load_session_record("sess-1")
      checks = {
        "loaded_pid": record["chaos_process_id"],
        "schema_version": record["schema_version"],
        "cumulative_input_tokens": record["cumulative_input_tokens"],
        "soul_fingerprint": record["identity_fingerprint"]["soul.md"],
        "runtime_fingerprint": record["runtime_context_fingerprint"],
        "same_model": mod.roll_reason(record, "claude-opus-4-7", "anthropic"),
        "other_model": mod.roll_reason(record, "claude-haiku-4-5", "anthropic"),
        "other_provider": mod.roll_reason(record, "claude-opus-4-7", "openrouter"),
      }

      # A same-content touch must not roll a live session.
      import os
      soul = mod.AGENT_IDENTITY_PATH / "soul.md"
      os.utime(soul, ns=(soul.stat().st_atime_ns, soul.stat().st_mtime_ns + 1_000_000))
      checks["same_content_touch"] = mod.roll_reason(record, "claude-opus-4-7", "anthropic")
      legacy_runtime.write_text("MY HISTORICAL NOTES\\n")
      checks["legacy_runtime_edit"] = mod.roll_reason(record, "claude-opus-4-7", "anthropic")
      original_runtime_context = mod.runtime_context
      mod.runtime_context = lambda: original_runtime_context() + "\\nWRAPPER CHANGED"
      checks["runtime_changed"] = mod.roll_reason(record, "claude-opus-4-7", "anthropic")
      mod.runtime_context = original_runtime_context
      soul.write_text("SOUL CHANGED\\n")
      checks["identity_changed"], checks["changed_files"] = mod.roll_decision(
          record, "claude-opus-4-7", "anthropic"
      )

      mod.retire_session_record("sess-1", reason="test")
      checks["after_retire"] = mod.load_session_record("sess-1")
      print(json.dumps(checks))
    PY

    checks = JSON.parse(out)
    assert_equal "pid-abc", checks["loaded_pid"]
    assert_equal 3, checks["schema_version"]
    assert_equal 50, checks["cumulative_input_tokens"]
    assert_equal "SOUL FIRST\n".bytesize, checks.dig("soul_fingerprint", "bytes")
    assert_match(/\A[0-9a-f]{64}\z/, checks.dig("soul_fingerprint", "sha256"))
    assert_match(/\A[0-9a-f]{64}\z/, checks.dig("runtime_fingerprint", "sha256"))
    assert_nil checks["same_model"]
    assert_nil checks["other_model"], "a model-only change resumes the session"
    assert_equal "provider-changed", checks["other_provider"]
    assert_nil checks["same_content_touch"]
    assert_nil checks["legacy_runtime_edit"]
    assert_equal "runtime-context-changed", checks["runtime_changed"]
    assert_equal "identity-changed", checks["identity_changed"]
    assert_equal [ "soul.md" ], checks["changed_files"]
    assert_nil checks["after_retire"]
  end

  test "sidecar schema and trigger sequence upgrades are forward compatible" do
    out = run_shim_python(<<~PY)
      current_fingerprint = mod.identity_fingerprint()
      version_one = {
        "schema_version": 1,
        "provider": "anthropic",
        "model": "claude-opus-4-7",
        "identity_fingerprint": current_fingerprint,
        "runtime_context_fingerprint": mod.runtime_context_fingerprint(),
      }
      future = {**version_one, "schema_version": 99}
      malformed = {**version_one, "schema_version": "future"}
      print(json.dumps({
        "version_one_roll": mod.roll_reason(version_one, "claude-opus-4-7", "anthropic"),
        "future_roll": mod.roll_reason(future, "claude-opus-4-7", "anthropic"),
        "malformed_roll": mod.roll_reason(malformed, "claude-opus-4-7", "anthropic"),
        "missing_sequence": mod.next_trigger_sequence(version_one),
        "malformed_sequence": mod.next_trigger_sequence({"trigger_sequence": "unknown"}),
        "existing_sequence": mod.next_trigger_sequence({"trigger_sequence": 7}),
      }))
    PY

    result = JSON.parse(out)
    assert_nil result["version_one_roll"]
    assert_equal "sidecar-schema-unsupported", result["future_roll"]
    assert_equal "sidecar-schema-unsupported", result["malformed_roll"]
    assert_equal 1, result["missing_sequence"]
    assert_equal 1, result["malformed_sequence"]
    assert_equal 8, result["existing_sequence"]
  end

  test "legacy sidecars without runtime context take one fresh roll" do
    out = run_shim_python(<<~PY)
      record = {
        "schema_version": 2,
        "provider": "anthropic",
        "model": "claude-opus-4-7",
        "identity_fingerprint": mod.identity_fingerprint(),
      }
      print(json.dumps({
        "reason": mod.roll_reason(record, "claude-opus-4-7", "anthropic"),
      }))
    PY

    assert_equal "runtime-context-changed", JSON.parse(out)["reason"]
  end

  test "usage_since handles cumulative counter resets" do
    out = run_shim_python(<<~PY)
      record = {
        "cumulative_input_tokens": 500,
        "cumulative_cached_input_tokens": 200,
        "cumulative_output_tokens": 50,
      }
      events = {"input_tokens": 80, "cached_input_tokens": 30, "output_tokens": 9}
      print(json.dumps(mod.usage_since(record, events)))
    PY

    assert_equal(
      { "input_tokens" => 80, "cached_input_tokens" => 30, "output_tokens" => 9 },
      JSON.parse(out)
    )
  end

  test "run_chaos uses the current headless execution flag" do
    out = run_shim_python(<<~PY)
      captured = {}
      def fake_run(args, **kwargs):
          captured["args"] = args
          return mod.subprocess.CompletedProcess(args, 0, "", "")
      mod.subprocess.run = fake_run
      mod.run_chaos(
          "gpt-5.2", 30, "REQUEST", True,
          provider="openai", reasoning_effort="high"
      )
      print(json.dumps(captured))
    PY

    args = JSON.parse(out).fetch("args")
    assert_includes args, "--headless"
    assert_equal "openai", args[args.index("--provider") + 1]
    assert_equal "gpt-5.2", args[args.index("-m") + 1]
    assert_includes args, 'model_reasoning_effort="high"'
    assert_includes args, 'shell_environment_policy.inherit="all"'
    assert_includes args, "shell_environment_policy.ignore_default_excludes=true"
    exclude = args.find { |a| a.start_with?("shell_environment_policy.exclude=") }
    assert exclude, "expected a shell exclude list"
    assert_includes exclude, '"*KEY?*","*SECRET*","TRIGGER_BEARER_TOKEN"'
    assert_not_includes args, "--dangerously-bypass-approvals-and-sandbox"
  end

  test "Kimi exact IDs keep thinking enabled and set Responses capability only for Kimi" do
    out = run_shim_python(<<~PY)
      captured = []
      def fake_run(args, **kwargs):
          captured.append(args)
          return mod.subprocess.CompletedProcess(args, 0, "", "")
      mod.subprocess.run = fake_run
      mod.run_chaos("k3-256k", 30, "REQUEST", True, provider="kimi")
      mod.run_chaos("gpt-5.2", 30, "REQUEST", True, provider="openai")
      rejected = []
      for model, effort in [("wrong-id", "high"), ("k3", "none"), ("kimi-for-coding-highspeed", "low")]:
          try:
              mod.kimi_reasoning_effort(model, effort)
          except ValueError:
              rejected.append(True)
      print(json.dumps({"calls": captured, "rejected": rejected,
                       "preview": mod.kimi_reasoning_effort("kimi-for-coding", None)}))
    PY
    result = JSON.parse(out)
    kimi, other = result.fetch("calls")
    assert_includes kimi, "model_supports_reasoning_summaries=true"
    assert_includes kimi, "model_context_window=262144"
    assert_includes kimi, 'model_reasoning_effort="high"'
    assert_not_includes other, "model_supports_reasoning_summaries=true"
    assert_equal [ true, true, true ], result["rejected"]
    assert_equal "max", result["preview"]
  end

  test "xAI runs cap each stored tool output and no other provider does (#1351)" do
    out = run_shim_python(<<~PY)
      captured = []
      def fake_run(args, **kwargs):
          captured.append(args)
          return mod.subprocess.CompletedProcess(args, 0, "", "")
      mod.subprocess.run = fake_run
      mod.run_chaos("grok-4.6", 30, "REQUEST", True, provider="xai")
      mod.run_chaos("gpt-5.2", 30, "REQUEST", True, provider="openai")
      mod.run_chaos("k3-256k", 30, "REQUEST", True, provider="kimi")
      print(json.dumps(captured))
    PY
    xai, openai, kimi = JSON.parse(out)
    assert_includes xai, "tool_output_token_limit=25000"
    assert_equal "-c", xai[xai.index("tool_output_token_limit=25000") - 1]
    [ openai, kimi ].each { |args| assert_empty args.grep(/tool_output_token_limit/) }
  end

  test "the tool shell keeps OPENROUTER_API_KEY and drops every other key" do
    out = run_shim_python(<<~PY)
      env = {
        "OPENROUTER_API_KEY": "or", "OPENAI_API_KEY": "oa", "ANTHROPIC_API_KEY": "an",
        "SOME_KEY_FILE": "f", "HF_TOKEN": "hf", "PATH": "/bin", "lower_api_key": "lk",
      }
      print(mod.shell_env_excludes(env))
    PY

    patterns = JSON.parse(out)
    names = %w[OPENROUTER_API_KEY OPENAI_API_KEY ANTHROPIC_API_KEY SOME_KEY_FILE HF_TOKEN PATH TRIGGER_BEARER_TOKEN DB_SECRET lower_api_key db_secret]
    # Chaos matches shell_environment_policy patterns case-insensitively.
    glob = ->(pattern, name) { File.fnmatch?(pattern, name, File::FNM_DOTMATCH | File::FNM_CASEFOLD) }
    excluded = names.select { |n| patterns.any? { |p| glob.(p, n) } }
    assert_equal %w[OPENAI_API_KEY ANTHROPIC_API_KEY SOME_KEY_FILE TRIGGER_BEARER_TOKEN DB_SECRET lower_api_key db_secret], excluded
  end

  test "trigger shim accepts every reasoning effort the app can send" do
    out = run_shim_python(<<~PY)
      print(json.dumps(list(mod.SUPPORTED_REASONING_EFFORTS)))
    PY

    supported = JSON.parse(out)
    Chat::ModelSelection::REASONING_OPTIONS.each_value do |option|
      assert_includes supported, option[:value]
    end
  end

  test "non-persistent triggers use JSON output and record a legacy fresh lifecycle" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      captured = {}
      original_run_chaos = mod.run_chaos
      def capture_run(
          model, timeout_secs, prompt_text, json_output,
          resume_id=None, provider=None, reasoning_effort=None
      ):
          captured["json_output"] = json_output
          return original_run_chaos(
              model, timeout_secs, prompt_text, json_output,
              resume_id=resume_id, provider=provider,
              reasoning_effort=reasoning_effort
          )
      mod.run_chaos = capture_run
      response, code = mod.legacy_trigger(
          "legacy-session", "REQUEST FULL", "claude-opus-4-7", 30
      )
      print(json.dumps({"response": response, "code": code, "captured": captured}))
    PY

    result = JSON.parse(out)
    response = result["response"]
    assert_equal 200, result["code"]
    assert_equal true, result.dig("captured", "json_output")
    assert_equal "legacy_fresh", response.dig("telemetry", "session", "outcome")
    assert_equal false, response.dig("telemetry", "session", "persistent_requested")
    assert_equal false, response.dig("telemetry", "session", "mapping_found")
    assert_equal "full", response.dig("telemetry", "prompt", "mode")
    assert_equal 120, response.dig("telemetry", "usage", "input_tokens")
    assert response["chaos_session_id"].present?
  end

  test "first persistent trigger goes fresh, second resumes the mapped session" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      first, code1 = mod.persistent_trigger("sess-2", "REQUEST FULL", None, "claude-opus-4-7", 30)
      second, code2 = mod.persistent_trigger("sess-2", "REQUEST FULL 2", "DELTA ONLY", "claude-opus-4-7", 30)
      print(json.dumps({"first": first, "code1": code1, "second": second, "code2": code2}))
    PY

    result = JSON.parse(out)
    first, second = result["first"], result["second"]

    assert_equal 200, result["code1"]
    assert_equal false, first["session_resumed"]
    assert first["chaos_session_id"].present?
    assert_includes first["full_invocation_text"], "SOUL FIRST", "fresh turn must carry identity"
    assert_includes first["full_invocation_text"], "REQUEST FULL"
    assert_equal 1, first.dig("telemetry", "schema_version")
    assert_equal "fake-chaos 0.0.1", first.dig("telemetry", "runtime", "chaos_version")
    assert_equal "anthropic", first.dig("telemetry", "runtime", "provider")
    assert_equal "claude-opus-4-7", first.dig("telemetry", "runtime", "model")
    assert_equal "1h", first.dig("telemetry", "runtime", "cache_ttl")
    assert_equal "fresh", first.dig("telemetry", "session", "outcome")
    assert_equal "full", first.dig("telemetry", "prompt", "mode")
    assert_operator first.dig("telemetry", "prompt", "full_prompt_bytes"), :>, 0
    assert_equal 120, first.dig("telemetry", "usage", "input_tokens")
    assert_equal 30, first.dig("telemetry", "usage", "cache_read_input_tokens")
    assert_equal 1, first.dig("telemetry", "usage", "provider_request_count")
    assert_equal "process_cumulative", first.dig("telemetry", "session_usage", "scope")

    assert_equal 200, result["code2"]
    assert_equal true, second["session_resumed"], "second trigger should resume"
    assert_equal first["chaos_session_id"], second["chaos_session_id"]
    assert second["full_invocation_text"].start_with?("DELTA ONLY")
    assert_includes second["full_invocation_text"], "<mnemodyne-command-reference/>"
    assert_includes first["full_invocation_text"], "<mnemodyne-command-reference/>"
    assert_includes second["full_invocation_text"], '"connections"'
    assert_not_includes second["full_invocation_text"], "SOUL FIRST"
    assert_equal first["usage"], second["usage"], "Chaos reports each invocation directly"
    assert_equal "resumed", second.dig("telemetry", "session", "outcome")
    assert_equal true, second.dig("telemetry", "session", "mapping_found")
    assert_equal true, second.dig("telemetry", "session", "resume_attempted")
    assert_equal 2, second.dig("telemetry", "session", "trigger_sequence")
    assert_equal "delta", second.dig("telemetry", "prompt", "mode")
    assert_equal second["full_invocation_text"].bytesize, second.dig("telemetry", "prompt", "selected_prompt_bytes")
    assert_nil second.dig("telemetry", "prompt", "full_prompt_bytes")
    assert_equal "not_attempted", second.dig("telemetry", "prompt", "graph_memory_status")
    assert_equal 10, second.dig("telemetry", "prompt", "components", "request")
  end

  test "session policy rolls idle, old, and over-budget sessions in that order" do
    out = run_shim_python(<<~PY)
      from datetime import datetime, timedelta, timezone
      now = datetime(2026, 9, 25, 12, 0, tzinfo=timezone.utc)
      def at(minutes_ago):
          return (now - timedelta(minutes=minutes_ago)).isoformat()
      policy = mod.normalize_session_policy({
          "idle_timeout_secs": 45 * 60, "max_age_secs": 240 * 60,
          "context_budget_tokens": 300000, "unknown": 5,
      })
      fresh = {"created_at": at(30), "last_finished_at": at(5), "last_context_tokens": 90000}
      idle = dict(fresh, last_finished_at=at(46))
      old = dict(fresh, created_at=at(241))
      big = dict(fresh, last_context_tokens=300001)
      everything = {"created_at": at(500), "last_finished_at": at(100), "last_context_tokens": 900000}
      unmeasured = dict(fresh, last_context_tokens=None)
      print(json.dumps({
          "policy": policy,
          "fresh": mod.session_policy_roll_reason(fresh, policy, now=now),
          "idle": mod.session_policy_roll_reason(idle, policy, now=now),
          "old": mod.session_policy_roll_reason(old, policy, now=now),
          "big": mod.session_policy_roll_reason(big, policy, now=now),
          "everything": mod.session_policy_roll_reason(everything, policy, now=now),
          "unmeasured": mod.session_policy_roll_reason(unmeasured, policy, now=now),
          "disabled": mod.session_policy_roll_reason(everything, mod.normalize_session_policy({"idle_timeout_secs": 0}), now=now),
          "absent": mod.session_policy_roll_reason(everything, mod.normalize_session_policy(None), now=now),
          "junk": mod.normalize_session_policy({"idle_timeout_secs": "soon", "max_age_secs": -5}),
          "notice": mod.session_policy_roll_notice("idle-timeout", idle, policy, now=now),
      }))
    PY

    result = JSON.parse(out)
    assert_equal({ "idle_timeout_secs" => 2700, "max_age_secs" => 14_400, "context_budget_tokens" => 300_000 }, result["policy"])
    assert_nil result["fresh"]
    assert_equal "idle-timeout", result["idle"]
    assert_equal "max-age", result["old"]
    assert_equal "context-budget", result["big"]
    assert_equal "idle-timeout", result["everything"]
    assert_nil result["unmeasured"], "an unmeasurable context never forces a roll"
    assert_nil result["disabled"]
    assert_nil result["absent"], "older HelixKit sends no policy and keeps resuming"
    assert_equal({}, result["junk"])
    assert_includes result["notice"], "idle for 46 minutes (limit 45)"
    assert_includes result["notice"], "helixkit-api.md"
  end

  test "context estimate is per provider request and absent for clamp subscription transports" do
    out = run_shim_python(<<~PY)
      events = {"telemetry_status": "detailed", "usage": {"input_tokens": 900000, "provider_request_count": 6}}
      print(json.dumps({
          "api_key": mod.context_tokens_estimate(events, "anthropic", "api_key"),
          "openai_subscription": mod.context_tokens_estimate(events, "openai", "oauth_account"),
          "claude_subscription": mod.context_tokens_estimate(events, "anthropic", "oauth_account"),
          "gemini_subscription": mod.context_tokens_estimate(events, "gemini", "oauth_account"),
          "legacy": mod.context_tokens_estimate({"telemetry_status": "legacy"}, "openai", "api_key"),
          "no_requests": mod.context_tokens_estimate(
              {"telemetry_status": "detailed", "usage": {"input_tokens": 5, "provider_request_count": 0}},
              "openai", "api_key",
          ),
      }))
    PY

    result = JSON.parse(out)
    assert_equal 150_000, result["api_key"]
    assert_equal 150_000, result["openai_subscription"]
    assert_nil result["claude_subscription"]
    assert_nil result["gemini_subscription"]
    assert_nil result["legacy"]
    assert_nil result["no_requests"]
  end

  test "an idle persistent session rolls to a full prompt with a fresh-session notice" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      from datetime import datetime, timedelta, timezone
      policy = {"idle_timeout_secs": 45 * 60, "max_age_secs": 240 * 60, "context_budget_tokens": 300000}
      first, _ = mod.persistent_trigger("sess-idle", "REQUEST FULL", None, "claude-opus-4-7", 30, session_policy=policy)
      path = mod.session_record_path("sess-idle")
      record = json.loads(path.read_text())
      recorded_context = record["last_context_tokens"]
      record["last_finished_at"] = (datetime.now(timezone.utc) - timedelta(minutes=50)).isoformat()
      path.write_text(json.dumps(record))
      second, code = mod.persistent_trigger(
          "sess-idle", "REQUEST FULL 2", "DELTA ONLY", "claude-opus-4-7", 30, session_policy=policy
      )
      retired = sorted(p.name for p in path.parent.glob("*.retired-idle-timeout.json"))
      print(json.dumps({"first": first, "second": second, "code": code,
                        "recorded_context": recorded_context, "retired": len(retired)}))
    PY

    result = JSON.parse(out)
    second = result["second"]
    assert_equal 120, result["recorded_context"]
    assert_equal 200, result["code"]
    assert_equal false, second["session_resumed"]
    assert_not_equal result.dig("first", "chaos_session_id"), second["chaos_session_id"]
    assert_equal "rolled", second.dig("telemetry", "session", "outcome")
    assert_equal "idle-timeout", second.dig("telemetry", "session", "roll_reason")
    assert_equal "idle-timeout", second["session_roll_reason"]
    assert_equal "full", second.dig("telemetry", "prompt", "mode")
    assert_includes second["full_invocation_text"], "SOUL FIRST"
    assert_includes second["full_invocation_text"], "REQUEST FULL 2"
    assert_includes second["full_invocation_text"], "Runtime notice: fresh session."
    assert_not_includes second["full_invocation_text"], "DELTA ONLY"
    assert_equal 1, result["retired"]
  end

  test "a note left before the break is shown only to a fresh session in its conversation, then removed" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      from datetime import datetime, timedelta, timezone
      policy = {"idle_timeout_secs": 45 * 60}
      note = mod.bench_note_path("convA")
      prompts = []
      real = mod.run_chaos
      def recording(model, timeout_secs, prompt, *args, **kwargs):
          prompts.append(prompt)
          return real(model, timeout_secs, prompt, *args, **kwargs)
      mod.run_chaos = recording
      first, _ = mod.persistent_trigger("sess-bench", "REQUEST FULL", None, "claude-opus-4-7", 30,
                                        session_policy=policy, conversation_id="convA")
      note.parent.mkdir(parents=True, exist_ok=True)
      written = (datetime.now(timezone.utc) - timedelta(minutes=52)).isoformat()
      note.write_text(json.dumps({"note": "Zebra-quartz hunch about 14:20.\\nNot checked yet, ask Daniel.",
                                  "written_at": written, "generation": "g1"}))
      other_resumed, _ = mod.persistent_trigger("sess-bench", "REQUEST FULL 2", "DELTA ONLY", "claude-opus-4-7", 30,
                                                session_policy=policy, conversation_id="convB")
      resumed = other_resumed
      kept_on_resume = note.exists()
      path = mod.session_record_path("sess-bench")
      record = json.loads(path.read_text())
      record["last_finished_at"] = (datetime.now(timezone.utc) - timedelta(minutes=50)).isoformat()
      path.write_text(json.dumps(record))
      other, _ = mod.persistent_trigger("sess-other", "OTHER FULL", None, "claude-opus-4-7", 30,
                                        session_policy=policy, conversation_id="convB")
      kept_for_other = note.exists()
      fresh, _ = mod.persistent_trigger("sess-bench", "REQUEST FULL 3", "DELTA ONLY", "claude-opus-4-7", 30,
                                        session_policy=policy, conversation_id="convA")
      print(json.dumps({
          "resumed_prompt": prompts[1], "resumed_flag": resumed["session_resumed"],
          "other_prompt": prompts[2], "fresh_prompt": prompts[3], "fresh": fresh,
          "kept_on_resume": kept_on_resume, "kept_for_other": kept_for_other, "left": note.exists(),
          "unsafe": [mod.bench_note_path(v) is None for v in ("../x", "a/b", "", None, "x" * 65)],
      }))
    PY

    result = JSON.parse(out)
    assert_equal true, result["resumed_flag"]
    assert_not_includes result["resumed_prompt"], "before the break"
    assert_equal true, result["kept_on_resume"]
    assert_not_includes result["other_prompt"], "before the break"
    assert_equal true, result["kept_for_other"]
    # The model is given the note, quoted as the resident's own words.
    assert_includes result["fresh_prompt"], "Runtime notice: fresh session."
    assert_includes result["fresh_prompt"], "Runtime notice: a note you left yourself before the break (use or drop)."
    assert_includes result["fresh_prompt"], "About 52 minutes ago"
    assert_includes result["fresh_prompt"], "> Zebra-quartz hunch about 14:20.\n> Not checked yet, ask Daniel."
    assert_includes result["fresh_prompt"], "your own words"
    # What the house is sent, and stores, carries the notice without the note.
    reported = result["fresh"].to_json
    assert_includes result["fresh"]["full_invocation_text"], "Runtime notice: a note you left yourself before the break (use or drop)."
    assert_includes result["fresh"]["full_invocation_text"], "[bench note withheld from house diagnostics]"
    assert_not_includes reported, "Zebra-quartz"
    assert_not_includes reported, "ask Daniel"
    assert_equal false, result["left"]
    assert_equal [ true ] * 5, result["unsafe"]
  end

  test "a note left before the break survives a failed or timed-out fresh turn, unreported, and a rewrite is kept" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      import subprocess
      note = mod.bench_note_path("convA")
      note.parent.mkdir(parents=True, exist_ok=True)
      def leave(generation):
          note.write_text(json.dumps({"note": "Zebra-quartz hunch.\\nNot checked yet, ask Daniel.", "generation": generation}))
      leave("g1")
      real = mod.run_chaos
      def failing(*args, **kwargs):
          result = real(*args, **kwargs)
          result.returncode = 1
          result.stderr = "boom while reading: > Zebra-quartz hunch.\\n> Not checked yet, ask Daniel."
          return result
      mod.run_chaos = failing
      failed, _ = mod.persistent_trigger("sess-fail", "REQUEST", None, "claude-opus-4-7", 30, conversation_id="convA")
      after_failure = note.exists()
      def timing_out(*args, **kwargs):
          raise subprocess.TimeoutExpired("chaos", 30, output=b'{"echo": "Zebra-quartz hunch.\\\\nNot checked yet, ask Daniel."}')
      mod.run_chaos = timing_out
      timed_out, _ = mod.persistent_trigger("sess-fail", "REQUEST", None, "claude-opus-4-7", 30, conversation_id="convA")
      after_timeout = note.exists()
      # The same words left again during the turn are a new write, and stay.
      def rewriting(*args, **kwargs):
          leave("g2")
          return real(*args, **kwargs)
      mod.run_chaos = rewriting
      ok, _ = mod.persistent_trigger("sess-fail", "REQUEST", None, "claude-opus-4-7", 30, conversation_id="convA")
      kept = json.loads(note.read_text())["generation"] if note.exists() else None
      mod.run_chaos = real
      mod.retire_session_record("sess-fail", reason="test")
      mod.persistent_trigger("sess-fail", "REQUEST", None, "claude-opus-4-7", 30, conversation_id="convA")
      print(json.dumps({"after_failure": after_failure, "after_timeout": after_timeout, "kept": kept,
                        "reported": json.dumps([failed, timed_out, ok]), "finally_left": note.exists(),
                        "failed_status": failed["status"], "timeout_status": timed_out["status"]}))
    PY

    result = JSON.parse(out)
    assert_equal "error", result["failed_status"]
    assert_equal "timeout", result["timeout_status"]
    assert_equal true, result["after_failure"]
    assert_equal true, result["after_timeout"]
    assert_equal "g2", result["kept"]
    assert_not_includes result["reported"], "Zebra-quartz"
    assert_not_includes result["reported"], "ask Daniel"
    assert_includes result["reported"], "[bench note withheld from house diagnostics]"
    assert_equal false, result["finally_left"]
  end

  test "a quiet wake keeps the reply as the note, tells the house only that one was left, and a resumed turn drops it" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      import os
      policy = {"idle_timeout_secs": 45 * 60}
      note = mod.bench_note_path("convA")
      said, envs, prompts = [], [], []
      real_events, real_popen = mod.parse_events, mod.subprocess.Popen
      def events(stdout):
          parsed = real_events(stdout)
          if said:
              parsed["agent_messages"] = list(said)
          return parsed
      mod.parse_events = events
      real = mod.run_chaos
      def recording(model, timeout_secs, prompt, *args, **kwargs):
          prompts.append(prompt)
          envs.append(bool(getattr(mod._activity_context, "quiet_wake", False)))
          return real(model, timeout_secs, prompt, *args, **kwargs)
      mod.run_chaos = recording
      def wake(session="sess-q"):
          mod._activity_context.quiet_wake = True
          try:
              return mod.persistent_trigger(session, "QUIET QUESTION", None, "claude-opus-4-7", 30,
                                            session_policy=policy, conversation_id="convA", quiet_wake=True)[0]
          finally:
              mod._activity_context.quiet_wake = False
      no_session = wake()
      mod.persistent_trigger("sess-q", "REQUEST FULL", None, "claude-opus-4-7", 30, session_policy=policy, conversation_id="convA")
      said[:] = ["Looking at what I had open.", "Nothing."]
      nothing = wake()
      after_nothing = note.exists()
      said[:] = ["Let me look.", "Zebra-quartz hunch about 14:20.\\nNot checked yet, ask Daniel."]
      kept = wake()
      stored = json.loads(note.read_text())
      mode = oct(note.stat().st_mode & 0o777)
      said[:] = []
      mod.persistent_trigger("sess-q", "REQUEST FULL 2", "DELTA", "claude-opus-4-7", 30, session_policy=policy, conversation_id="convA")
      print(json.dumps({"no_session": no_session, "nothing": nothing, "after_nothing": after_nothing, "kept": kept,
                        "stored": stored["note"], "mode": mode, "after_resume": note.exists(),
                        "wake_runs": envs, "prompts": prompts}))
    PY

    result = JSON.parse(out)
    assert_equal({ "outcome" => "skipped", "reason" => "no-session" }, result.dig("no_session", "quiet_wake"))
    assert_equal({ "outcome" => "nothing" }, result.dig("nothing", "quiet_wake"))
    assert_equal "[quiet wake: nothing left]", result.dig("nothing", "stdout")
    assert_equal false, result["after_nothing"]
    assert_equal({ "outcome" => "kept" }, result.dig("kept", "quiet_wake"))
    assert_equal true, result.dig("kept", "session_resumed")
    # Only the last thing said is the note.
    assert_equal "Zebra-quartz hunch about 14:20.\nNot checked yet, ask Daniel.", result["stored"]
    assert_equal "0o600", result["mode"]
    reported = result["kept"].to_json
    assert_not_includes reported, "Zebra-quartz"
    assert_not_includes reported, "ask Daniel"
    assert_not_includes reported, "Let me look"
    assert_not_includes result["nothing"].to_json, "Looking at what I had open"
    # The sitting went on: what it left itself is not owed to a later one.
    assert_equal false, result["after_resume"]
    # No run for the skipped wake; the quiet wakes resume with the delta only.
    assert_equal [ false, true, true, false ], result["wake_runs"]
    assert_equal "QUIET QUESTION", result["prompts"][1].lines.first.strip
  end

  test "nothing the resident or its tools wrote leaves a quiet turn, on any way out" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      import subprocess
      policy = {"idle_timeout_secs": 45 * 60}
      real = mod.run_chaos
      real_events = mod.parse_events
      said = []
      def events(stdout):
          parsed = real_events(stdout)
          if said:
              parsed["agent_messages"] = list(said)
              parsed["errors"] = ["CANARY-ERR provider said something"]
          return parsed
      mod.parse_events = events
      def first_turn():
          mod.run_chaos = real
          said[:] = []
          mod.persistent_trigger("sess-q", "REQUEST FULL", None, "claude-opus-4-7", 30, session_policy=policy, conversation_id="convA")
      def wake():
          body, status = mod.persistent_trigger("sess-q", "QUIET QUESTION CANARY-PROMPT", None, "claude-opus-4-7", 30,
                                                session_policy=policy, conversation_id="convA", quiet_wake=True,
                                                memory_notice="CANARY-MEMORY recalled line")
          return {"body": body, "status": status}
      results = {}

      first_turn()
      def noisy(*args, **kwargs):
          result = real(*args, **kwargs)
          result.stderr = "CANARY-STDERR tool wrote this"
          return result
      mod.run_chaos = noisy
      said[:] = ["CANARY-SAID thinking aloud", "nothing"]
      results["nothing"] = wake()
      said[:] = ["CANARY-SAID thinking aloud", "CANARY-NOTE the hunch"]
      results["kept"] = wake()

      def timing_out(*args, **kwargs):
          raise subprocess.TimeoutExpired(["chaos"], 30, output="CANARY-STDOUT half a reply", stderr="CANARY-STDERR half an error")
      mod.run_chaos = timing_out
      results["timeout"] = wake()
      results["timeout_mapped"] = mod.session_record_path("sess-q").exists()

      first_turn()
      def refusing(*args, **kwargs):
          raise mod.PreExecRefusal("imported_home_invalid", "CANARY-REFUSAL /home/agent/private-path")
      mod.run_chaos = refusing
      results["refused"] = wake()

      first_turn()
      def failing(*args, **kwargs):
          result = real(*args, **kwargs)
          result.returncode = 1
          result.stderr = "CANARY-STDERR crash text"
          return result
      mod.run_chaos = failing
      said[:] = ["CANARY-SAID before the crash"]
      results["failed"] = wake()
      print(json.dumps(results))
    PY

    result = JSON.parse(out)
    assert_not_includes out, "CANARY"
    assert_equal({ "outcome" => "nothing" }, result.dig("nothing", "body", "quiet_wake"))
    assert_equal({ "outcome" => "kept" }, result.dig("kept", "body", "quiet_wake"))
    assert_equal({ "outcome" => "failed" }, result.dig("timeout", "body", "quiet_wake"))
    assert_equal "timeout", result.dig("timeout", "body", "status")
    assert_equal 504, result.dig("timeout", "status")
    # A resume that timed out may be half-written: that mapping is retired, as for any turn.
    assert_equal false, result["timeout_mapped"]
    assert_equal({ "outcome" => "failed" }, result.dig("refused", "body", "quiet_wake"))
    assert_equal({ "code" => "imported_home_invalid", "message" => "withheld: quiet wake" }, result.dig("refused", "body", "runtime_failure"))
    assert_equal({ "outcome" => "skipped", "reason" => "resume-failed" }, result.dig("failed", "body", "quiet_wake"))
    %w[nothing kept timeout refused failed].each do |path|
      body = result.dig(path, "body")
      assert_equal "", body["stderr"], path
      assert_equal "[quiet wake: the house's question; see request_text]", body["full_invocation_text"], path
      assert_empty body.keys - %w[session_id quiet_wake stdout stderr full_invocation_text status returncode timeout_secs
        chaos_session_id session_resumed fresh_fallback session_roll_reason error_kind usage telemetry runtime_failure], path
    end
    # The numbers the house measures the wake by still arrive.
    assert_equal "claude-opus-4-7", result.dig("kept", "body", "telemetry", "runtime", "model")
    assert_kind_of Integer, result.dig("kept", "body", "telemetry", "prompt", "selected_prompt_bytes")
  end

  test "the runtime says on its health check that it knows the quiet wake" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      print(json.dumps(mod.health()))
    PY
    assert_includes JSON.parse(out)["capabilities"], "quiet_note"
  end

  test "a quiet wake reads the session's real size from Chaos when the shim has none" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      import sqlite3
      policy = {"idle_timeout_secs": 45 * 60}
      mod.persistent_trigger("sess-q", "REQUEST FULL", None, "claude-opus-4-7", 30, session_policy=policy, conversation_id="convA")
      path = mod.session_record_path("sess-q")
      record = json.loads(path.read_text())
      record["last_context_tokens"] = None
      path.write_text(json.dumps(record))
      pid = record["chaos_process_id"]
      absent = mod.chaos_context_tokens(pid)
      db = sqlite3.connect(str(mod.CHAOS_HOME / "journal.sqlite"))
      db.execute("CREATE TABLE journal_entries (process_id TEXT, seq INTEGER, recorded_at INTEGER, item_type TEXT, payload_json TEXT, PRIMARY KEY (process_id, seq))")
      def count(seq, total, process=pid):
          event = {"type": "event_msg", "payload": {"type": "token_count", "info": {"last_token_usage": {"total_tokens": total}}}}
          db.execute("INSERT INTO journal_entries VALUES (?, ?, 0, 'event_msg', ?)", (process, seq, json.dumps(event)))
      count(1, 290000)
      count(2, 120000)
      count(9, 999999, process="someone-else")
      db.execute("INSERT INTO journal_entries VALUES (?, 3, 0, 'event_msg', ?)", (pid, json.dumps({"payload": {"type": "agent_message"}})))
      db.commit()
      def wake():
          return mod.persistent_trigger("sess-q", "QUIET QUESTION", None, "claude-opus-4-7", 30,
                                        session_policy=policy, conversation_id="convA", quiet_wake=True)[0]["quiet_wake"]
      roomy_size = mod.chaos_context_tokens(pid)
      roomy = wake()
      record = json.loads(path.read_text())
      record["last_context_tokens"] = None
      path.write_text(json.dumps(record))
      count(4, mod.QUIET_WAKE_CONTEXT_CEILING + 5)
      db.commit()
      crowded = wake()
      print(json.dumps({"absent": absent, "roomy_size": roomy_size, "roomy": roomy, "crowded": crowded}))
    PY

    result = JSON.parse(out)
    assert_nil result["absent"], "no journal file is no answer, not an error"
    assert_equal 120_000, result["roomy_size"], "the newest count for this session, not the largest or another session's"
    assert_not_equal "skipped", result.dig("roomy", "outcome")
    assert_equal({ "outcome" => "skipped", "reason" => "near-compaction" }, result["crowded"])
  end

  test "a bench belongs to a conversation only, and a delivered note is withheld line by line" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      ids = [mod.bench_conversation_id(kind, "12345") for kind in ("conversation", "quiet_note", "telegram", "wake", None)]
      note = chr(10).join(['ask "D" ' + chr(92) + ' soon', "no", "fine", "ab"])
      mod.write_bench_note("convA", note)
      notice = mod.bench_note_notice("convA")
      raw = "he said: " + note.replace(chr(10), " / ")
      escaped = json.dumps({"text": note})
      print(json.dumps({"ids": ids, "raw": mod.withhold_text(raw, notice), "escaped": mod.withhold_text(escaped, notice)}))
    PY

    result = JSON.parse(out)
    assert_equal [ "12345", "12345", nil, nil, nil ], result["ids"]
    assert_not_includes result["raw"], "ask"
    assert_not_includes result["raw"], "fine"
    assert_includes result["raw"], "ab", "a two-letter line is too common a string to blank everywhere"
    assert_not_includes result["escaped"], "ask"
    assert_not_includes result["escaped"], "soon"
    assert_not_includes result["escaped"], "fine"
  end

  test "a quiet wake never retires, restarts or crowds a session" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      from datetime import datetime, timedelta, timezone
      policy = {"idle_timeout_secs": 45 * 60}
      runs = []
      real = mod.run_chaos
      def recording(*args, **kwargs):
          runs.append(1)
          return real(*args, **kwargs)
      mod.run_chaos = recording
      mod.persistent_trigger("sess-q", "REQUEST FULL", None, "claude-opus-4-7", 30, session_policy=policy, conversation_id="convA")
      path = mod.session_record_path("sess-q")
      def wake():
          return mod.persistent_trigger("sess-q", "QUIET QUESTION", None, "claude-opus-4-7", 30,
                                        session_policy=policy, conversation_id="convA", quiet_wake=True)[0]
      record = json.loads(path.read_text())
      record["last_context_tokens"] = mod.QUIET_WAKE_CONTEXT_CEILING
      path.write_text(json.dumps(record))
      crowded = wake()
      record["last_context_tokens"] = 120
      record["last_finished_at"] = (datetime.now(timezone.utc) - timedelta(minutes=50)).isoformat()
      path.write_text(json.dumps(record))
      late = wake()
      still_mapped = path.exists()
      stale = json.loads(path.read_text())
      stale["last_finished_at"] = datetime.now(timezone.utc).isoformat()
      stale["chaos_process_id"] = "gone"
      path.write_text(json.dumps(stale))
      def failing(*args, **kwargs):
          runs.append(1)
          result = real(*args, **kwargs)
          result.returncode = 1
          return result
      mod.run_chaos = failing
      broken = wake()
      print(json.dumps({"crowded": crowded["quiet_wake"], "late": late["quiet_wake"], "still_mapped": still_mapped,
                        "broken": broken["quiet_wake"], "runs": len(runs)}))
    PY

    result = JSON.parse(out)
    assert_equal({ "outcome" => "skipped", "reason" => "near-compaction" }, result["crowded"])
    assert_equal({ "outcome" => "skipped", "reason" => "would-roll:idle-timeout" }, result["late"])
    assert_equal true, result["still_mapped"], "a late quiet wake must leave the retirement to the next real turn"
    assert_equal({ "outcome" => "skipped", "reason" => "resume-failed" }, result["broken"])
    # The first turn and the one failed resume: no fresh run behind a quiet wake.
    assert_equal 2, result["runs"]
  end

  test "an over-budget persistent session rolls on the next trigger" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      policy = {"context_budget_tokens": 100}
      mod.persistent_trigger("sess-budget", "REQUEST FULL", None, "claude-opus-4-7", 30, session_policy=policy)
      second, _ = mod.persistent_trigger("sess-budget", "REQUEST FULL 2", "DELTA", "claude-opus-4-7", 30, session_policy=policy)
      third, _ = mod.persistent_trigger("sess-budget", "REQUEST FULL 3", "DELTA", "claude-opus-4-7", 30)
      print(json.dumps({"second": second, "third": third}))
    PY

    result = JSON.parse(out)
    assert_equal "context-budget", result.dig("second", "telemetry", "session", "roll_reason")
    assert_includes result.dig("second", "full_invocation_text"), "about 120 tokens (budget 100)"
    assert_equal "resumed", result.dig("third", "telemetry", "session", "outcome"), "no policy means resume"
  end

  test "explicit safeguard roll is reported even when no sidecar mapping exists" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      response, code = mod.persistent_trigger(
          "sess-safeguard-no-record", "REQUEST FULL", None,
          "claude-opus-4-7", 30, roll_session=True
      )
      print(json.dumps({"response": response, "code": code}))
    PY

    result = JSON.parse(out)
    assert_equal 200, result["code"]
    assert_equal "fresh", result.dig("response", "telemetry", "session", "outcome")
    assert_equal "safeguard-detected", result.dig("response", "telemetry", "session", "roll_reason")
    assert_equal "safeguard-detected", result.dig("response", "session_roll_reason")
  end

  test "successful resume does not rebuild the full prompt or reread journals" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      first, _ = mod.persistent_trigger("sess-no-reread", "REQUEST ONE", None, "claude-opus-4-7", 30)

      def fail_if_journals_are_read():
          raise AssertionError("successful resume rebuilt memory context")
      mod.memory_context = fail_if_journals_are_read

      second, code = mod.persistent_trigger(
          "sess-no-reread", "REQUEST TWO", "DELTA ONLY", "claude-opus-4-7", 30
      )
      print(json.dumps({"first": first, "second": second, "code": code}))
    PY

    result = JSON.parse(out)
    assert_equal 200, result["code"]
    assert_equal true, result.dig("second", "session_resumed")
    assert result.dig("second", "full_invocation_text").start_with?("DELTA ONLY")
    assert_includes result.dig("second", "full_invocation_text"), "<mnemodyne-command-reference/>"
    assert_nil result.dig("second", "telemetry", "prompt", "full_prompt_bytes")
  end

  test "stale resume falls back to one fresh full-identity retry" do
    out = run_shim_python(<<~PY, fake_chaos: :always_fresh_pid)
      first, _ = mod.persistent_trigger("sess-3", "REQUEST ONE", None, "claude-opus-4-7", 30)
      # Fake chaos mints a NEW pid on resume too, so the shim must detect the
      # stale marker and retry fresh with full identity.
      second, code2 = mod.persistent_trigger("sess-3", "REQUEST TWO", "DELTA ONLY", "claude-opus-4-7", 30)
      print(json.dumps({"first": first, "second": second, "code2": code2}))
    PY

    result = JSON.parse(out)
    second = result["second"]

    assert_equal 200, result["code2"]
    assert_equal false, second["session_resumed"]
    assert_equal true, second["fresh_fallback"]
    assert_equal "resume-failed", second["session_roll_reason"]
    assert_equal "fresh_fallback", second.dig("telemetry", "session", "outcome")
    assert_equal "trigger", second.dig("telemetry", "usage", "scope")
    assert_equal 240, second.dig("telemetry", "usage", "input_tokens")
    assert_equal 2, second.dig("telemetry", "usage", "provider_request_count")
    assert_includes second["full_invocation_text"], "SOUL FIRST", "fallback must re-inject identity"
    assert_includes second["full_invocation_text"], "REQUEST TWO"
    assert_not_includes second["full_invocation_text"], "DELTA ONLY", "the fallback retry must use the full prompt"
  end

  test "resume timeout retires the ambiguous session mapping" do
    out = run_shim_python(<<~PY)
      events = mod.parse_events('{"type":"process.started","process_id":"pid-timeout"}\\n' +
        '{"type":"turn.completed","usage":{"input_tokens":50,"cached_input_tokens":0,"output_tokens":5}}')
      mod.save_session_record("sess-timeout", "claude-opus-4-7", events)

      def time_out(*args, **kwargs):
          raise mod.subprocess.TimeoutExpired(cmd="chaos", timeout=30)
      mod.run_chaos = time_out

      response, code = mod.persistent_trigger(
          "sess-timeout", "REQUEST FULL", "DELTA ONLY", "claude-opus-4-7", 30
      )
      print(json.dumps({
          "response": response,
          "code": code,
          "record": mod.load_session_record("sess-timeout"),
      }))
    PY

    result = JSON.parse(out)
    assert_equal 504, result["code"]
    assert_equal "timeout", result.dig("response", "status")
    assert_equal "resume_timeout", result.dig("response", "telemetry", "session", "outcome")
    assert_equal "incomplete", result.dig("response", "telemetry", "chaos_telemetry_status")
    assert_nil result["record"]
  end

  test "timeout salvages partial versioned usage and marks it incomplete" do
    out = run_shim_python(<<~PY)
      initial = mod.parse_events(
        '{"type":"process.started","process_id":"pid-partial"}\\n' +
        '{"type":"turn.completed","usage":{"input_tokens":50,"cached_input_tokens":0,"output_tokens":5}}'
      )
      mod.save_session_record("sess-partial", "claude-opus-4-7", initial)
      partial = "\\n".join([
        '{"type":"process.started","process_id":"pid-partial"}',
        '{"type":"invocation.completed","telemetry_schema_version":1,"usage":' +
          '{"scope":"invocation","input_tokens":90,"uncached_input_tokens":10,' +
          '"cache_creation_input_tokens":20,"cache_read_input_tokens":60,' +
          '"output_tokens":8,"provider_request_count":2}}',
      ])

      def time_out(*args, **kwargs):
          raise mod.subprocess.TimeoutExpired(
              cmd="chaos", timeout=30, output=partial, stderr="partial stderr"
          )
      mod.run_chaos = time_out

      response, code = mod.persistent_trigger(
          "sess-partial", "REQUEST FULL", "DELTA ONLY", "claude-opus-4-7", 30
      )
      print(json.dumps({
          "response": response,
          "code": code,
          "record": mod.load_session_record("sess-partial"),
      }))
    PY

    result = JSON.parse(out)
    response = result["response"]
    assert_equal 504, result["code"]
    assert_equal false, response["session_resumed"]
    assert_equal 90, response.dig("telemetry", "usage", "input_tokens")
    assert_equal 20, response.dig("telemetry", "usage", "cache_creation_input_tokens")
    assert_equal false, response.dig("telemetry", "usage", "complete")
    assert_equal false, response.dig("usage", "complete")
    assert_equal "partial stderr", response["stderr"]
    assert_equal "incomplete", response.dig("telemetry", "chaos_telemetry_status")
    assert_nil result["record"]
  end

  test "model-only change resumes the same session and records the new model" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      first, _ = mod.persistent_trigger("sess-4", "REQUEST ONE", None, "claude-opus-4-7", 30)
      second, _ = mod.persistent_trigger("sess-4", "REQUEST TWO", "DELTA ONLY", "claude-haiku-4-5", 30)
      record = mod.load_session_record("sess-4")
      print(json.dumps({"first": first, "second": second, "record": record}))
    PY

    result = JSON.parse(out)
    second = result["second"]
    assert_equal true, second["session_resumed"]
    assert_nil second["session_roll_reason"]
    assert_equal "resumed", second.dig("telemetry", "session", "outcome")
    assert_equal "claude-haiku-4-5", second.dig("telemetry", "runtime", "model")
    assert_equal result.dig("first", "chaos_session_id"), second["chaos_session_id"]
    assert_equal "claude-haiku-4-5", result.dig("record", "model")
    assert_equal "claude-opus-4-7", result.dig("record", "previous_model")
  end

  test "provider change still rolls the session" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      first, _ = mod.persistent_trigger("sess-5", "REQUEST ONE", None, "claude-opus-4-7", 30, provider="anthropic")
      second, _ = mod.persistent_trigger("sess-5", "REQUEST TWO", "DELTA ONLY", "gpt-6.1-sol", 30, provider="openai")
      print(json.dumps({"first": first, "second": second}))
    PY

    result = JSON.parse(out)
    assert_equal "provider-changed", result.dig("second", "session_roll_reason")
    assert_not_equal result.dig("first", "chaos_session_id"), result.dig("second", "chaos_session_id")
  end

  # Chaos reports a model change on resume as an item of type "error". It is
  # advice, not a failure: the turn completes on the new model.
  test "the model-change advisory item does not count as a turn error" do
    out = run_shim_python(<<~PY)
      lines = [
          json.dumps({"type": "process.started", "process_id": "pid-1"}),
          json.dumps({"type": "item.completed", "item": {"id": "item_0", "type": "error",
              "message": "This session was recorded with model `a` but is resuming with `b`."}}),
          json.dumps({"type": "item.completed", "item": {"id": "2", "type": "agent_message", "text": "ok"}}),
      ]
      events = mod.parse_events(chr(10).join(lines))
      print(json.dumps({"errors": events["errors"], "messages": events["agent_messages"]}))
    PY

    result = JSON.parse(out)
    assert_empty result["errors"]
    assert_equal [ "ok" ], result["messages"]
  end

  test "graph preview subprocess is bounded and fails open" do
    out = run_shim_python(<<~PY)
      from types import SimpleNamespace
      calls = []
      def run(command, **kw):
          calls.append((command, kw))
          return SimpleNamespace(returncode=0, stdout="CANDIDATE")
      mod.subprocess.run = run
      assert mod.graph_memory_notice(None) == ""
      assert mod.graph_memory_notice({"enabled": False}) == ""
      assert calls == []
      assert mod.graph_memory_notice({"enabled": True, "query": "Synthetic"}) == "<mnemodyne-preview-attempted/>\\nCANDIDATE"
      assert calls[0][1]["timeout"] == 2.5
      assert calls[0][0][-1] == "--preview"
      def timeout(*a, **kw):
          raise mod.subprocess.TimeoutExpired("synthetic", 2.5)
      mod.subprocess.run = timeout
      notice = mod.graph_memory_notice({"enabled": True, "query": "Synthetic"})
      assert notice.strip() == "<mnemodyne-preview-attempted/>" and notice.status == "timeout"
      prompt, components = mod.build_prompt_with_components("Synthetic", memory_notice=notice)
      telemetry = mod.prompt_telemetry(prompt, None, prompt, "full", components)
      assert telemetry["graph_memory_status"] == "timeout"
      assert "graph_memory_status" not in telemetry["components"]
      assert "<mnemodyne-preview-attempted/>" in prompt
      print(json.dumps({"ok": True}))
    PY
    assert JSON.parse(out)["ok"]
  end

  test "graph candidates reach fresh and resumed prompts without becoming transcript" do
    out = run_shim_python(<<~PY, fake_chaos: :echo_resumed_pid)
      captured = []
      original = mod.run_chaos
      def run(model, timeout, prompt, **kw):
          captured.append(prompt)
          return original(model, timeout, prompt, **kw)
      mod.run_chaos = run
      first = mod.persistent_trigger("graph-session", "LIVE FIRST", None, "claude", 30, memory_notice="GRAPH FIRST")
      second = mod.persistent_trigger("graph-session", "LIVE FULL", "LIVE DELTA", "claude", 30, memory_notice="GRAPH SECOND")
      assert "GRAPH FIRST" in captured[0]
      assert "LIVE DELTA" in captured[1] and "GRAPH SECOND" in captured[1]
      assert "GRAPH FIRST" not in captured[1]
      print(json.dumps({"ok": True}))
    PY
    assert JSON.parse(out)["ok"]
  end

  private

  # Runs a Python snippet with trigger_shim.py loaded as `mod`, an isolated
  # identity dir + chaos home, jsonify stubbed to identity (no Flask needed),
  # and CHAOS_BIN pointing at a fake chaos script.
  def run_shim_python(snippet, fake_chaos: nil)
    Dir.mktmpdir do |dir|
      dir = Pathname.new(dir)
      identity = dir / "identity"
      (identity / "memory" / "daily-journals").mkpath
      (identity / "soul.md").write("SOUL FIRST\n")
      chaos_home = dir / "chaos-home"
      chaos_home.mkpath

      chaos_bin = dir / "fake-chaos"
      chaos_bin.write(fake_chaos_script(fake_chaos))
      chaos_bin.chmod(0o755)

      script = Rails.root.join("agent-runtime/trigger_shim.py")
      command = <<~PY
        import importlib.util, json
        spec = importlib.util.spec_from_file_location("trigger_shim", #{script.to_s.inspect})
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        mod.jsonify = lambda payload: payload
        # The fake chaos stands for a current Chaos, which reads CHAOS_AUTH_HOME
        # (seuros/chaos#152); test/runtime/single_chaos_home_test.py covers the probe.
        mod._auth_home_supported = True
        #{snippet}
      PY
      env = {
        "TRIGGER_BEARER_TOKEN" => "tr_test",
        "AGENT_IDENTITY_PATH" => identity.to_s,
        "AGENT_RUNTIME_DOCS_PATH" => Rails.root.join("agent-runtime/docs").to_s,
        "AGENT_REPO_PATH" => dir.to_s,
        "CHAOS_HOME" => chaos_home.to_s,
        "CHAOS_BIN" => chaos_bin.to_s,
        "CLAUDE_CONFIG_DIR" => (dir / "state" / "claude").to_s,
        "CHAOS_AGY_HOME" => (dir / "state" / "antigravity").to_s,
        "AGY_BIN" => (dir / "fake-agy").to_s,
        "SCRIPT_BIN" => "/usr/bin/script",
        "CHAOS_ANTHROPIC_CACHE_TTL" => "1h"
      }
      stdout, stderr, status = Open3.capture3(env, "python3", "-c", command)
      assert status.success?, stderr
      stdout.lines.last.to_s
    end
  end

  # A fake `chaos` that consumes stdin and emits the JSONL events the shim
  # parses. :echo_resumed_pid honours `resume <pid>` (well-behaved chaos);
  # :always_fresh_pid mints a new pid every run (stale-marker scenario).
  def fake_chaos_script(mode)
    honour_resume = (mode != :always_fresh_pid)
    <<~PYTHON
      #!/usr/bin/env python3
      import json, sys, uuid

      args = sys.argv[1:]
      if args and args[0] == "--version":
          print("fake-chaos 0.0.1")
          sys.exit(0)
      sys.stdin.read()

      pid = None
      if #{honour_resume ? 'True' : 'False'} and "resume" in args:
          pid = args[args.index("resume") + 1]
      if pid is None:
          pid = f"pid-{uuid.uuid4()}"

      print(json.dumps({"type": "process.started", "process_id": pid}))
      print(json.dumps({"type": "item.completed", "item": {"id": "1", "type": "agent_message", "text": "fake reply"}}))
      print(json.dumps({
        "type": "turn.completed",
        "telemetry_schema_version": 1,
        "usage": {
          "scope": "invocation",
          "input_tokens": 120,
          "uncached_input_tokens": 80,
          "cache_creation_input_tokens": 10,
          "cache_read_input_tokens": 30,
          "output_tokens": 9,
          "provider_request_count": 1,
        },
        "session_usage": {
          "scope": "process_cumulative",
          "input_tokens": 120,
          "output_tokens": 9,
          "provider_request_count": 1,
        },
      }))
    PYTHON
  end

end
