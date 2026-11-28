# ADR-0001: Flutter, and an envelope-encryption security model

Status: accepted (2026-11-16, revised after first review)

## Decision
Build with **Flutter (Dart)**, one codebase for iOS and Android.

## Why Flutter
- One UI and logic codebase with a single rendering engine, which is what "single repo" needs.
- Mature document stack: `pdf` (create/merge/watermark), `pdfrx` (PDFium render), `image`, ML Kit plugins.
- FFI for hot paths (OpenCV) and Pigeon for type-safe native calls (window security, hardware keys).
- Secure storage plugins wrap Keychain and Keystore directly; a small dependency tree is easier to audit.
- Rejected:
  - React Native: weaker PDF ecosystem and a larger JS supply chain to audit.
  - Kotlin Multiplatform: best native access, but the UI is either two codebases or Compose Multiplatform on iOS, which is less mature for this use.

## Security model (OWASP MASVS v2)
| Control | Decision | Where |
|---|---|---|
| STORAGE / CRYPTO: at rest | AES-256-GCM in 64 KiB chunks; a random DEK per file. AAD = header + chunk index + final flag, which blocks reordering and truncation. | `aes_gcm_encryption_service.dart`, `secure_file_format.dart` |
| CRYPTO: keys | DEK wrapped by a device KEK behind `KeyWrapper`. v1 uses `SoftwareKeyWrapper`: the KEK sits in Keychain (`first_unlock_this_device`) / AndroidKeyStore-backed storage. No hardcoded keys, no logging. | `key_wrapper.dart`, `secure_key_store.dart` |
| CRYPTO: key safety | Concurrent first calls share one key creation. A key that is unreadable or missing while documents exist raises `KeyUnavailableException` and is **never** silently regenerated. | `secure_key_store.dart` |
| CRYPTO: performance | `cryptography_flutter` uses CryptoKit on iOS and javax.crypto on Android, with pure Dart as the fallback. The plugin registers itself automatically. | `pubspec.yaml` |
| STORAGE: backup | Android `allowBackup=false` plus data-extraction rules. On iOS the document folder is excluded from backup. Keys are device-bound either way. | `NATIVE_SNIPPETS.md` |
| NETWORK | No network in v1. The release Android manifest has no `INTERNET` permission, so this is enforced by the OS. Libraries that add it through manifest merging (Google DataTransport via ML Kit) are overridden with `tools:node="remove"`, and the release workflow checks the merged manifest. Any future sync: TLS 1.3 plus SPKI pinning with a backup pin. | — |
| PLATFORM: leakage | FLAG_SECURE; iOS app-switcher and screen-recording cover; KEK dropped from memory on background; `SafeLogger` only. | `secure_window.dart`, `lifecycle_guard.dart` |
| PLATFORM: sharing | Decrypt into a random folder in the cache directory and delete in `finally`. Android `share_plus` keeps its own copy in `cache/share_plus/`; that copy is purged on resume (if no share is in flight), after a 2-minute timer, and at startup. | `share_service.dart` |
| PLATFORM: import / print | Imported PDFs are rendered by the OS (`PdfRenderer`, PDFKit), not a bundled engine; pages are encrypted as they are rendered, images lose EXIF/GPS, and the picker's private copies are deleted after use and at startup. Printing hands the PDF to the OS print framework in memory; the spooler/printer copy is outside our control, like a share target. | `features/import/`, `features/print/`, `MainActivity.kt`, `AppDelegate.swift` |
| PLATFORM: incoming files | Share / Open-with (Android `content://` only, own URIs refused) and iOS Open-in. Copies are taken at once (iOS Inbox emptied, excluded from backup), imported only after unlock, deleted afterwards, and purged at startup. | `features/import/incoming_files_listener.dart`, `MainActivity.kt`, `AppDelegate.swift`, `SceneDelegate.swift` |
| PLATFORM: QR codes | Scanned with the OS/Play services scanner UI; parsed locally; never stored. Links are shown with their host and opened in another app only on tap, limited to http(s)/mailto/tel/sms/geo. | `features/qr/` |
| PRIVACY | No analytics or telemetry SDKs. `PrivacyInfo.xcprivacy` declares nothing collected. OCR runs on device. | `ios/Runner/PrivacyInfo.xcprivacy`, `DATA_SAFETY.md` |

