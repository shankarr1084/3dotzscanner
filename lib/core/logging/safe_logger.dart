import 'package:flutter/foundation.dart';

/// Receives handled errors for the on-phone error log (set in bootstrap).
typedef ErrorSink =
    void Function(Object error, StackTrace? stack, {required String context});

/// The only sanctioned logger. Prints in debug builds only.
/// Pass event names and error *types*, never document content, file names,
/// keys or user-entered text.
///
/// Events with an [errorType] (an error the app caught and handled) also go
/// to [sink], the on-phone error log, in every build; its entries are
/// redacted there (see ErrorLog).
class SafeLogger {
  const SafeLogger._();

  static ErrorSink? sink;

  static void event(String name, {Object? errorType, StackTrace? stack}) {
    if (kDebugMode) {
      debugPrint(
        '[scanner] $name${errorType == null ? '' : ' (${errorType.runtimeType})'}',
      );
    }
    if (errorType != null) {
      sink?.call(errorType, stack ?? StackTrace.current, context: name);
    }
  }
}
