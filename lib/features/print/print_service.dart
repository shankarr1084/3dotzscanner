import 'package:flutter/services.dart';

class PrintUnavailableException implements Exception {
  const PrintUnavailableException();
}

/// Sends a PDF to the system print dialog (Android print framework, iOS
/// AirPrint). The PDF is handed over in memory; no plaintext file is
/// written by the app. Whatever the print spooler or printer keeps is
/// outside the app's control, as with sharing.
abstract interface class Printer {
  /// Completes when the print dialog closes.
  Future<void> printPdf(Uint8List pdf, {required String jobName, Rect? origin});
}

class PlatformPrinter implements Printer {
  const PlatformPrinter();

  static const _channel = MethodChannel('com.threedotz.scanner/print');

  @override
  Future<void> printPdf(
    Uint8List pdf, {
    required String jobName,
    Rect? origin,
  }) async {
    try {
      await _channel.invokeMethod<Object?>('printPdf', {
        'pdf': pdf,
        'jobName': jobName,
        if (origin != null)
          'origin': [origin.left, origin.top, origin.width, origin.height],
      });
    } on PlatformException catch (e) {
      if (e.code == 'unavailable') throw const PrintUnavailableException();
      rethrow;
    } on MissingPluginException {
      throw const PrintUnavailableException();
    }
  }
}
