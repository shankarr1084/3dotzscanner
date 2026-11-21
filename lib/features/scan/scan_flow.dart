import 'dart:typed_data';

import '../../data/document_repository.dart';

/// Camera + edge detection backend. Planned: cunning_document_scanner (Google
/// ML Kit Document Scanner on Android, VisionKit on iOS) with a camera +
/// opencv_dart fallback.
///
/// Native scanners write JPEGs to the cache directory and return paths.
/// Adapters MUST read them into memory and delete them before returning.
abstract interface class PageCapture {
  /// Returns one entry per scanned page, or null if the user cancelled.
  Future<List<Uint8List>?> capture();
}

/// Crop, perspective correction, rotation and filters for a single page.
abstract interface class PageEditor {
  /// Returns the processed image, or null if the user cancelled.
  Future<Uint8List?> edit(Uint8List image);
}

/// Camera -> Crop -> Save encrypted. Pages exist only as in-memory bytes until
/// [DocumentRepository.save] writes them encrypted.
class ScanFlow {
  ScanFlow({
    required PageCapture capture,
    required PageEditor editor,
    required DocumentRepository repository,
  }) : _capture = capture,
       _editor = editor,
       _repo = repository;

  final PageCapture _capture;
  final PageEditor _editor;
  final DocumentRepository _repo;

  /// Returns encrypted page ids in order. Empty if the user cancelled; pages
  /// saved before a cancel are deleted again.
  Future<List<String>> run() async {
    final raw = await _capture.capture();
    if (raw == null || raw.isEmpty) return const [];

    final ids = <String>[];
    final buffers = <Uint8List>[...raw];
    try {
      for (final page in raw) {
        final edited = await _editor.edit(page);
        if (edited == null) {
          for (final id in ids) {
            await _repo.delete(id);
          }
          return const [];
        }
        buffers.add(edited);
        ids.add(await _repo.save(edited));
      }
      return ids;
    } finally {
      // Best effort only: Dart's GC may already have copied these buffers.
      for (final b in buffers) {
        b.fillRange(0, b.length, 0);
      }
    }
  }
}
