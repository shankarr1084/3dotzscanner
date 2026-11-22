import 'package:flutter/services.dart';

import '../../data/ocr_text.dart';

export '../../data/ocr_text.dart';

class OcrException implements Exception {
  const OcrException(this.code);
  final String code;
  @override
  String toString() => 'OcrException($code)';
}

/// On-device text recognition. Nothing leaves the device.
abstract interface class OcrEngine {
  Future<OcrResult> recognize(Uint8List jpeg);
}

/// iOS: Apple Vision (AppDelegate.swift, TextRecognizer).
/// Android: ML Kit bundled Latin model (MainActivity.kt).
class PlatformOcrEngine implements OcrEngine {
  const PlatformOcrEngine();

  static const _channel = MethodChannel('com.threedotz.scanner/ocr');

  @override
  Future<OcrResult> recognize(Uint8List jpeg) async {
    try {
      final res = await _channel.invokeMapMethod<String, Object?>('recognize', {
        'image': jpeg,
      });
      final lines = (res?['lines'] as List<Object?>? ?? const [])
          .cast<Map<Object?, Object?>>()
          .map((m) => OcrLine.fromJson(m.cast<String, Object?>()))
          .where((l) => l.text.trim().isNotEmpty)
          .toList();
      return OcrResult(lines);
    } on PlatformException catch (e) {
      throw OcrException(e.code);
    } on MissingPluginException {
      throw const OcrException('unavailable');
    }
  }
}
