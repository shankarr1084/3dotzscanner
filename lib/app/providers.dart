import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/imaging/image_ops.dart';
import '../core/logging/error_log.dart';
import '../data/document_repository.dart';
import '../data/document_store.dart';
import '../data/settings_repository.dart';
import '../features/backup/backup_service.dart';
import '../features/import/import_backend.dart';
import '../features/ocr/ocr_engine.dart';
import '../features/ocr/ocr_indexer.dart';
import '../features/import/import_service.dart';
import '../features/print/print_service.dart';
import '../features/qr/qr_scanner.dart';
import '../features/scan/scan_flow.dart';
import '../features/share/share_service.dart';

Never _overridden() => throw UnimplementedError('overridden in bootstrap');

// ---- services (overridden in bootstrap / tests) ----------------------------

final documentRepositoryProvider = Provider<DocumentRepository>(
  (ref) => _overridden(),
);
final documentStoreProvider = Provider<DocumentStore>((ref) => _overridden());
final shareServiceProvider = Provider<ShareService>((ref) => _overridden());
final cameraCaptureProvider = Provider<PageCapture>((ref) => _overridden());
final galleryCaptureProvider = Provider<PageCapture>((ref) => _overridden());
final imageOpsProvider = Provider<ImageOps>((ref) => const ImageOps());
final backupServiceProvider = Provider<BackupService>((ref) => _overridden());
final importBackendProvider = Provider<ImportBackend>(
  (ref) => const PlatformImportBackend(),
);
final importServiceProvider = Provider<ImportService>(
  (ref) => ImportService(
    repository: ref.watch(documentRepositoryProvider),
    backend: ref.watch(importBackendProvider),
    imageOps: ref.watch(imageOpsProvider),
  ),
);
final printerProvider = Provider<Printer>((ref) => const PlatformPrinter());

/// The text recognition language, read by the OCR engine for every page.
/// Overridden in bootstrap with the saved value.
final ocrLanguageProvider = Provider<ValueNotifier<OcrLanguage>>(
  (ref) => ValueNotifier(OcrLanguage.auto),
);

/// The background text recognizer (null in tests).
final ocrIndexerProvider = Provider<OcrIndexer?>((ref) => null);

final qrScannerProvider = Provider<QrScanner>(
  (ref) => const PlatformQrScanner(),
);

/// Erases everything (master key first) and restarts with an empty app.
final eraseAllDataProvider = Provider<Future<void> Function()>(
  (ref) => _overridden(),
);
final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => _overridden(),
);

/// The on-phone error log (in memory only unless overridden in bootstrap).
final errorLogProvider = Provider<ErrorLog>((ref) => ErrorLog.memory());

// ---- data ------------------------------------------------------------------

final documentSearchProvider = NotifierProvider<DocumentSearch, String>(
  DocumentSearch.new,
);

class DocumentSearch extends Notifier<String> {
  @override
  String build() => '';
  void set(String query) => state = query;
}

/// Order of the document list; remembered in the encrypted settings.
final documentSortProvider =
    NotifierProvider<DocumentSortSetting, DocumentSort>(
      DocumentSortSetting.new,
    );

class DocumentSortSetting extends Notifier<DocumentSort> {
  bool _chosen = false;

  @override
  DocumentSort build() {
    unawaited(_load());
    return DocumentSort.modified;
  }

  Future<void> _load() async {
    final saved = await ref
        .read(settingsRepositoryProvider)
        .read(SettingKeys.documentSort);
    if (!_chosen && saved != null) state = DocumentSort.byName(saved);
  }

  Future<void> set(DocumentSort sort) async {
    _chosen = true;
    state = sort;
    await ref
        .read(settingsRepositoryProvider)
        .write(SettingKeys.documentSort, sort.name);
  }
}

/// Tag the document list is filtered by; null shows everything.
final documentTagFilterProvider = NotifierProvider<DocumentTagFilter, String?>(
  DocumentTagFilter.new,
);

class DocumentTagFilter extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? tag) => state = tag;
}

final documentListProvider = StreamProvider.autoDispose<List<DocumentSummary>>(
  (ref) => ref
      .watch(documentStoreProvider)
      .watchAll(
        query: ref.watch(documentSearchProvider),
        sort: ref.watch(documentSortProvider),
        tag: ref.watch(documentTagFilterProvider),
      ),
);

/// Every tag in use, for the filter chips on the home screen.
final allTagsProvider = StreamProvider.autoDispose<List<String>>(
  (ref) => ref.watch(documentStoreProvider).watchAllTags(),
);

/// Documents in the recycle bin.
final trashProvider = StreamProvider.autoDispose<List<DocumentSummary>>(
  (ref) => ref.watch(documentStoreProvider).watchTrash(),
);

final documentProvider = StreamProvider.autoDispose
    .family<DocumentDetail?, String>(
      (ref, id) => ref.watch(documentStoreProvider).watch(id),
    );

/// Decrypted thumbnails/pages live only while a widget shows them
/// (autoDispose) and are dropped when the app goes to the background.
final thumbnailProvider = FutureProvider.autoDispose.family<Uint8List, String>(
  (ref, id) => ref.watch(documentStoreProvider).readThumbnail(id),
);

/// Recognised text of a page; null while OCR hasn't run (or failed). Keyed
/// by OCR status too, so it re-reads once recognition finishes.
final pageTextProvider = FutureProvider.autoDispose
    .family<String?, (String, OcrStatus)>(
      (ref, key) => ref.watch(documentStoreProvider).readPageText(key.$1),
    );

/// Pages still waiting for text recognition.
final pendingOcrProvider = StreamProvider.autoDispose<int>(
  (ref) => ref.watch(documentStoreProvider).watchPendingOcrCount(),
);

final pageImageProvider = FutureProvider.autoDispose.family<Uint8List, String>(
  (ref, id) => ref.watch(documentStoreProvider).readPage(id),
);
