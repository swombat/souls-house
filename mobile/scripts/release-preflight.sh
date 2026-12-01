#!/usr/bin/env bash
set -euo pipefail

cmd="${1:-}"
shift || true

case "$cmd" in
  android-inputs)
    version_name="${1:-}"
    version_code="${2:-}"
    if [[ ! "$version_code" =~ ^[1-9][0-9]*$ ]]; then
      echo "::error::version_code must be a positive integer (got: $version_code)" >&2
      exit 1
    fi
    if [[ ! "$version_name" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?([+-][0-9A-Za-z.-]+)?$ ]]; then
      echo "::error::version_name must look like semver (got: $version_name)" >&2
      exit 1
    fi
    ;;

  android-secrets)
    missing=()
    [ -n "${ANDROID_RELEASE_KEYSTORE_BASE64:-}" ] || missing+=(ANDROID_RELEASE_KEYSTORE_BASE64)
    [ -n "${ANDROID_RELEASE_KEYSTORE_PASSWORD:-}" ] || missing+=(ANDROID_RELEASE_KEYSTORE_PASSWORD)
    [ -n "${ANDROID_RELEASE_KEY_ALIAS:-}" ] || missing+=(ANDROID_RELEASE_KEY_ALIAS)
    [ -n "${ANDROID_RELEASE_KEY_PASSWORD:-}" ] || missing+=(ANDROID_RELEASE_KEY_PASSWORD)
    if [ "${#missing[@]}" -gt 0 ]; then
      echo "::error::Missing required secrets in android-release-signing environment: ${missing[*]}. Refusing to build an unsigned or debug-signed release AAB." >&2
      exit 1
    fi
    ;;

  ios-inputs)
    marketing_version="${1:-}"
    build_number="${2:-}"
    if [[ ! "$build_number" =~ ^[1-9][0-9]*$ ]]; then
      echo "::error::build_number must be a positive integer (got: $build_number)" >&2
      exit 1
    fi
    if [[ ! "$marketing_version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
      echo "::error::marketing_version must be major.minor or major.minor.patch (got: $marketing_version)" >&2
      exit 1
    fi
    ;;

  ios-secrets)
    upload_to_testflight="${1:-false}"
    missing=()
    [ -n "${APPLE_TEAM_ID:-}" ] || missing+=(APPLE_TEAM_ID)
    [ -n "${IOS_DIST_CERT_P12_BASE64:-}" ] || missing+=(IOS_DIST_CERT_P12_BASE64)
    [ -n "${IOS_DIST_CERT_PASSWORD:-}" ] || missing+=(IOS_DIST_CERT_PASSWORD)
    [ -n "${IOS_PROVISIONING_PROFILE_BASE64:-}" ] || missing+=(IOS_PROVISIONING_PROFILE_BASE64)
    if [ "$upload_to_testflight" = "true" ]; then
      [ -n "${ASC_KEY_ID:-}" ] || missing+=(ASC_KEY_ID)
      [ -n "${ASC_ISSUER_ID:-}" ] || missing+=(ASC_ISSUER_ID)
      [ -n "${ASC_KEY_P8_BASE64:-}" ] || missing+=(ASC_KEY_P8_BASE64)
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
      echo "::error::Missing required secrets in ios-release-signing environment: ${missing[*]}. Refusing to skip signing." >&2
      exit 1
    fi
    ;;

  *)
    echo "Usage: $0 {android-inputs <name> <code>|android-secrets|ios-inputs <marketing_version> <build_number>|ios-secrets <upload_to_testflight>}" >&2
    exit 2
    ;;
esac
