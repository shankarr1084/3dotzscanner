import 'package:flutter/services.dart';

class QrScan {
  const QrScan(this.value, this.format);

  /// Decoded text of the code.
  final String value;

  /// e.g. "QR", "EAN13", "DataMatrix" (platform naming).
  final String format;
}

enum QrScanFailure {
  /// This device can't scan live (iOS before 16 or without an A12 chip).
  unsupported,

  /// Camera access denied, or the scanner module isn't installed yet
  /// (Android downloads it through Google Play services).
  unavailable,

  failed,
}

class QrScanException implements Exception {
  const QrScanException(this.failure);
  final QrScanFailure failure;
  @override
  String toString() => 'QrScanException(${failure.name})';
}

class OpenLinkException implements Exception {
  const OpenLinkException();
}

/// Live QR/barcode scanning with the platform's own scanner UI (Google code
/// scanner in Play services on Android, VisionKit on iOS), and handing links
/// to other apps. Nothing is stored.
abstract interface class QrScanner {
  /// Null if the user cancelled. Throws [QrScanException].
  Future<QrScan?> scan();

  /// Opens [uri] in the app that handles it (browser, mail, phone, maps).
  /// Throws [OpenLinkException] if no app can.
  Future<void> open(Uri uri);
}

class PlatformQrScanner implements QrScanner {
  const PlatformQrScanner();

  static const _channel = MethodChannel('com.threedotz.scanner/qr');

  @override
  Future<QrScan?> scan() async {
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('scan');
      if (r == null) return null;
      return QrScan(r['value']! as String, (r['format'] as String?) ?? '');
    } on PlatformException catch (e) {
      throw QrScanException(switch (e.code) {
        'unsupported' => QrScanFailure.unsupported,
        'unavailable' => QrScanFailure.unavailable,
        _ => QrScanFailure.failed,
      });
    } on MissingPluginException {
      throw const QrScanException(QrScanFailure.unsupported);
    }
  }

  @override
  Future<void> open(Uri uri) async {
    try {
      await _channel.invokeMethod<void>('open', {'url': uri.toString()});
    } on PlatformException {
      throw const OpenLinkException();
    } on MissingPluginException {
      throw const OpenLinkException();
    }
  }
}
