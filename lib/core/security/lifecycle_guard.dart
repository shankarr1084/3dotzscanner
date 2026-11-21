import 'package:flutter/widgets.dart';

/// Runs wipe callbacks when the app leaves the foreground (cached keys,
/// decoded page bitmaps) and cleanup callbacks when it comes back (purging
/// shared plaintext files).
class LifecycleGuard with WidgetsBindingObserver {
  final _onBackground = <void Function()>[];
  final _onResume = <void Function()>[];

  void onBackground(void Function() callback) => _onBackground.add(callback);
  void onResume(void Function() callback) => _onResume.add(callback);

  void attach() => WidgetsBinding.instance.addObserver(this);
  void detach() => WidgetsBinding.instance.removeObserver(this);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        for (final cb in _onBackground) {
          cb();
        }
      case AppLifecycleState.resumed:
        for (final cb in _onResume) {
          cb();
        }
      case AppLifecycleState.detached:
        break;
    }
  }
}
