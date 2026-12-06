# Building the app

## Testing on your own phones (no store accounts needed)

**Android APK.** Signed with the built-in debug key; installs on any phone:
```
flutter build apk --release --split-per-abi --flavor androidPlayStore -t lib/main_android_playstore.dart
```
Use `build/app/outputs/flutter-apk/app-arm64-v8a-androidplaystore-release.apk` (every phone from the last ~8 years). Copy it to the phone (USB, Google Drive, email to yourself), open it, and allow "Install unknown apps" for the app you opened it from. Or with a USB cable and USB debugging on: `adb install -r <apk>`.
A Play Store build later is signed with a different key, so uninstall this test version first (that deletes its documents; make an encrypted backup if you need them).

**Screenshots are allowed in these test builds**, so testers can take screenshots and record demo videos. Store builds (below) add `--dart-define=BLOCK_SCREENSHOTS=true`, which blocks screenshots and screen recording on Android and covers the app while the iPhone screen is recorded or mirrored. Add the same flag to a test build to check that protection.

**iPhone (free Apple ID).** The `Runner` scheme builds the development app `com.threedotz.scanner.dev`, signed with the team in the git-ignored `ios/Flutter/LocalSigning.xcconfig` (`DEVELOPMENT_TEAM[config=Release] = <your team ID>` and the same for Debug/Profile; Xcode → Settings → Accounts shows it). The separate ID keeps the store ID `com.threedotz.scanner` free for a paid account later.
```
flutter build ios --release
xcrun devicectl list devices                     # find the iPhone's identifier
xcrun devicectl device install app --device <id> build/ios/iphoneos/Runner.app
```
(Or open `ios/Runner.xcworkspace`, pick the **Runner** scheme and your iPhone, then Product → Run.)
First time only, on the iPhone: Settings → General → VPN & Device Management → your Apple ID → **Trust**. Developer Mode must be on (Settings → Privacy & Security).
With a free Apple ID the app stops opening after **7 days**; run the two commands again to renew it (documents stay). A signed `.ipa` for other iPhones can't be exported with a free account.

**Unsigned `.ipa` for other people (Sideloadly).** Testers sign it with their own Apple ID (see `docs/USER_GUIDE.md`, iPhone way B):
```
flutter build ios --release --no-codesign
rm -rf build/ios/sideload && mkdir -p build/ios/sideload/Payload
cp -R build/ios/iphoneos/Runner.app build/ios/sideload/Payload/
(cd build/ios/sideload && zip -qry 3dotz-Scanner-1.0.0-unsigned.ipa Payload)
```
Afterwards, `flutter build ios --release` (signed) again before installing on your own phone with `devicectl`.

---

# Store files (Android `.aab`, iOS `.ipa`)

Two kinds of files go to the stores:

| Store | File | Signed with |
|---|---|---|
| Google Play | `app-androidPlayStore-release.aab` (Android App Bundle) | your **upload key** (a keystore file you create once) |
| Apple App Store | `3dotz Scanner.ipa` | your **Apple distribution certificate** + App Store provisioning profile |

Both need accounts and keys that only you can create. Everything else is already in the project.
Run the commands from the project folder: `cd ~/IdeaProjects/3dotzscanner`.

---

## 0. Before the first release (once)

1. **Final app ID.** It is `com.threedotz.scanner` on both platforms. It can never change after the first upload, so confirm it now. To change it: `applicationId` in `android/app/build.gradle.kts` (and `namespace` plus the Kotlin package folder), and `PRODUCT_BUNDLE_IDENTIFIER` in Xcode.
2. **Version.** `pubspec.yaml` → `version: 1.0.0+1`. The part before `+` is what users see (Android `versionName`, iOS version); the number after `+` must go up with every upload (Android `versionCode`, iOS build number), even for a rejected or test build. Next upload: `1.0.0+2`, or e.g. `1.0.1+2` for a bug-fix release.
3. **App icon.** A simple placeholder (document in a scanner viewfinder, app blue) is in place for every size: Android legacy + adaptive + themed icon, all iOS sizes (no alpha, as Apple requires), and `docs/store/play-icon-512.png` for the Play listing. It is drawn by `tool/generate_icons.dart`; change colours there and run `dart run tool/generate_icons.dart`. To use a designer's icon instead, replace the PNGs (iOS: no transparency) and delete the script.
4. **Privacy policy URL.** Both stores require one. A draft is in `docs/PRIVACY_POLICY.md`; review it, add your contact email, and publish it (e.g. GitHub Pages or your website).
5. **Run the checks** (same as CI):
   ```
   flutter pub get
   dart format --output=none --set-exit-if-changed lib test
   flutter analyze --fatal-infos
   flutter test
   ```

---

## 1. Android: signed App Bundle (`.aab`)

### 1a. Create the upload key (once)

In Terminal (not inside an IDE build), keep it **outside** the project folder:
```
mkdir -p ~/keys
keytool -genkey -v -keystore ~/keys/3dotz-upload.jks \
  -keyalg RSA -keysize 4096 -validity 10000 -alias upload
```
It asks for a password and your name/organisation. Then **back up `3dotz-upload.jks` and its password** somewhere safe and offline (password manager + an encrypted USB stick). With Play App Signing (step 1c), a lost upload key can be reset through Play support, but it takes days.

