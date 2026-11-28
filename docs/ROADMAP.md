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
Implemented (not yet tested on a device):
- Build PDFs from pages: A4 / Letter / fit-to-image, quality presets (High ≈300 dpi, Balanced ≈212 dpi, Small ≈150 dpi), landscape pages for landscape scans.
- Reorder pages, merge documents, split (move selected pages to a new document), delete selected pages.
- Text watermark across every page (any script since iteration 8).
- Password protection: AES-256, PDF Standard Security Handler V5/R6 (`pdf_aes256_encryption.dart`, on `package:pdf`'s encryption hook + `pointycastle`). Verified to open with the right password and refuse wrong/empty ones in pypdf and Apple PDFKit. Passwords are printable ASCII (no SASLprep in Dart).
- Exported PDFs carry no Info dictionary or XMP metadata, a random document ID, and re-encoded page images (no EXIF).

- Annotate and sign: pen (3 colours, 3 widths), highlighter, text notes, signature (drawn on a pad, optionally saved encrypted for reuse; placed, moved, resized), eraser, undo. Stored as vectors per page (schema v3), shown in the viewer and in re-rendered thumbnails; flattened into exported PDFs as vector page content (no removable /Annots layer). Verified by rendering the exported PDF.

Not done yet:
- Zoom while annotating; moving/resizing pen strokes.
- Compress existing documents in place (export presets only affect the shared PDF).

## Iteration 4: OCR and search
Implemented (not yet tested on a device):
- On-device OCR per page: Apple Vision on iOS, ML Kit bundled Latin model on Android, through the app's own method channel (no third-party OCR plugin; ML Kit's iOS SPM package is an unofficial repackaging and includes Google telemetry, so it was not used).
- Recognised text stored in the SQLCipher database (schema v2) with an FTS5 index; triggers keep it in step with deletes, merges and splits. A background indexer processes new pages and pages from before OCR existed.
- Search matches titles and page text (word prefixes, accent-insensitive) and shows a snippet.
- Page text view with copy through a sensitive clipboard: iOS local-only with expiry; Android 13+ `EXTRA_IS_SENSITIVE`, cleared after 60 s.
- Searchable PDF: an invisible text layer positioned over each recognised line (verified with Apple PDFKit search and pypdf).

Not done yet / limits:
- Android OCR is Latin script only (other ML Kit models add several MB each). Tamil (and every other Indian script) is supported by neither ML Kit nor Apple Vision (checked against the iOS/macOS 26 Vision language list); it would need Tesseract on both platforms (see iteration 8).
- Re-running OCR on a page (e.g. after a failure) is not exposed in the UI.

## Iteration 5: feature gaps vs. a full CamScanner-class app
Implemented (not yet tested on a device):
- **Edit a saved page**: page viewer → Edit (crop, rotate, filter, adjust, redact). The page is replaced at the same position and its text is recognised again. Annotations are removed after confirmation, because they would no longer line up.
- **True redaction**: editor tool that burns opaque black boxes into the saved pixels (applied last, after filters, so they stay black). The unredacted blob is deleted and the page is re-OCR'd, so redacted words leave the search index.
- **Recycle bin** (schema v4, `documents.deleted_at`): deleting a document moves it to *Recently deleted* with an Undo snackbar; restore or erase from there; entries older than 30 days are purged at startup. Trashed documents stay encrypted, are hidden from search, and are left out of backups.
- **Home organisation**: sort by last modified / date created / name (remembered in the encrypted settings); filter by tag (chips; tags on a document are tappable); long-press multi-select to merge or delete several documents.
- **More ways to share**: a share chooser for PDF, every page as JPG (one share sheet, multiple files), or the recognised text as a .txt; *Copy all text* via the sensitive clipboard.
- **Duplicate document** (every blob re-encrypted under a new key, text/annotations/tags copied).
- **Re-run OCR** on a page ("Recognise again" in the text sheet).
- **ID-card layout** in PDF export: two scans per A4/Letter sheet, each at real ID-1 size (85.6 × 54 mm), for photocopy-style KYC submissions.

