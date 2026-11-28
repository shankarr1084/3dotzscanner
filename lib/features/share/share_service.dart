import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:share_plus/share_plus.dart';

import '../../core/logging/safe_logger.dart';
import '../../data/document_repository.dart';

/// [origin] is the global rect of the control that started the share. iPad
/// requires it to anchor the share popover; iPhone and Android ignore it.
typedef Sharer =
    Future<void> Function(List<File> files, String mimeType, Rect? origin);

/// Decrypt on the fly -> hand to the OS share sheet -> delete.
///
/// Two plaintext copies have to be managed:
/// 1. Ours, in [tempDir] (app-private cache, random subfolder). Deleted in
///    `finally` as soon as the share call returns or fails.
/// 2. Platform copies in [platformShareDirs]. On Android, share_plus copies the
///    file into `<cacheDir>/share_plus/` and exposes *that* copy through its
///    FileProvider. The receiving app may still be reading it after the share
///    call returns, so it is purged when the user comes back to the app
///    ([onAppResumed]), after [platformCopyTtl], and at every startup ([purge]).
class ShareService {
  ShareService({
    required DocumentRepository repository,
    required Directory tempDir,
    List<Directory> platformShareDirs = const [],
    Sharer? sharer,
    this.platformCopyTtl = const Duration(minutes: 2),
  }) : _repo = repository,
       _tempDir = tempDir,
       _platformDirs = platformShareDirs,
       _sharer = sharer ?? _defaultSharer;

  final DocumentRepository _repo;
  final Directory _tempDir;
  final List<Directory> _platformDirs;
  final Sharer _sharer;
  final Duration platformCopyTtl;

  int _inFlight = 0;
  Timer? _ttlTimer;

  static Future<void> _defaultSharer(
    List<File> files,
    String mimeType,
    Rect? origin,
  ) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [for (final f in files) XFile(f.path, mimeType: mimeType)],
        sharePositionOrigin: origin,
      ),
    );
  }

  /// Shares document [id] as [fileName]. The name is user-visible in the
  /// receiving app; it is sanitised and placed in a random folder.
  Future<void> share(
    String id, {
    required String fileName,
    String mimeType = 'application/pdf',
    Rect? origin,
  }) => _shareVia(
    fileName,
    mimeType,
    origin,
    (plain) => _repo.decryptToFile(id, plain),
  );

  /// Shares several encrypted blobs at once (e.g. every page as an image),
  /// with the same cleanup as [share]. File names are made unique.
  Future<void> shareMany(
    List<({String id, String fileName})> items, {
    required String mimeType,
    Rect? origin,
  }) async {
    if (items.isEmpty) return;
    final dir = Directory('${_tempDir.path}/${_randomName()}');
    await dir.create(recursive: true);
    _inFlight++;
    try {
      final used = <String>{};
      final files = <File>[];
      for (final item in items) {
        var name = sanitizeFileName(item.fileName);
        for (var n = 2; !used.add(name); n++) {
          name = sanitizeFileName('$n-${item.fileName}');
        }
        final plain = File('${dir.path}/$name');
        await _repo.decryptToFile(item.id, plain);
        files.add(plain);
      }
      await _sharer(files, mimeType, origin);
    } finally {
      _inFlight--;
      await _deleteQuietly(dir);
      _scheduleTtlPurge();
    }
  }

  /// Shares in-memory [bytes] (e.g. a freshly built PDF) as [fileName], with
  /// the same temp-file cleanup as [share].
  Future<void> shareBytes(
    Uint8List bytes, {
    required String fileName,
    String mimeType = 'application/pdf',
    Rect? origin,
  }) => _shareVia(
    fileName,
    mimeType,
    origin,
    (plain) => plain.writeAsBytes(bytes, flush: true),
  );

  /// Shares a file that [write] creates directly in the temp folder (e.g. a
  /// large backup streamed to disk), with the same cleanup as [share].
  Future<void> shareWritten({
    required String fileName,
    required String mimeType,
    required Future<void> Function(File file) write,
    Rect? origin,
  }) => _shareVia(fileName, mimeType, origin, write);

  Future<void> _shareVia(
    String fileName,
    String mimeType,
    Rect? origin,
    Future<void> Function(File plain) write,
  ) async {
    final dir = Directory('${_tempDir.path}/${_randomName()}');
    await dir.create(recursive: true);
    final plain = File('${dir.path}/${sanitizeFileName(fileName)}');
    _inFlight++;
    try {
      await write(plain);
      await _sharer([plain], mimeType, origin);
    } finally {
      _inFlight--;
      await _deleteQuietly(dir);
      _scheduleTtlPurge();
    }
  }

  void _scheduleTtlPurge() {
    _ttlTimer?.cancel();
    _ttlTimer = Timer(platformCopyTtl, () => unawaited(_purgeIfIdle()));
  }

  /// Call on AppLifecycleState.resumed.
  Future<void> onAppResumed() => _purgeIfIdle();

  /// Deletes every leftover plaintext file. Call at startup (nothing can be in
  /// flight then), e.g. after a crash or kill during a share.
  Future<void> purge() async {
    for (final d in [_tempDir, ..._platformDirs]) {
      if (!await d.exists()) continue;
      await for (final e in d.list()) {
        await _deleteQuietly(e);
      }
    }
  }

  void dispose() => _ttlTimer?.cancel();

  Future<void> _purgeIfIdle() async {
    if (_inFlight == 0) await purge();
  }

  static Future<void> _deleteQuietly(FileSystemEntity e) async {
    try {
      if (await e.exists()) await e.delete(recursive: true);
    } on FileSystemException catch (err) {
      SafeLogger.event('share_cleanup_failed', errorType: err);
    }
  }

  static String sanitizeFileName(String name) {
    var cleaned = name
        .replaceAll(RegExp(r'[\x00-\x1F\x7F/\\:*?"<>|]'), '_')
        .replaceAll(RegExp(r'^\.+'), '')
        .trim();
    if (cleaned.length > 100) cleaned = cleaned.substring(cleaned.length - 100);
    return cleaned.isEmpty ? 'document.pdf' : cleaned;
  }

  static String _randomName() {
    final r = Random.secure();
    return List.generate(
      12,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}
