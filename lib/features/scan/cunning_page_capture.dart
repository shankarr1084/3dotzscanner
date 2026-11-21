import 'dart:io';
import 'dart:typed_data';

import 'package:cunning_document_scanner/cunning_document_scanner.dart';

import '../../core/logging/safe_logger.dart';
import 'scan_flow.dart';

typedef ScanFn = Future<ScanResult?> Function();
typedef CleanFn = Future<void> Function();

/// [PageCapture] over cunning_document_scanner (ML Kit Document Scanner on
/// Android, VisionKit on iOS).
///
/// The plugin writes JPEGs to disk: a cache directory on iOS but app-specific
/// *external* storage on Android, which the OS never clears. Every file is
/// read into memory and deleted before this returns, on success, cancel or
/// error alike.
class CunningPageCapture implements PageCapture {
  CunningPageCapture.camera({this.maxPages = 50})
    : _scan = null,
      _source = ScannerSource.camera,
      _clean = CunningDocumentScanner.cleanCache;

  CunningPageCapture.gallery({this.maxPages = 50})
    : _scan = null,
      _source = ScannerSource.gallery,
      _clean = CunningDocumentScanner.cleanCache;

  /// For tests.
  CunningPageCapture.custom({required ScanFn scan, required CleanFn clean})
    : _scan = scan,
      _source = ScannerSource.camera,
      _clean = clean,
      maxPages = 50;

  final ScanFn? _scan;
  final ScannerSource _source;
  final CleanFn _clean;
  final int maxPages;

  @override
  Future<List<Uint8List>?> capture() async {
    ScanResult? result;
    try {
      result =
          await (_scan?.call() ??
              CunningDocumentScanner.scanDocuments(
                noOfPages: maxPages,
                scannerSource: _source,
              ));
      if (result == null || result.images.isEmpty) return null;
      return [for (final path in result.images) await File(path).readAsBytes()];
    } finally {
      for (final path in [...?result?.images, ?result?.pdf]) {
        await _deleteQuietly(File(path));
      }
      try {
        await _clean();
      } on Exception catch (e) {
        SafeLogger.event('scanner_clean_failed', errorType: e);
      }
    }
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } on FileSystemException catch (e) {
      SafeLogger.event('scan_file_delete_failed', errorType: e);
    }
  }
}