Still missing compared with CamScanner (deliberately deferred):
| Feature | Why deferred / what it needs |
|---|---|
| PDF → Word/Excel, translation, cloud sync | Need server-side or large on-device models; conflict with the no-network design. |
| Book mode (split a two-page spread) | Could reuse the crop pipeline; low priority. |

## Iteration 6: import and print
Implemented (unit-tested; native code compiled but not yet run on a device):
- **Import PDFs and images from Files** (home → upload button; document → *Add pages from files*). Several files at once, kept in the picked order; the document is named after the first file.
  - PDF pages are rasterised by the **OS renderer** (`android.graphics.pdf.PdfRenderer`, iOS PDFKit) through the app's own `com.threedotz.scanner/pdf` channel, about 250 dpi on A4, one page at a time, and encrypted immediately. No PDFium/pdfrx copy is bundled, so there is no new native library to audit or 16 KB-align, and nothing for CocoaPods.
  - Password-protected PDFs: the user is asked for the password (again after a wrong one). Android can only open them from Android 15 (`LoadParams`); older versions get an explanation.
  - Images are decoded, turned upright, shrunk to at most 4000 px and re-encoded without EXIF/GPS. Formats Dart can't decode (HEIC) go through the OS decoder first.
  - Limit of 500 pages per import; cancel at any time; on failure or cancel, pages saved so far are deleted. Picked copies are deleted afterwards and purged at startup.
  - Imported pages are recognised by OCR like scans; the original PDF's text layer is not reused.
- **Print** (share menu → Print): same options as PDF export (page size, quality, watermark, ID-card layout; no password). The PDF is handed to the print framework in memory (`PrintManager` / `UIPrintInteractionController`) via `com.threedotz.scanner/print`; the app writes no plaintext file.

## Iteration 7: QR codes and compression
Implemented (unit/widget-tested; native code compiled but not yet run on a device):
- **QR / barcode scanning** (home → QR button): the platform's own live scanner, via the app's `com.threedotz.scanner/qr` channel.
  - Android: Google code scanner (`play-services-code-scanner`). Its camera UI and model run inside Google Play services, so the app needs no extra permission and bundles no model; the module is requested at install time (`barcode_ui` meta-data).
  - iOS: VisionKit `DataScannerViewController` (iOS 16+ with an A12 chip or newer; older devices get an explanation). ML Kit wasn't used on iOS for the same reason as for OCR (CocoaPods-only; the SPM repackaging includes telemetry).
  - The result is recognised as a link, Wi-Fi network, email, phone number, SMS, location, contact (vCard/MECARD) or text, with matching actions (open, call, write email/message, open in maps, copy password/text). Links show their host and a phishing warning; only http(s), mailto, tel, sms and geo can be handed to other apps. Copying uses the sensitive clipboard. Nothing is stored (no scan history).
- **Compress document** (document menu → Compress): re-encodes every page in place, *Medium* (≈180 dpi, JPEG 72) or *Strong* (≈140 dpi, JPEG 58), and reports the size before/after. Pages that wouldn't shrink by 5 % are left alone. Annotations, recognised text and its positions are kept (the aspect ratio doesn't change). Not reversible; the sheet suggests *Duplicate* first.

