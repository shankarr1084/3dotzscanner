import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/logging/safe_logger.dart';
import '../../core/security/key_store.dart';

/// Tiny persistent flag store for the wipe marker (Keychain / Keystore in
/// production, in-memory in tests).
abstract interface class MarkerStore {
  Future<bool> isSet();
  Future<void> set();
  Future<void> clear();
}

class SecureMarkerStore implements MarkerStore {
  const SecureMarkerStore([
    this._storage = const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    ),
  ]);

  final FlutterSecureStorage _storage;
  static const _key = 'scanner.wipe_pending.v1';

  @override
  Future<bool> isSet() async => await _storage.read(key: _key) != null;
  @override
  Future<void> set() => _storage.write(key: _key, value: '1');
  @override
  Future<void> clear() => _storage.delete(key: _key);
}

/// "Erase all data": crypto-shredding first, then file deletion.
///
/// 1. A marker is persisted, so an interrupted wipe resumes at next launch.
/// 2. The master key is deleted. From here on every page blob and the
///    SQLCipher index are undecryptable, even if file deletion fails.
/// 3. The running session is shut down (database closed, OCR stopped).
/// 4. App data and cache directories are emptied.
/// 5. The marker is cleared.
class PanicWipe {
  PanicWipe({
    required KeyStore keyStore,
    required MarkerStore marker,
    required List<Directory> dataDirs,
    Future<void> Function()? closeSession,
  }) : _keyStore = keyStore,
       _marker = marker,
       _dirs = dataDirs,
       _closeSession = closeSession;

  final KeyStore _keyStore;
  final MarkerStore _marker;
  final List<Directory> _dirs;
  final Future<void> Function()? _closeSession;

  Future<void> wipe() async {
    await _marker.set();
    await _keyStore.wipe();
    try {
      await _closeSession?.call();
    } on Object catch (e) {
      SafeLogger.event('wipe_close_failed', errorType: e);
    }
    await _emptyDirs();
    await _marker.clear();
    SafeLogger.event('wipe_completed');
  }

  /// Call at startup before opening anything: finishes a wipe that was
  /// interrupted (app killed, crash). Returns true if one was pending.
  Future<bool> finishPending() async {
    if (!await _marker.isSet()) return false;
    await _keyStore.wipe(); // in case the crash came before step 2
    await _emptyDirs();
    await _marker.clear();
    SafeLogger.event('wipe_resumed');
    return true;
  }

  Future<void> _emptyDirs() async {
    for (final dir in _dirs) {
      if (!await dir.exists()) continue;
      await for (final e in dir.list(followLinks: false)) {
        try {
          await e.delete(recursive: true);
        } on FileSystemException catch (err) {
          // The key is already gone, so what remains is unreadable.
          SafeLogger.event('wipe_delete_failed', errorType: err);
        }
      }
    }
  }
}
