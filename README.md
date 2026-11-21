# 3dotz Scanner

A secure document scanner for iOS and Android that does everything on the device, built with Flutter. Every page and PDF is encrypted with AES-256-GCM before it touches disk. There is no network access, no analytics and no accounts.

- Architecture and security model: [`docs/ADR-0001-framework-and-security.md`](docs/ADR-0001-framework-and-security.md)
- Native project setup (flavors, manifest, FLAG_SECURE, iOS cover): [`docs/NATIVE_SNIPPETS.md`](docs/NATIVE_SNIPPETS.md)
- Manual setup checklist: [`docs/NEXT_STEPS.md`](docs/NEXT_STEPS.md)
- Store privacy answers: [`docs/DATA_SAFETY.md`](docs/DATA_SAFETY.md)
- Planned iterations: [`docs/ROADMAP.md`](docs/ROADMAP.md)

## Project structure

```
lib/
├── main.dart                      # dev entrypoint (picks flavor by platform)
├── main_ios_appstore.dart         # release entrypoint, flavor iosAppStore
├── main_android_playstore.dart    # release entrypoint, flavor androidPlayStore
├── bootstrap.dart                 # composition root: keys, repo, share, lifecycle
├── app.dart                       # MaterialApp (UI arrives in iteration 2)
├── core/
│   ├── config/flavor.dart         # Flavor enum + AppConfig
│   ├── logging/safe_logger.dart   # the only logger; logs nothing in release builds
│   └── security/
│       ├── encryption_service.dart        # interface + DecryptionException
│       ├── aes_gcm_encryption_service.dart# chunked AES-256-GCM envelope encryption
│       ├── secure_file_format.dart        # "3DZS" on-disk header
│       ├── key_wrapper.dart               # DEK wrapping (software now, hardware later)
│       ├── key_store.dart                 # KEK interface + KeyUnavailableException
│       ├── secure_key_store.dart          # Keychain / AndroidKeyStore-backed KEK
│       ├── secure_window.dart             # FLAG_SECURE / iOS cover channel
│       └── lifecycle_guard.dart           # drop keys on background, purge on resume
├── data/
│   ├── document_repository.dart   # encrypted blob I/O (<id>.3dz)
│   └── db/                        # iteration 2: drift + SQLCipher index
└── features/
    ├── scan/scan_flow.dart        # Camera -> Edit -> Save encrypted
    ├── share/share_service.dart   # Decrypt -> share sheet -> cleanup
    ├── documents/                 # iteration 2: list/detail UI
    ├── pdf/                       # iteration 3: PDF engine
    └── ocr/                       # iteration 4: on-device OCR
test/                              # mirrors lib/; helpers/memory_key_store.dart
ios/Runner/PrivacyInfo.xcprivacy   # Apple privacy manifest
ios/ExportOptions.plist            # template; CI fills team/profile
.github/workflows/
├── _verify.yml                    # shared gate: format, analyze, test, OSV, gitleaks
├── ci.yml                         # PRs + main
├── ios-release.yml                # tag ios-v*.*.*     -> TestFlight
└── android-release.yml            # tag android-v*.*.* -> Play internal track
```

## Flavors

| Flavor | Entrypoint | Release trigger |
|---|---|---|
| `iosAppStore` | `lib/main_ios_appstore.dart` | push tag `ios-v1.2.3` |
| `androidPlayStore` | `lib/main_android_playstore.dart` | push tag `android-v1.2.3` |

```
flutter run --flavor androidPlayStore -t lib/main_android_playstore.dart
flutter run --flavor iosAppStore      -t lib/main_ios_appstore.dart
```

## Local checks (the same ones CI runs)

```
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos
flutter test
```
