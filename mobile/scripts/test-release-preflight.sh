#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PREFLIGHT="$SCRIPT_DIR/release-preflight.sh"

expect_pass() {
  local label="$1"
  shift
  if ! "$@" >/dev/null 2>&1; then
    echo "FAIL (expected pass): $label" >&2
    exit 1
  fi
}

expect_fail() {
  local label="$1"
  local pattern="$2"
  shift 2
  local out
  if out="$("$@" 2>&1)"; then
    echo "FAIL (expected failure): $label" >&2
    exit 1
  fi
  if ! printf '%s\n' "$out" | grep -Fq "$pattern"; then
    echo "FAIL (unexpected diagnostic for $label): $out" >&2
    exit 1
  fi
}

# Android input validation
expect_pass "android valid semver + positive code" "$PREFLIGHT" android-inputs "1.0.0" "1"
expect_pass "android valid major.minor + prerelease" "$PREFLIGHT" android-inputs "1.2-beta.1" "42"
expect_fail "android zero version_code" "version_code must be a positive integer" "$PREFLIGHT" android-inputs "1.0.0" "0"
expect_fail "android non-numeric version_code" "version_code must be a positive integer" "$PREFLIGHT" android-inputs "1.0.0" "abc"
expect_fail "android bad version_name" "version_name must look like semver" "$PREFLIGHT" android-inputs "v1" "1"

# Android secret fail-closed check
expect_fail "android missing secrets" "Missing required secrets in android-release-signing" \
  env -u ANDROID_RELEASE_KEYSTORE_BASE64 -u ANDROID_RELEASE_KEYSTORE_PASSWORD -u ANDROID_RELEASE_KEY_ALIAS -u ANDROID_RELEASE_KEY_PASSWORD \
  "$PREFLIGHT" android-secrets
expect_pass "android all secrets present" \
  env ANDROID_RELEASE_KEYSTORE_BASE64=x ANDROID_RELEASE_KEYSTORE_PASSWORD=x ANDROID_RELEASE_KEY_ALIAS=x ANDROID_RELEASE_KEY_PASSWORD=x \
  "$PREFLIGHT" android-secrets

# iOS input validation
expect_pass "ios valid version + build" "$PREFLIGHT" ios-inputs "1.0.0" "1"
expect_pass "ios valid major.minor" "$PREFLIGHT" ios-inputs "1.2" "15"
expect_fail "ios zero build_number" "build_number must be a positive integer" "$PREFLIGHT" ios-inputs "1.0.0" "0"
expect_fail "ios semver prerelease rejected" "marketing_version must be major.minor or major.minor.patch" "$PREFLIGHT" ios-inputs "1.0.0-beta.1" "1"

# iOS secret fail-closed check
expect_fail "ios missing signing secrets" "Missing required secrets in ios-release-signing" \
  env -u APPLE_TEAM_ID -u IOS_DIST_CERT_P12_BASE64 -u IOS_DIST_CERT_PASSWORD -u IOS_PROVISIONING_PROFILE_BASE64 \
  "$PREFLIGHT" ios-secrets false
expect_pass "ios signing secrets present without TestFlight upload" \
  env -u ASC_KEY_ID -u ASC_ISSUER_ID -u ASC_KEY_P8_BASE64 \
  APPLE_TEAM_ID=T IOS_DIST_CERT_P12_BASE64=x IOS_DIST_CERT_PASSWORD=x IOS_PROVISIONING_PROFILE_BASE64=x \
  "$PREFLIGHT" ios-secrets false
expect_fail "ios TestFlight upload requires ASC secrets" "ASC_KEY_ID" \
  env -u ASC_KEY_ID -u ASC_ISSUER_ID -u ASC_KEY_P8_BASE64 \
  APPLE_TEAM_ID=T IOS_DIST_CERT_P12_BASE64=x IOS_DIST_CERT_PASSWORD=x IOS_PROVISIONING_PROFILE_BASE64=x \
  "$PREFLIGHT" ios-secrets true
expect_pass "ios TestFlight upload with all secrets" \
  env APPLE_TEAM_ID=T IOS_DIST_CERT_P12_BASE64=x IOS_DIST_CERT_PASSWORD=x IOS_PROVISIONING_PROFILE_BASE64=x \
  ASC_KEY_ID=x ASC_ISSUER_ID=x ASC_KEY_P8_BASE64=x \
  "$PREFLIGHT" ios-secrets true

