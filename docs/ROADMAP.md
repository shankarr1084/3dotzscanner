# Roadmap

## Iteration 2: UI shell and scan pipeline (implemented, not yet tested on a device)
- Riverpod 3 + go_router; Material 3 with dynamic colour and edge-to-edge layout.
- `PageCapture` adapter over cunning_document_scanner (deletes the native temp JPEGs).
- `PageEditor`: crop handles, rotate, filters (original / B&W / greyscale / magic colour), brightness/contrast.
  Implemented without OpenCV: B&W is a local-mean (Bradley) threshold, magic colour is normalise + contrast/saturation. Revisit with OpenCV (CLAHE) if quality is not good enough.
- Document list with encrypted thumbnails; drift + SQLCipher index (title, created, page ids, tags). Title search; tags are editable but not yet filterable.
- Not done in this iteration: page reordering (planned with the PDF engine), gallery import via `image_picker` (the scanner plugin's own photo picker is used instead).
- App lock (`local_auth`) with an auto-lock timeout; FLAG_SECURE already on.

## Iteration 3: PDF engine
- Build PDFs from pages, plus merge, split, reorder, compress (JPEG quality / DPI presets), watermark, password protect (AES-256), annotate and sign.
- Strip EXIF/GPS data from images and Author/Producer metadata from PDFs on export.

## Iteration 4: OCR and search
- On-device OCR per page; text stored encrypted in the SQLCipher FTS5 index for full-text search.
- Searchable PDF (invisible text layer).
- Clipboard: mark copied text as sensitive (Android 13+ `EXTRA_IS_SENSITIVE`) and auto-clear it after 60 s.

## Recommended new features (privacy-first differentiators)
| Feature | Why |
|---|---|
| **Hardware-backed keys** (`HardwareKeyWrapper`) | The key never enters app memory. The highest-value security upgrade. |
| **True redaction** | Remove the pixels/text under a black box, not just draw over it. Essential for sharing IDs. |
| **Share watermark** ("Shared with X, date") | Limits misuse of ID or KYC copies. |
| **ID-card mode** | Front and back on one A4 page. |
| **Encrypted export/backup** | Password-protected archive (Argon2id + AES-GCM). Fixes the device-bound data-loss risk without any cloud. |
| **Panic wipe** | Deletes the KEK; every document is crypto-shredded instantly. |
| **Local share history** | A local, encrypted list of share events, so the user can see what they shared and when. |
| **On-device AI (optional)** | Auto-titles and summaries using Apple Foundation Models (iOS 26+) and Gemini Nano / ML Kit GenAI (supported Android devices). Never cloud. |
| **Auto document-type detection** | Receipt, ID, invoice → auto-tag and suggested filter (on-device classifier). |

## Later / optional
- Cloud sync (E2E-encrypted, zero-knowledge; TLS 1.3 + pinning).
- Runtime integrity: root/jailbreak and hook detection (e.g. freeRASP), Play Integrity / App Attest. Only needed once sync or server trust exists.
