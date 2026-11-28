import 'dart:io';
import 'dart:typed_data';

import '../../core/imaging/image_ops.dart';
import '../../core/logging/safe_logger.dart';
import '../../data/document_repository.dart';
import 'import_backend.dart';

/// A file chosen for import, with its original name if known.
class ImportSource {
  const ImportSource(this.file, {this.name});
  final File file;
  final String? name;

  String get displayName =>
      name ?? file.uri.pathSegments.lastOrNull ?? 'Document';

  /// The name without its extension, for document titles.
  String get title {
    final n = displayName;
    final dot = n.lastIndexOf('.');
    return dot > 0 ? n.substring(0, dot) : n;
  }
}

/// The user stopped the import (cancelled, or declined a password).
class ImportCancelled implements Exception {
  const ImportCancelled();
}

enum ImportFailure {
  /// Password-protected PDF on an OS that can't open those.
  passwordUnsupported,

  /// Not a PDF or an image we can read.
  unreadable,

  /// More than [ImportService.maxPages] pages in total.
  tooManyPages,
}

class ImportException implements Exception {
  const ImportException(this.failure, this.fileName);
  final ImportFailure failure;
  final String fileName;
  @override
  String toString() => 'ImportException(${failure.name})';
}

/// Asks for the password of [fileName]; [retry] after a wrong one. Null
/// cancels the import.
typedef PasswordPrompt =
    Future<String?> Function(String fileName, {required bool retry});

/// Turns picked PDFs and images into encrypted pages (blob ids, in order),
/// ready for DocumentStore.create / addPages.
///
/// PDF pages are rasterised by the OS renderer one at a time and encrypted
/// straight away, so a long PDF is never held in memory as images. Images
/// are decoded, turned upright and re-encoded as JPEG without metadata (no
/// GPS or camera details). On any failure or cancel, pages saved so far are
/// deleted again. The picked files themselves are left to the caller.
class ImportService {
  ImportService({
    required DocumentRepository repository,
    required ImportBackend backend,
    ImageOps imageOps = const ImageOps(),
  }) : _repo = repository,
       _backend = backend,
       _ops = imageOps;

  final DocumentRepository _repo;
  final ImportBackend _backend;
  final ImageOps _ops;

  /// About 250 dpi on A4: sharp text for OCR and printing, ~0.5–1 MB/page.
  static const pdfMaxSide = 2900;
  static const imageMaxSide = 4000;
  static const maxPages = 500;

  static bool isPdf(Uint8List head) {
    // "%PDF-" must appear within the first 1024 bytes (PDF 32000-1, 7.5.2).
    const sig = [0x25, 0x50, 0x44, 0x46, 0x2D];
    outer:
    for (var i = 0; i + sig.length <= head.length && i < 1024; i++) {
      for (var j = 0; j < sig.length; j++) {
        if (head[i + j] != sig[j]) continue outer;
      }
      return true;
    }
    return false;
  }

  Future<List<String>> importPages(
    List<ImportSource> sources, {
    required PasswordPrompt askPassword,
    void Function(String status)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final saved = <String>[];
    try {
      for (final (i, source) in sources.indexed) {
        void check() {
          if (isCancelled?.call() ?? false) throw const ImportCancelled();
        }

        check();
        final prefix = sources.length > 1
            ? 'File ${i + 1} of ${sources.length}: '
            : '';
        if (isPdf(await _head(source.file))) {
          await _importPdf(source, saved, askPassword, check, (status) {
            onProgress?.call('$prefix$status');
          });
        } else {
          onProgress?.call('${prefix}Importing image…');
          if (saved.length >= maxPages) {
            throw ImportException(
              ImportFailure.tooManyPages,
              source.displayName,
            );
          }
          saved.add(await _repo.save(await _image(source)));
        }
      }
      return saved;
    } catch (_) {
      for (final id in saved) {
        try {
          await _repo.delete(id);
        } on Exception catch (e) {
          SafeLogger.event('import_cleanup_failed', errorType: e);
        }
      }
      rethrow;
    }
  }

  Future<void> _importPdf(
    ImportSource source,
    List<String> saved,
    PasswordPrompt askPassword,
    void Function() check,
    void Function(String) progress,
  ) async {
    final pdf = await _open(source, askPassword);
    try {
      if (saved.length + pdf.pageCount > maxPages) {
        throw ImportException(ImportFailure.tooManyPages, source.displayName);
      }
      for (var p = 0; p < pdf.pageCount; p++) {
        check();
        progress('Importing page ${p + 1} of ${pdf.pageCount}…');
        final jpeg = await pdf.renderPage(p, maxSide: pdfMaxSide);
        try {
          saved.add(await _repo.save(jpeg));
        } finally {
          jpeg.fillRange(0, jpeg.length, 0);
        }
      }
    } on ImportRenderException {
      throw ImportException(ImportFailure.unreadable, source.displayName);
    } finally {
      await pdf.close();
    }
  }

  Future<OpenPdf> _open(ImportSource source, PasswordPrompt askPassword) async {
    String? password;
    var retry = false;
    while (true) {
      try {
        return await _backend.openPdf(source.file.path, password: password);
      } on PdfOpenException catch (e) {
        switch (e.failure) {
          case PdfOpenFailure.passwordRequired:
          case PdfOpenFailure.wrongPassword:
            retry = e.failure == PdfOpenFailure.wrongPassword;
            password = await askPassword(source.displayName, retry: retry);
            if (password == null) throw const ImportCancelled();
          case PdfOpenFailure.passwordUnsupported:
            throw ImportException(
              ImportFailure.passwordUnsupported,
              source.displayName,
            );
          case PdfOpenFailure.unreadable:
            throw ImportException(ImportFailure.unreadable, source.displayName);
        }
      }
    }
  }

  /// Upright JPEG without metadata, longest side at most [imageMaxSide].
  Future<Uint8List> _image(ImportSource source) async {
    final bytes = await source.file.readAsBytes();
    try {
      return await _ops.fitAndSanitize(bytes, imageMaxSide);
    } on ImageDecodeException {
      // HEIC and other formats the Dart decoder doesn't know.
      try {
        final decoded = await _backend.decodeImage(
          source.file.path,
          maxSide: imageMaxSide,
        );
        return await _ops.fitAndSanitize(decoded, imageMaxSide);
      } on Exception {
        throw ImportException(ImportFailure.unreadable, source.displayName);
      }
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  static Future<Uint8List> _head(File f) async {
    final raf = await f.open();
    try {
      return await raf.read(1024);
    } finally {
      await raf.close();
    }
  }
}
