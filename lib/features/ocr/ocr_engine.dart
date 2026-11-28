import 'package:flutter/services.dart';

import '../../data/ocr_text.dart';

export '../../data/ocr_text.dart';

class OcrException implements Exception {
  const OcrException(this.code);
  final String code;
  @override
  String toString() => 'OcrException($code)';
}

/// Which writing system text recognition expects. Every option also reads
/// Latin (English) text.
enum OcrLanguage {
  auto('Automatic', 'Follows the phone\'s language'),
  latin('Latin', 'English, European languages, Indonesian, Malay…'),
  chinese('Chinese', '中文 and Latin'),
  devanagari('Devanagari', 'Hindi, Marathi, Nepali… and Latin'),
  japanese('Japanese', '日本語 and Latin'),
  korean('Korean', '한국어 and Latin');

  const OcrLanguage(this.label, this.description);
  final String label;
  final String description;

  static OcrLanguage byName(String? name) =>
      values.where((l) => l.name == name).firstOrNull ?? auto;

  /// Choices on this platform. Apple Vision has no Devanagari, and its
  /// automatic mode already covers Latin plus Cyrillic, Arabic, Thai and
  /// Vietnamese; Android needs a script chosen.
  static List<OcrLanguage> forPlatform({required bool ios}) =>
      ios ? const [auto, chinese, japanese, korean] : values;
}

/// On-device text recognition. Nothing leaves the device.
abstract interface class OcrEngine {
  Future<OcrResult> recognize(Uint8List jpeg);
}

/// iOS: Apple Vision (AppDelegate.swift, TextRecognizer).
/// Android: ML Kit (MainActivity.kt): bundled Latin model; other scripts'
/// models are installed by Google Play services when chosen ([prepare]).
class PlatformOcrEngine implements OcrEngine {
  const PlatformOcrEngine({this.language = _auto});

  /// Read for every page, so a changed setting applies to the next page.
  final OcrLanguage Function() language;

  static OcrLanguage _auto() => OcrLanguage.auto;

  static const _channel = MethodChannel('com.threedotz.scanner/ocr');

  /// Makes sure [lang]'s model is on the device. True if ready now; false if
  /// Play services is still downloading it (pages wait meanwhile).
  static Future<bool> prepare(OcrLanguage lang) async {
    try {
      return await _channel.invokeMethod<bool>('prepare', {
            'language': lang.name,
          }) ??
          false;
    } on PlatformException catch (e) {
      throw OcrException(e.code);
    } on MissingPluginException {
      throw const OcrException('unavailable');
    }
  }

  @override
  Future<OcrResult> recognize(Uint8List jpeg) async {
    try {
      final res = await _channel.invokeMapMethod<String, Object?>('recognize', {
        'image': jpeg,
        'language': language().name,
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
