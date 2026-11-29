# Mobile App (Capacitor iOS & Android Shell)

A thin Capacitor wrapper around the live house site that registers the phone as a `phone` `CompanionDevice` without a pairing code and owns foreground photo requests in native code.

## Security boundaries

- **Installation secret & device credential never touch WebView JS.** Native code generates a random `shpi_*` installation secret stored in iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) or Android Keystore (`EncryptedSharedPreferences`, `android:allowBackup="false"`). The signed-in web page only ever sees its SHA-256 digest, opens a short-lived single-use enrolment grant, and hands the grant back to native code to redeem.
- **Origin lock.** `server.allowNavigation` allows only the configured app host (excluding hosted Stone origins and external links), and `HousePhonePlugin` verifies the WebView's active host on every JS call.
- **No general camera/filesystem plugins.** Confirmation, OS camera permission, capture, preview, and **Send to \<conversation\>** upload are owned strictly by native code (`HousePhonePlugin.java` / `HousePhonePlugin.swift`). Temporary captured photos live in app-private cache and are deleted immediately after upload or cancel.
- **No signing secrets in git.** `.keystore`, `.jks`, `.p12`, `.p8`, `.mobileprovision`, `keystore.properties`, `local.properties`, `google-services.json`, and `GoogleService-Info.plist` are all gitignored.

## Configuration

Override defaults via environment variables before running `npm run sync`:

- `MOBILE_APP_URL` (default: `https://souls.house`)
- `MOBILE_APP_ID` (default: `house.souls.app`)
- `MOBILE_APP_NAME` (default: `Souls House`)

## Android (CI & local)

GitHub Actions (`.github/workflows/mobile-android.yml`) builds a debug APK on every change to `mobile/` and uploads it as the `android-debug-apk` workflow artifact.

Locally (requires Node 22+, JDK 17+, Android SDK):

```bash
cd mobile
npm ci
npm run sync:android
cd android && ./gradlew assembleDebug
# Output: android/app/build/outputs/apk/debug/app-debug.apk
```

## iOS (TestFlight internal on macOS / Xcode)

iOS builds require Xcode on macOS plus three account-specific items kept outside git:

1. **Bundle ID** (`MOBILE_APP_ID`, e.g. `house.souls.app` or your Apple Developer team's identifier).
2. **Apple Developer Team & Signing** configured in Xcode (`Signing & Capabilities`).
3. **APNs key** (only needed for the follow-up push notification slice; not required for the foreground photo round trip).

```bash
cd mobile
npm ci
npm run sync:ios
npx cap open ios
```

Then archive and upload to TestFlight internal from Xcode.