Never commit the `.jks` file or the password. `.gitignore` already ignores `*.jks`, `*.keystore`, `*.p12`, `*.p8` and `*.mobileprovision` as a safety net, but keep them outside the project anyway.

### 1b. Build

`android/app/build.gradle.kts` reads the key from environment variables (the same ones CI uses):
```
export ANDROID_KEYSTORE_PATH=~/keys/3dotz-upload.jks
export ANDROID_KEY_ALIAS=upload
read -s ANDROID_KEYSTORE_PASSWORD; export ANDROID_KEYSTORE_PASSWORD
export ANDROID_KEY_PASSWORD="$ANDROID_KEYSTORE_PASSWORD"   # same unless you chose a different key password

flutter build appbundle --release --flavor androidPlayStore -t lib/main_android_playstore.dart --dart-define=BLOCK_SCREENSHOTS=true
```
(`read -s` asks for the password without showing it or saving it in your shell history.)

Output: `build/app/outputs/bundle/androidPlayStoreRelease/app-androidPlayStore-release.aab`

Without these variables the build still works but is signed with the **debug key**, which Play rejects. Check which key signed it:
```
keytool -printcert -jarfile build/app/outputs/bundle/androidPlayStoreRelease/app-androidPlayStore-release.aab | grep Owner
```
It must show your name, not `CN=Android Debug`.

Keep `build/app/outputs/mapping/androidPlayStoreRelease/mapping.txt` from every build you hand out (e.g. next to the APK as `mapping-1.0.0+1.txt`). Android crash lines in error reports are shortened by R8; this file turns them back into readable class names. (Dart errors and iOS reports are readable as they are.) Play Console accepts the same file for its crash reports.

Check that the release has no network permission (the app's promise):
```
grep -c INTERNET build/app/intermediates/merged_manifests/androidPlayStoreRelease/processAndroidPlayStoreReleaseManifest/AndroidManifest.xml
```
must print `0`.

### 1c. Upload to Google Play

1. Google Play Console (one-time US$25 developer fee) → **Create app**.
2. Accept **Play App Signing** (Google keeps the final signing key; your file is only the upload key).
3. **Testing → Internal testing → Create release** → upload the `.aab`. Test on your own phones first.
4. Fill in before you can publish:
   - App content: privacy policy URL, **Data safety** (answers in `docs/DATA_SAFETY.md`), content rating questionnaire, target audience, ads (none).
   - Store listing: name, short and full description, 512 × 512 icon, 1024 × 500 feature graphic, at least 2 phone screenshots.
   - New personal developer accounts must run a closed test (currently at least 12 testers for 14 days) before production access.
5. After upload, Play Console → **App bundle explorer**: confirm every native library is 16 KB-page aligned.

---

## 2. iOS: App Store build (`.ipa`)

You need: a Mac with Xcode (done), and an **Apple Developer Program** membership (US$99/year).

### 2a. Set up signing (once)

1. Enrol at developer.apple.com, then in Xcode → *Settings → Accounts* sign in with that Apple ID.
2. Open `ios/Runner.xcworkspace` in Xcode → select **Runner** target → **Signing & Capabilities**:
   - tick *Automatically manage signing*, choose your **Team**,
   - check the bundle ID is `com.threedotz.scanner` (or your final one).
   Xcode then creates the certificate, App ID and profiles itself.
3. App Store Connect (appstoreconnect.apple.com) → **My Apps → +** → New App, same bundle ID.

### 2b. Build

```
flutter build ipa --release --flavor iosAppStore -t lib/main_ios_appstore.dart --dart-define=BLOCK_SCREENSHOTS=true
```
Output: `build/ios/ipa/*.ipa` (and an Xcode archive in `build/ios/archive/`).

Note: `ios/ExportOptions.plist` in the repo is the **CI template** (manual signing, placeholders). Don't pass it for local builds with automatic signing; it is filled in by the `ios-release` workflow.

### 2c. Upload

Either:
- open `build/ios/archive/Runner.xcarchive` in Xcode (**Window → Organizer**) → *Distribute App → App Store Connect*, or
- drag the `.ipa` into Apple's **Transporter** app (free on the Mac App Store).

Then in App Store Connect:
- **TestFlight**: install on your iPhone and test.
- **Export compliance**: the app uses encryption (AES for stored data, AES-256 for password-protected PDFs). Answer the questionnaire; see `docs/DATA_SAFETY.md`. Once you know the answer, you can add `ITSAppUsesNonExemptEncryption` to `Info.plist` so you aren't asked on every upload.
- **App Privacy**: "Data not collected" (see `docs/DATA_SAFETY.md`).
- Listing: description, privacy policy URL, screenshots (6.9" and 6.5" iPhone; iPad screenshots too if you keep iPad support), age rating.

---

## 3. Later: automatic releases from GitHub

`.github/workflows/android-release.yml` and `ios-release.yml` already build and upload when you push a tag (`android-v1.0.0`, `ios-v1.0.0`), once the secrets listed in `docs/NEXT_STEPS.md` → *GitHub* are set. Local builds as above are the simplest way to do the first release.
