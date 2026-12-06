import 'package:flutter/services.dart';

/// Whether screenshots and screen recordings of the app are blocked
/// (Android) or covered (iOS). Off in test builds so testers can take
/// screenshots and record demos; store builds turn it on with
/// `--dart-define=BLOCK_SCREENSHOTS=true` (docs/RELEASE.md, release
/// workflows). The native side protects the first frames either way.
const blockScreenshots = bool.fromEnvironment('BLOCK_SCREENSHOTS');

/// Toggles OS-level screenshot/recording protection.
/// Android: FLAG_SECURE. iOS: native side covers the window in the app switcher
/// (see docs/NATIVE_SNIPPETS.md for the platform handlers).
class SecureWindow {
  const SecureWindow();

  static const _channel = MethodChannel('com.threedotz.scanner/secure_window');

  Future<void> enable() => _set(true);
  Future<void> disable() => _set(false);

  Future<void> _set(bool on) async {
    try {
      await _channel.invokeMethod<void>('setSecure', {'enabled': on});
    } on MissingPluginException {
      // Platform handler not installed (e.g. unit tests); nothing to toggle.
    }
  }
}
