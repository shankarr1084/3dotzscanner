import 'dart:io';

import 'package:cunning_document_scanner/cunning_document_scanner.dart';
import 'package:flutter/services.dart';

import '../../core/logging/safe_logger.dart';
import 'scan_flow.dart';

typedef ScanFn = Future<ScanResult?> Function();
typedef CleanFn = Future<void> Function();

/// Asks for camera access on Android before a camera scan. Google's scanner
/// doesn't need it, but the plugin's fallback scanner (used when Google's
/// is unavailable) opens the camera app, which Android blocks without it.
/// The scan goes ahead either way.
///
/// Also records in the error log why Google's scanner can't start, if it
/// can't (the plugin switches to its fallback without saying why).
Future<void> requestAndroidCameraPermission() async {
  if (!Platform.isAndroid) return;
  const channel = MethodChannel('com.threedotz.scanner/camera');
  try {
    await channel.invokeMethod<bool>('requestPermission');
    final problem = await channel.invokeMethod<String>('googleScannerStatus');
    if (problem != null) {
      SafeLogger.event(
        'google_scanner_unavailable',
        errorType: GoogleScannerUnavailable(problem),
      );
    }
  } on PlatformException catch (e, s) {
    SafeLogger.event('camera_permission_failed', errorType: e, stack: s);
  }
}

/// Why Google's document scanner couldn't start (e.g. Google Play services
/// missing or too old); scanning then uses the plugin's fallback.
class GoogleScannerUnavailable implements Exception {
  const GoogleScannerUnavailable(this.reason);
  final String reason;
  @override
  String toString() => 'GoogleScannerUnavailable: $reason';
}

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
      _clean = CunningDocumentScanner.cleanCache,
      _beforeScan = requestAndroidCameraPermission;

  CunningPageCapture.gallery({this.maxPages = 50})
    : _scan = null,
      _source = ScannerSource.gallery,
      _clean = CunningDocumentScanner.cleanCache,
      _beforeScan = null;

  /// For tests.
  CunningPageCapture.custom({
    required ScanFn scan,
    required CleanFn clean,
    Future<void> Function()? beforeScan,
  }) : _scan = scan,
       _source = ScannerSource.camera,
       _clean = clean,
       _beforeScan = beforeScan,
       maxPages = 50;

  final ScanFn? _scan;
  final ScannerSource _source;
  final CleanFn _clean;
  final Future<void> Function()? _beforeScan;
  final int maxPages;

  @override
  Future<List<Uint8List>?> capture() async {
    await _beforeScan?.call();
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
