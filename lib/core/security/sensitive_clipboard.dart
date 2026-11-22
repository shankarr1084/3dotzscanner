import 'package:flutter/services.dart';

/// Copies text that may be sensitive (recognised document text).
///
/// - iOS: local-only (no Universal Clipboard sync) with an expiration date,
///   so iOS removes it even if the app is killed.
/// - Android 13+: flagged sensitive (hidden from the clipboard preview and
///   keyboard suggestions); cleared after the delay if still unchanged.
class SensitiveClipboard {
  const SensitiveClipboard();

  static const _channel = MethodChannel('com.threedotz.scanner/clipboard');
  static const clearAfter = Duration(seconds: 60);

  Future<void> copy(String text) async {
    try {
      await _channel.invokeMethod<void>('copySensitive', {
        'text': text,
        'clearAfterSeconds': clearAfter.inSeconds,
      });
    } on MissingPluginException {
      // Tests / unsupported platform: plain copy, no expiry.
      await Clipboard.setData(ClipboardData(text: text));
    }
  }
}
