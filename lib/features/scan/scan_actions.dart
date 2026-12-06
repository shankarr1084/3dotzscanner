import 'dart:typed_data';

import 'package:cunning_document_scanner/cunning_document_scanner.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/router.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/security/key_store.dart';
import '../editor/route_page_editor.dart';
import '../lock/app_lock.dart';
import 'scan_flow.dart';

enum ScanSource { camera, gallery }

/// Capture -> edit each page -> save encrypted. Returns the saved page blob
/// ids (empty if cancelled). Errors are reported with a snackbar.
Future<List<String>> runScan(
  BuildContext context,
  WidgetRef ref,
  ScanSource source,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final inner = switch (source) {
    ScanSource.camera => ref.read(cameraCaptureProvider),
    ScanSource.gallery => ref.read(galleryCaptureProvider),
  };
  final counting = CountingCapture(
    _UnlockedCapture(inner, ref.read(appLockProvider)),
  );
  try {
    return await ScanFlow(
      capture: counting,
      editor: RoutePageEditor(
        ref.read(routerProvider),
        pageCount: () => counting.count,
      ),
      repository: ref.read(documentRepositoryProvider),
    ).run();
  } on CunningDocumentScannerException catch (e, s) {
    SafeLogger.event('scan_failed', errorType: e, stack: s);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          e.code == 'permission_denied' || e.message.contains('opening camera')
              ? 'Camera access is needed to scan. Allow it in Settings.'
              : 'The scanner could not start.',
        ),
      ),
    );
  } on KeyUnavailableException {
    messenger.showSnackBar(
      const SnackBar(content: Text('Encryption key unavailable. Try again.')),
    );
  } on Exception catch (e, s) {
    SafeLogger.event('scan_failed', errorType: e, stack: s);
    messenger.showSnackBar(
      const SnackBar(content: Text('Scanning failed. Please try again.')),
    );
  }
  return const [];
}

/// The native scanner sends the app to the background; don't auto-lock then.
class _UnlockedCapture implements PageCapture {
  _UnlockedCapture(this._inner, this._lock);
  final PageCapture _inner;
  final AppLockController _lock;

  @override
  Future<List<Uint8List>?> capture() => _lock.whileSuspended(_inner.capture);
}
