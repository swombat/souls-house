# Mobile Store Release Guide (Google Play & App Store / TestFlight)

Release builds are triggered **manually** from `master` via `workflow_dispatch` and use dedicated `master`-locked GitHub Environments—never the debug keystore and never automatic store publishing.

## Shared identifiers & URLs

- **App name:** Souls House
- **Bundle ID / Application ID:** `house.souls.app`
- **Live origin:** `https://souls.house`
- **Privacy Policy URL:** `https://souls.house/privacy`
- **Terms URL:** `https://souls.house/terms`
- **Apple Developer Team:** Swombat Limited (`UH4844U2S3`)

## Android (Google Play — Internal Testing first)

1. **Signing environment (`android-release-signing`, locked to `master`):**
   - `ANDROID_RELEASE_KEYSTORE_BASE64` — base64 PKCS12 upload keystore (separate from `android-debug-signing`)
   - `ANDROID_RELEASE_KEYSTORE_PASSWORD`
   - `ANDROID_RELEASE_KEY_ALIAS`
   - `ANDROID_RELEASE_KEY_PASSWORD`
2. **Build the signed `.aab`:** run `.github/workflows/mobile-android-release.yml` on `master` with `version_name` (e.g. `1.0.0`) and incrementing integer `version_code`. Download the `android-release-aab-*` artifact and upload it to the **Internal testing** track in Google Play Console (Play App Signing enabled).
3. **Play Console disclosures:**
   - **Data Safety (draft inventory — not ready to submit as-is):** Complete the full Play Data Safety questionnaire before submission. The packaged WebView carries first-party account sign-in, chat messages, and user-uploaded files in addition to the three native permission-related categories: Location (approximate/precise, optional, user-initiated only when owner turns on Share location), Photos/Videos (optional, user-confirmed per photo request), and Audio (optional, user-initiated voice notes/voice mode). Data is encrypted in transit (HTTPS/WSS), with no third-party advertising or analytics SDKs.
   - **Foreground service (`location`):** Used exclusively while the owner explicitly toggles live location sharing on (`HouseLocationService`), with a persistent notification and one-tap **Stop sharing** action.
   - **Permissions:** `CAMERA`, `RECORD_AUDIO`, `ACCESS_COARSE_LOCATION`, `ACCESS_FINE_LOCATION`, `FOREGROUND_SERVICE_LOCATION`, `POST_NOTIFICATIONS`. No Bluetooth permissions are requested in v1.

## iOS (TestFlight internal first, then App Store)

1. **Signing environment (`ios-release-signing`, locked to `master`):**
   - `APPLE_TEAM_ID` (`UH4844U2S3`)
   - `IOS_DIST_CERT_P12_BASE64` — base64 `.p12` (Apple Distribution cert + private key)
   - `IOS_DIST_CERT_PASSWORD`
   - `IOS_PROVISIONING_PROFILE_BASE64` — App Store `.mobileprovision` for `house.souls.app`
   - `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64` — App Store Connect API key for TestFlight upload. Keep the higher-privilege App Manager provisioning key out of this upload environment if the existing Developer-role key (`8JUSXLM6LC`) can upload builds.
2. **Build & export `.ipa`:** run `.github/workflows/mobile-ios-release.yml` on `master` with `marketing_version` and incrementing `build_number`. Leave `upload_to_testflight: false` first to verify signed export; set `upload_to_testflight: true` once the `house.souls.app` app record exists in App Store Connect.
3. **App Store Connect review notes:**
   - `ITSAppUsesNonExemptEncryption` is set to `false` in `Info.plist` assuming standard HTTPS/OS crypto only — confirm the export-compliance declaration before any TestFlight or App Store upload.
   - Provide a demo account login in App Review Information so Apple reviewers can sign in and test chat, voice recording, photo confirmation, and location sharing.