## Iteration 8: shared files, shadow removal, any-script PDF text
Implemented (unit/widget-tested; PDF output verified with Apple PDFKit; native code compiled but not yet run on a device):
- **Open files shared from other apps.** Android: *Share* and *Open with* for PDFs and images (`SEND`, `SEND_MULTIPLE`, `VIEW` on `content://` URIs only; the app's own URIs and `file://` paths are refused). iOS: registered document types, so the app appears under *Open in…* / *Copy to 3dotz Scanner*; iOS puts the file in `Documents/Inbox` (excluded from backup), which the app empties straight away. The files are taken immediately but the import prompt (*New document* / *Add to a document…* / *Cancel*) only appears once the app is unlocked; cancelled or imported copies are deleted, leftovers are purged at the next start.
- **"No shadow" filter** in the page editor: estimates the paper background at low resolution (max filter + blur) and divides it out, so shadows and uneven light disappear while ink keeps its colour. Limitation: solid colour areas larger than ~4 % of the page (big photos, logos) are partly lightened.
- **Searchable PDF text in any script.** The OCR layer now uses a glyph-less Type 0 font (Identity-H + ToUnicode, like Tesseract's output) with a ~700-byte generated TrueType program, so Tamil, Arabic, Thai, Chinese, emoji etc. are searchable and copyable in the exported PDF; right-to-left lines are stored in visual order. Verified with PDFKit: extraction and search for Tamil, Arabic, Chinese, accented Latin and emoji, also in AES-256 password-protected PDFs.
- **Watermarks and text notes in any script.** Text outside Latin-1 is laid out by Flutter with the device's own fonts (correct shaping for Tamil and other complex scripts) and embedded once per document as an image; Latin text still uses vector Helvetica.

Still open:
- **Tamil OCR.** Neither ML Kit nor Apple Vision recognise Tamil. The only on-device option is Tesseract (`tam` traineddata, a few MB per language, plus a native engine on both platforms: 16 KB alignment on Android, SPM availability on iOS). Decide whether it's worth the size and audit cost.

## Iteration 9: languages and small extras (no size or background cost)
Implemented (unit-tested; native code compiled but not yet run on a device). Measured: the release APK grew by 0.2 MB in total; per-phone native code unchanged (37.2 MB).
- **Text recognition language** (Settings): *Automatic* (phone language), Latin, Chinese, Devanagari (Hindi, Marathi, Nepali…), Japanese, Korean; each also reads Latin. Android: ML Kit through Google Play services (`play-services-mlkit-text-recognition-*`), so a model is downloaded by Play services only when that language is chosen (`ModuleInstallClient`); pages wait (stay pending, not failed) while it downloads and are read on the next app resume. iOS: Vision's language priority (chosen script, or the phone's preferred languages it supports); Devanagari isn't offered because Vision doesn't support it. Optionally re-reads existing pages in the background.
- **PDF export/print**: Legal and A5 sizes (chips instead of a segmented button), and optional page numbers ("3 / 12", per sheet in ID-card layout).
- **Correct recognised text** (page text sheet → edit): search and the PDF text layer use the correction. Same number of lines keeps each line's box; otherwise lines are spread over the original text area.
- **Long image (JPG)** share option: all pages stacked into one picture, composed in a background isolate and capped at 20 MP (long documents get a narrower image).

## Recommended new features (privacy-first differentiators)
| Feature | Why |
|---|---|
| **Hardware-backed keys** (`HardwareKeyWrapper`) | The key never enters app memory. The highest-value security upgrade. |
| **True redaction** ✅ | Remove the pixels/text under a black box, not just draw over it. Essential for sharing IDs. Implemented in iteration 5 (editor → Redact). |
| **Share watermark** ("Shared with X, date") | Limits misuse of ID or KYC copies. |
| **ID-card mode** ✅ | Front and back on one A4 page. Implemented in iteration 5 as a PDF export layout. |
| **Encrypted export/backup** ✅ | Password-protected archive (Argon2id + AES-GCM). Fixes the device-bound data-loss risk without any cloud. Implemented: `.3dzbak` v1 (`features/backup/backup_format.dart`), restore skips documents already present. |
| **Panic wipe** ✅ | Deletes the KEK; every document is crypto-shredded instantly. Implemented: Settings → Erase all data (hold to confirm), crash-safe via a wipe marker; also offered when the key is unavailable at startup. |
| **Local share history** | A local, encrypted list of share events, so the user can see what they shared and when. |
| **On-device AI (optional)** | Auto-titles and summaries using Apple Foundation Models (iOS 26+) and Gemini Nano / ML Kit GenAI (supported Android devices). Never cloud. |
| **Auto document-type detection** | Receipt, ID, invoice → auto-tag and suggested filter (on-device classifier). |

## Later / optional
- Cloud sync (E2E-encrypted, zero-knowledge; TLS 1.3 + pinning).
- Runtime integrity: root/jailbreak and hook detection (e.g. freeRASP), Play Integrity / App Attest. Only needed once sync or server trust exists.
