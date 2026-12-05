import 'dart:io';
import 'dart:math';
import 'dart:ui' show PlatformDispatcher, Rect;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'error_log.dart';
import 'safe_logger.dart';

/// Catches every error that would otherwise be lost and records it in [log]:
/// framework errors (build, layout, gestures) and uncaught asynchronous
/// errors, including those from platform channels.
void installErrorHandlers(ErrorLog log) {
  FlutterError.onError = (details) {
    FlutterError.presentError(details); // console in debug builds
    log.record(
      details.exception,
      details.stack,
      context: details.library ?? 'flutter',
    );
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    log.record(error, stack, context: 'uncaught');
    return true;
  };
}

/// Shares the error report as `3dotz-error-report.txt` through the system
/// share sheet (WhatsApp, email, Files…). The temporary copy is deleted
/// afterwards; ShareService.purge also clears leftovers at startup.
Future<void> shareErrorReport(ErrorLog log, {Rect? origin}) async {
  await log.flush();
  final text = await log.report();
  final cache = await getTemporaryDirectory();
  final dir = Directory(
    '${cache.path}/share_tmp/report-${Random.secure().nextInt(1 << 32)}',
  );
  try {
    await dir.create(recursive: true);
    final file = File('${dir.path}/3dotz-error-report.txt');
    await file.writeAsString(text, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'text/plain')],
        subject: '3dotz Scanner error report',
        sharePositionOrigin: origin,
      ),
    );
  } finally {
    try {
      await dir.delete(recursive: true);
    } on FileSystemException catch (e) {
      SafeLogger.event('report_cleanup_failed', errorType: e);
    }
  }
}
