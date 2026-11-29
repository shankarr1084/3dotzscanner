# 3dotz Scanner

A secure document scanner for iOS and Android that does everything on the device, built with Flutter. Every page and PDF is encrypted with AES-256-GCM before it touches disk. There is no network access, no analytics and no accounts.

- **User guide** (installing the test APK/IPA, every feature): [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md); demo video script: [`docs/DEMO_VIDEO_SCRIPT.md`](docs/DEMO_VIDEO_SCRIPT.md)
- Building and releasing: [`docs/RELEASE.md`](docs/RELEASE.md)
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
├── bootstrap.dart                 # composition root: keys, DB, services -> ProviderScope
├── app.dart                       # MaterialApp.router, dynamic colour, lock overlay
├── app/
│   ├── providers.dart             # Riverpod providers (services overridden in bootstrap)
│   └── router.dart                # go_router routes
├── core/
│   ├── config/flavor.dart         # Flavor enum + AppConfig
│   ├── imaging/image_ops.dart     # rotate/crop/filters/thumbnails in isolates; strips EXIF
│   ├── logging/safe_logger.dart   # the only logger; logs nothing in release builds
│   ├── security/
│   │   ├── encryption_service.dart        # interface + DecryptionException
│   │   ├── aes_gcm_encryption_service.dart# chunked AES-256-GCM envelope encryption
│   │   ├── secure_file_format.dart        # "3DZS" on-disk header
│   │   ├── key_wrapper.dart               # DEK wrapping (software now, hardware later)
│   │   ├── key_store.dart                 # KEK interface + KeyUnavailableException
│   │   ├── secure_key_store.dart          # Keychain / AndroidKeyStore-backed KEK
│   │   ├── db_key.dart                    # HKDF: KEK -> SQLCipher key
│   │   ├── secure_window.dart             # FLAG_SECURE / iOS cover channel
│   │   └── lifecycle_guard.dart           # drop keys on background, purge on resume
│   ├── files/file_picker.dart     # native single-file picker (no storage permission)
│   ├── ui/                        # EncryptedImage, formatting helpers
│   └── util/ids.dart              # random 128-bit ids
├── data/
│   ├── document_repository.dart   # encrypted blob I/O (<id>.3dz)
│   ├── document_store.dart        # documents = blobs + index; thumbnails; orphan sweep
│   ├── settings_repository.dart   # preferences in the encrypted DB
│   └── db/                        # drift schema (+ generated .g.dart) and SQLCipher open
└── features/
    ├── scan/                      # ScanFlow, cunning_document_scanner adapter, scan actions
    ├── editor/                    # page editor: crop, rotate, filters, brightness/contrast, redaction
    ├── annotate/                  # annotate & sign: editor, painter, signature pad
    ├── documents/                 # list (sort, tag filter, multi-select), detail, reorder, page viewer, recycle bin, compress
    ├── lock/                      # app lock (local_auth) + lock screen
    ├── settings/                  # settings screen
    ├── share/share_service.dart   # Decrypt -> share sheet -> cleanup
    ├── backup/                    # .3dzbak format (Argon2id + AES-256-GCM), export/restore
    ├── wipe/                      # Erase all data (crypto-shredding, crash-safe)
    ├── pdf/                       # PDF builder, export sheet, AES-256, annotation flattening
    ├── import/                    # import PDFs/images from Files (OS PDF renderer via method channel)
    ├── print/                     # system print dialog for an in-memory PDF
    ├── qr/                        # QR/barcode scanning (native scanners), content parser, result sheet
    └── ocr/                       # OCR engine (native channel), background indexer, text sheet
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
dart run build_runner build --delete-conflicting-outputs   # only after changing the drift schema
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos
flutter test
```
