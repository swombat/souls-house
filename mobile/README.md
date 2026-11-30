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

GitHub Actions (`.github/workflows/mobile-android.yml`) builds an ephemerally signed debug APK on PRs (`android-debug-apk`) and a durably signed debug APK on `master` (`android-debug-apk-signed`).

To let `master` CI debug APKs update in place on test phones without uninstalling (which otherwise wipes the app's installation secret and enrols a duplicate phone card):

1. In GitHub repository settings → **Environments**, create an environment named `android-debug-signing` and restrict **Deployment branches and tags** to **Protected branches only** (or selected branch `master`).
2. Add `ANDROID_DEBUG_KEYSTORE_BASE64` as an **environment secret** on `android-debug-signing` (**not** a repository secret, so PR workflows can never read it even if a PR edits workflow YAML), containing a base64-encoded standard Android debug keystore (`storepass`/`keypass` `android`, alias `androiddebugkey`).

Note that transitioning from an older ephemerally signed APK still requires one last uninstall; every `master` build after that updates in place:

```bash
keytool -genkeypair -v -keystore debug.keystore -storetype PKCS12 \
  -storepass android -alias androiddebugkey -keypass android \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -dname "CN=Android Debug,O=Android,C=US"
base64 -w 0 debug.keystore   # on macOS: base64 -i debug.keystore | tr -d '\n'
```

On `master`, `android-debug-apk-master` passes the decoded keystore explicitly to Gradle via `ANDROID_DEBUG_KEYSTORE_PATH` and verifies the built APK's SHA-256 signing certificate matches it before uploading `android-debug-apk-signed` — failing closed if the secret is missing or the cert does not match. PR builds (`android-debug-apk`) and local builds do not read the environment secret and continue to use Gradle's ephemeral `~/.android/debug.keystore`.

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