### Planned upgrade: hardware-backed key wrapping (recommended before launch)
`HardwareKeyWrapper`, called through Pigeon, means the KEK never enters Dart memory:
- **Android:** a non-exportable AES-256-GCM key in AndroidKeyStore, with `setIsStrongBoxBacked(true)` when available and a fallback to TEE.
- **iOS:** the Secure Enclave only holds P-256 keys, so wrap with `SecKeyCreateEncryptedData(.eciesEncryptionCofactorVariableIVX963SHA256AESGCM)`.

The file format already allows variable-length wrapped keys. Existing files can be migrated by re-wrapping only their 60-byte key block, without re-encrypting the data.

## Library map (2026). Add each with `flutter pub add` when its iteration starts.
| Area | Choice | Notes |
|---|---|---|
| Scan + edge detection | `cunning_document_scanner` | Wraps Google ML Kit Document Scanner (Android) and VisionKit `VNDocumentCameraViewController` (iOS): native UI, auto-capture, perspective correction. It writes JPEGs to the cache, so the adapter must delete them. |
| Custom camera fallback | `camera` + `opencv_dart` | Used when full UI control is needed. OpenCV covers contour detection, `warpPerspective` and adaptive threshold (B&W). |
| Import from gallery | `image_picker` (Android Photo Picker) | Avoids the `READ_MEDIA_IMAGES` permission, which Play policy restricts. |
| Image processing | `image` (isolates) and OpenCV | Crop, rotate, brightness/contrast, "magic colour" (CLAHE + saturation). |
| PDF create/merge/watermark | `pdf` | Pure Dart. Strip producer and author metadata on export. |
| PDF render/split | `pdfrx` | PDFium-based and actively maintained. |
| PDF password / annotate | `syncfusion_flutter_pdf` | AES-256 PDF encryption. Needs a community licence (free under the revenue cap) or a commercial one. |
| OCR | `google_mlkit_text_recognition` (bundled model) / Apple Vision | Both on device. On iOS, consider the Vision document-recognition API via Pigeon for better layout. |
| Barcodes/QR | Google code scanner (`play-services-code-scanner`) on Android, VisionKit `DataScannerViewController` on iOS | On device; both bring their own camera UI. Chosen over `google_mlkit_barcode_scanning` (CocoaPods-only on iOS). |
| Index DB | `drift` + SQLCipher | Encrypted index, plus FTS5 full-text search over OCR text. The DB key is derived through the KEK. |
| State / DI | `flutter_riverpod` 3.x | Replaces the `AppServices` composition root. |
| Navigation | `go_router` | |
| App lock | `local_auth` | Biometric or passcode gate with an idle timeout. |
| Native bridges | `pigeon` | Secure window, hardware key wrapper, backup exclusion. |

## Platform requirements to plan for
- **Android:**
  - Target the API level Play currently requires (36 as of late 2026).
  - Edge-to-edge is enforced from API 35.
  - **16 KB memory-page support** is mandatory for apps that target Android 15+. Every native library must be 16 KB-aligned (OpenCV, PDFium, SQLCipher); check this when choosing versions.
- **iOS:** build with the Xcode/SDK Apple currently requires. Third-party plugins must ship their own privacy manifests and signatures.

## Known limitations / risks
- Once the file reaches the receiving app, its copy is outside our control.
- Dart cannot guarantee memory is zeroed; wipes are best effort.
- Keys are device-bound: a new device or a reinstall loses data unless encrypted export is built (see ROADMAP).
