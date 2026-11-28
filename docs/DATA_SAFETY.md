# Store privacy declarations (worksheet)

Re-check this whenever a dependency or feature is added. Any SDK that sends
data off the device changes these answers.

## Google Play: Data safety
- Does the app collect or share any of the required user data types? **No**
- Is all user data encrypted in transit? **N/A** (no network traffic; the release build has no INTERNET permission)
  - Google ML Kit libraries pull in Google DataTransport, whose manifest adds INTERNET and ACCESS_NETWORK_STATE. The app manifest removes both (`tools:node="remove"`), and the Android release workflow fails if either reappears in the merged manifest. Before this fix (iterations 2–3, unreleased) the merged release manifest did contain INTERNET.
  - The ML Kit **document scanner** and the Google **code scanner** (QR/barcodes) UIs run inside Google Play services, not in the app process. Check Google's ML Kit data-disclosure page for the document scanner before answering this form; Play services' own data handling is covered by Google's policies, but confirm how Play expects it to be declared.
- Do you provide a way for users to request data deletion? **Yes**: delete documents in the app, Settings → Erase all data (destroys the encryption key, then the files), or uninstall.
- Backups are created only when the user asks, as a password-encrypted file the user saves wherever they choose; the app never uploads them.
- Notes for reviewers: camera images and documents are processed and stored only on the device, encrypted with AES-256-GCM.
  QR/barcode scanning runs on the device (Google code scanner in Play services on Android, VisionKit on iOS). Scanned codes are shown once and never stored; a link is only opened in another app when the user taps Open.
  Text recognition (OCR) runs on the device: ML Kit's bundled Latin model on Android, Apple Vision on iOS. If the user picks Chinese, Devanagari, Japanese or Korean in Settings, Google Play services downloads that ML Kit model (the app itself still has no network access); recognition then runs on the device. Recognised text is stored only in the encrypted index database.
  "Collection" under Play's definition means transmission off the device, which never happens.
- Permissions: CAMERA (scanning), USE_BIOMETRIC / USE_FINGERPRINT (app lock). No storage or media permissions; gallery import uses the system Photo Picker.

## Apple: App Privacy ("nutrition label")
- Data Used to Track You: **None**
- Data Linked to You: **None**
- Data Not Linked to You: **None**
- `PrivacyInfo.xcprivacy` required-reason APIs:
  - File timestamp, `C617.1`: `ShareService.purge` and file listing inside the app container.
  - UserDefaults, `CA92.1`: Flutter engine / plugins. Remove if an audit shows it is unused.
- On-device processing: OCR uses Apple's Vision framework (part of iOS, no network).
- Export compliance: uses standard encryption only (AES via OS libraries, plus AES-256 for user-chosen PDF passwords via pointycastle). Answer per the current App Store Connect questionnaire. This typically qualifies for the exemption; set `ITSAppUsesNonExemptEncryption` accordingly.

## Privacy policy must state
On-device processing only; no accounts; no analytics; no advertising IDs; what sharing does (the user sends a copy to a third-party app); how to delete data.
