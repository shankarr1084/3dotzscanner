# Next steps (manual)

## Environment
- [x] Install Flutter (stable). Run `flutter create` as described in `docs/NATIVE_SNIPPETS.md`, then apply the snippets.
- [x] `flutter pub upgrade --major-versions`. The versions in `pubspec.yaml` are unverified. **Commit `pubspec.lock`**: CI uses `--enforce-lockfile` and fails without it.
- [x] `dart format lib test && flutter analyze && flutter test`: all pass (60 tests as of iteration 2).
- [ ] Choose the final bundle ID / application ID (placeholder: `com.threedotz.scanner`).

## Iteration 2 follow-ups
- [ ] Test on real devices: scanning (ML Kit / VisionKit), the page editor, app lock with Face ID / fingerprint / passcode, sharing a page.
- [ ] Check that the B&W and magic colour filters look good on real scans; the editor processes full-resolution pages in Dart, so check save time on a low-end Android phone.
- [ ] SQLCipher (via `package:sqlite3` hooks, `source: sqlcipher`) links OpenSSL on Android: add the SQLCipher and OpenSSL licences to the app's licence notices, and confirm `libsqlcipher`/OpenSSL are 16 KB-aligned in the Play bundle explorer.
- [ ] Decide whether the app lock should default to on (current) and which timeout (current: 30 s).

## Iteration 3 follow-ups
- [ ] Test PDF sharing on devices: open exported PDFs (plain, watermarked, password-protected) in Files/Preview, Google Drive, Acrobat, and a bank/email upload form.
- [ ] Export compliance: the app now offers AES-256 PDF encryption to users, in addition to at-rest encryption. Re-check the App Store export-compliance answer (and `ITSAppUsesNonExemptEncryption`) and the Play Store declaration with this in mind.
- [ ] Large documents: PDFs are built in memory; check a 50-page scan on a low-end Android phone.

## Backup & erase follow-ups
- [ ] Test on devices: back up on one phone, restore on another (iOS ↔ Android too); save the file to Files / Drive / a computer and back.
- [ ] Time Argon2id (19 MiB, 2 passes, pure Dart) on a low-end Android phone; if it takes more than ~15 s, consider fewer passes with more memory.
- [ ] Test "Erase all data" on devices, including killing the app mid-erase (it must finish at next launch).
- [ ] Optional: register the `.3dzbak` file type so tapping a backup in Files opens the app.

## Annotate & sign follow-ups
- [ ] Try signing on real phones (finger and stylus); check signature size/thickness looks right when printed.
- [ ] Legal note for the store listing/help: this is a drawn signature image, not a certified digital signature (no PKI / PAdES).

## Iteration 4 follow-ups
- [ ] Test OCR quality on real scans (receipts, IDs, printed letters) on both platforms; check how long a 20-page document takes to index on a low-end Android phone.
- [ ] Data Safety: read Google's ML Kit data-disclosure page (document scanner runs in Play services) and settle the Play form wording; see `docs/DATA_SAFETY.md`.
- [ ] Add the ML Kit licence notices to the app's licences page.

## Iteration 5 follow-ups
- [ ] Test on devices: edit a saved page (rotate, crop, redact) and check the redacted text no longer appears in search once OCR re-runs; share all pages as images (WhatsApp, Mail, Files); share text as .txt.
- [ ] Print an ID-card-layout PDF at 100 % scale and measure the cards (should be 85.6 × 54 mm).
- [ ] Recycle bin: delete → Undo; restore; check entries older than 30 days disappear after a restart.
- [ ] The database is now schema v4: install the previous build, add documents, upgrade, and check everything opens.

## Iteration 6 follow-ups (import & print)
- [ ] Import on devices: a multi-page bank-statement PDF, a scanned PDF, a password-protected PDF (Android 15+ and iOS; Android 14 should show the explanation), a rotated-page PDF, JPEG/PNG photos and an iPhone HEIC photo. Check the pages look sharp, are upright, and get OCR'd.
- [ ] Time a 100-page PDF import on a low-end Android phone; lower `ImportService.pdfMaxSide` if it is too slow or the files too large.
- [ ] Print to a real printer (AirPrint, Mopria / manufacturer plugin) and to "Save as PDF"; cancel from the dialog and check the app returns without locking.
- [ ] iPad: check the print popover is anchored to the Print button.