# Release workflow structural checks (checkout before mobile/ run steps, target-scoped iOS profile)
if command -v ruby >/dev/null 2>&1; then
  ruby -ryaml -e '
    root = ARGV[0]
    %w[mobile-android-release.yml mobile-ios-release.yml].each do |name|
      data = YAML.safe_load(File.read(File.join(root, ".github", "workflows", name)), aliases: true)
      data.fetch("jobs").each do |job_id, job|
        default_wd = job.dig("defaults", "run", "working-directory")
        checked_out = false
        job.fetch("steps").each do |step|
          if step["uses"].to_s.start_with?("actions/checkout@")
            checked_out = true
            next
          end
          if step.key?("run")
            step_wd = step.fetch("working-directory", default_wd)
            if !checked_out && step_wd && step_wd != "${{ github.workspace }}"
              abort "#{name} (#{job_id}): step #{step["name"].inspect} runs in #{step_wd.inspect} before actions/checkout"
            end
            if step["if"] == "always()" && step_wd && step_wd != "${{ github.workspace }}"
              abort "#{name} (#{job_id}): always() step #{step["name"].inspect} must not require #{step_wd.inspect} to exist"
            end
          end
        end
      end
    end
    ios_wf = File.read(File.join(root, ".github", "workflows", "mobile-ios-release.yml"))
    if ios_wf.include?(" PROVISIONING_PROFILE_SPECIFIER=") || ios_wf.include?("\n            PROVISIONING_PROFILE_SPECIFIER=")
      abort "mobile-ios-release.yml must scope provisioning profile to the App target via SOULS_APP_PROVISIONING_PROFILE_SPECIFIER"
    end
    abort "missing SOULS_APP_PROVISIONING_PROFILE_SPECIFIER=" unless ios_wf.include?("SOULS_APP_PROVISIONING_PROFILE_SPECIFIER=")
    abort "missing Xcode 16+ UserData Provisioning Profiles path" unless ios_wf.include?("Xcode/UserData/Provisioning Profiles")
  ' "$REPO_ROOT"
else
  python3 - "$REPO_ROOT" <<'PY'
import pathlib, sys, yaml

root = pathlib.Path(sys.argv[1])
for name in ("mobile-android-release.yml", "mobile-ios-release.yml"):
    wf_path = root / ".github" / "workflows" / name
    data = yaml.safe_load(wf_path.read_text())
    for job_id, job in data["jobs"].items():
        default_wd = job.get("defaults", {}).get("run", {}).get("working-directory")
        checked_out = False
        for step in job["steps"]:
            if step.get("uses", "").startswith("actions/checkout@"):
                checked_out = True
                continue
            if "run" in step:
                step_wd = step.get("working-directory", default_wd)
                if not checked_out and step_wd and step_wd != "${{ github.workspace }}":
                    raise SystemExit(
                        f"{name} ({job_id}): step {step.get('name')!r} runs in {step_wd!r} before actions/checkout"
                    )
                if step.get("if") == "always()" and step_wd and step_wd != "${{ github.workspace }}":
                    raise SystemExit(
                        f"{name} ({job_id}): always() step {step.get('name')!r} must not require {step_wd!r} to exist"
                    )

ios_wf = (root / ".github" / "workflows" / "mobile-ios-release.yml").read_text()
if "\n            PROVISIONING_PROFILE_SPECIFIER=" in ios_wf or " PROVISIONING_PROFILE_SPECIFIER=" in ios_wf:
    raise SystemExit("mobile-ios-release.yml must scope provisioning profile to the App target via SOULS_APP_PROVISIONING_PROFILE_SPECIFIER, not global PROVISIONING_PROFILE_SPECIFIER")
if "SOULS_APP_PROVISIONING_PROFILE_SPECIFIER=" not in ios_wf:
    raise SystemExit("mobile-ios-release.yml must pass SOULS_APP_PROVISIONING_PROFILE_SPECIFIER to xcodebuild archive")
if "Xcode/UserData/Provisioning Profiles" not in ios_wf:
    raise SystemExit("mobile-ios-release.yml must install/clean up provisioning profiles in Xcode 16+ UserData directory")
PY
fi

# Offline page must navigate back to the app origin rather than reloading localhost/offline.html
OFFLINE_HTML="$REPO_ROOT/mobile/www/offline.html"
if grep -Fq "window.location.reload" "$OFFLINE_HTML"; then
  echo "FAIL: mobile/www/offline.html must not call window.location.reload()" >&2
  exit 1
fi
if grep -Fq "https://souls.house" "$OFFLINE_HTML"; then
  echo "FAIL: mobile/www/offline.html must not hard-code production https://souls.house fallback" >&2
  exit 1
fi
if ! grep -Fq 'id="retry-button" disabled' "$OFFLINE_HTML" || ! grep -Fq "__soulsSetRetryUrl" "$OFFLINE_HTML"; then
  echo "FAIL: mobile/www/offline.html must keep Try again disabled until native supplies the configured house URL" >&2
  exit 1
fi

echo "release-preflight tests passed"
