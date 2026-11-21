import 'package:flutter/foundation.dart';

/// The only sanctioned logger. Debug builds only; release builds log nothing.
/// Pass event names and error *types*, never document content, file names,
/// keys or user-entered text.
class SafeLogger {
  const SafeLogger._();

  static void event(String name, {Object? errorType}) {
    if (!kDebugMode) return;
    debugPrint(
      '[scanner] $name${errorType == null ? '' : ' (${errorType.runtimeType})'}',
    );
  }
}
