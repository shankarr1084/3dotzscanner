# Store privacy declarations (worksheet)

Re-check this whenever a dependency or feature is added. Any SDK that sends
data off the device changes these answers.

## Google Play: Data safety
- Does the app collect or share any of the required user data types? **No**
- Is all user data encrypted in transit? **N/A** (no network traffic; the release build has no INTERNET permission)
- Do you provide a way for users to request data deletion? **Yes**: in-app delete or wipe, and uninstall removes everything.
- Notes for reviewers: camera images and documents are processed and stored only on the device, encrypted with AES-256-GCM.
  "Collection" under Play's definition means transmission off the device, which never happens.
- Permissions: CAMERA (scanning). No storage or media permissions; gallery import uses the system Photo Picker.

## Apple: App Privacy ("nutrition label")
- Data Used to Track You: **None**
- Data Linked to You: **None**
- Data Not Linked to You: **None**
- `PrivacyInfo.xcprivacy` required-reason APIs:
  - File timestamp, `C617.1`: `ShareService.purge` and file listing inside the app container.
  - UserDefaults, `CA92.1`: Flutter engine / plugins. Remove if an audit shows it is unused.
- Export compliance: uses standard encryption only (AES via OS libraries). Answer per the current App Store Connect questionnaire. This typically qualifies for the exemption; set `ITSAppUsesNonExemptEncryption` accordingly.

## Privacy policy must state
On-device processing only; no accounts; no analytics; no advertising IDs; what sharing does (the user sends a copy to a third-party app); how to delete data.