## Iteration 7 follow-ups (QR & compress)
- [ ] QR on devices: a URL, a Wi-Fi code, a vCard and an EAN barcode on Android (first use right after install: is the Play services module ready?) and iOS 16+; check an iOS 15 / pre-A12 device shows the "needs iOS 16" message.
- [ ] Check `play-services-code-scanner` doesn't bring back INTERNET in the merged release manifest (the release workflow check should catch it).
- [ ] Compress a 20-page scan on a low-end Android phone: time it, and check text and annotations still line up in the viewer and in an exported PDF.

## Iteration 8 follow-ups
- [ ] Share into the app on devices: a PDF from Mail/WhatsApp/Files, several photos from Photos/Gallery, "Open with" from a file manager; with the app closed, in the background, and locked. Check nothing is visible before unlocking and the iOS `Documents/Inbox` is empty afterwards.
- [ ] Try "No shadow" on real scans with hand shadows, curled pages and coloured stamps/photos; compare with Magic colour. Time it on a low-end Android phone.
- [ ] Export a Tamil (typed note/watermark) PDF and check it looks right in Acrobat, Chrome and Files/Preview; search a recognised Arabic/Chinese page in Acrobat and Chrome too (only PDFKit was checked).
- [ ] Decide on Tamil OCR (Tesseract), see ROADMAP iteration 8.

## Iteration 9 follow-ups
- [ ] Android: choose Hindi (Devanagari), Chinese, Japanese, Korean in Settings on a device; check the Play services download, that pending pages are read afterwards, and that Latin text on the same page is still recognised.
- [ ] iOS: set the phone to French/Chinese/Arabic and check Automatic picks it up, also on iOS 15.
- [ ] Long image: share a 30-page document to WhatsApp/Telegram on a low-end phone (time, memory, readability).
- [ ] Print with page numbers on Legal/A5 paper.

## Apple
- [ ] Apple Developer Program enrolment; register the App ID.
- [ ] Distribution certificate (.p12) and App Store provisioning profile.
- [ ] App Store Connect: create the app record; create an API key (.p8, key ID, issuer ID).
- [ ] App Privacy answers and export compliance (see `docs/DATA_SAFETY.md`); camera usage string.
- [x] Create the `iosAppStore` Xcode scheme and build configurations (`docs/NATIVE_SNIPPETS.md` → iOS → Flavor). Done; the plain `Runner` scheme is kept for `flutter run` without a flavor.
- [ ] iOS builds use Swift Package Manager, not CocoaPods (CocoaPods would not install on the Intel dev Mac). Keep it that way when adding plugins, or set up CocoaPods first.

## Google
- [ ] Play Console account; create the app; enrol in Play App Signing.
- [ ] Upload keystore: `keytool -genkey -v -keystore upload.jks -keyalg RSA -keysize 4096 -validity 10000 -alias upload`. Back it up offline.
- [ ] Service account with release permission for the Play Developer API.
- [ ] Data Safety form (see `docs/DATA_SAFETY.md`).
- [ ] Verify that all native libraries are 16 KB-page aligned (Play Console → App bundle explorer).

## GitHub
- [ ] Environments `android-production` and `ios-production` with required reviewers.
- [ ] Secrets:
  - Android: `ANDROID_KEYSTORE_B64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`, `PLAY_SERVICE_ACCOUNT_JSON`
  - iOS: `IOS_CERT_P12_B64`, `IOS_CERT_PASSWORD`, `IOS_PROFILE_B64`, `CI_KEYCHAIN_PASSWORD`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`
- [ ] Repository **variables** (not secrets), used to fill `ios/ExportOptions.plist`: `IOS_TEAM_ID`, `IOS_BUNDLE_ID`, `IOS_PROFILE_NAME`.
- [ ] Secrets are scoped to the `*-production` environments. The shared `verify` gate deliberately gets none.
- [ ] Branch protection on `main`: require the CI workflow; protect `ios-v*` and `android-v*` tags.
- [ ] Pin third-party actions to commit SHAs (Dependabot will keep them updated).

## Legal / product
- [ ] Publish a privacy policy URL (required by both stores).
- [x] Decide the key-loss UX: data is device-bound. Encrypted backup (Settings → Create encrypted backup) and an explicit warning in Settings are in place; the key-unavailable screen explains recovery from a backup.
- [ ] Penetration test before launch (MASVS L2 for storage and crypto).
