import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/logging/safe_logger.dart';
import '../../core/util/ids.dart';
import '../../data/document_repository.dart';
import '../../data/document_store.dart';
import '../../data/settings_repository.dart';
import 'backup_format.dart';

class RestoreResult {
  const RestoreResult({required this.added, required this.skipped});

  /// Documents restored.
  final int added;

  /// Documents already on this device (same id), left untouched.
  final int skipped;
}

/// Exports everything into one password-protected file and restores from
/// it. Plaintext exists only in memory, one page at a time.
class BackupService {
  BackupService({
    required DocumentStore store,
    required DocumentRepository blobs,
    required SettingsRepository settings,
  }) : _store = store,
       _blobs = blobs,
       _settings = settings;

  final DocumentStore _store;
  final DocumentRepository _blobs;
  final SettingsRepository _settings;

  static const manifestFormat = 1;

  /// Writes a backup of all documents (and the saved signature) to [out].
  /// [onProgress] receives 0..1. Returns the number of documents.
  Future<int> export(
    IOSink out,
    String password, {
    KdfParams kdf = BackupFormat.defaultKdf,
    void Function(double progress)? onProgress,
  }) async {
    if (password.length < BackupFormat.minPasswordLength) {
      throw ArgumentError('password too short');
    }
    final docs = await _store.backupManifest();
    final manifest = {
      'format': manifestFormat,
      'documents': docs,
      'signature': await _settings.read(SettingKeys.signature),
    };
    final blobIds = <String>[
      for (final d in docs)
        for (final p
            in (d['pages']! as List<Object?>).cast<Map<String, Object?>>()) ...[
          p['id']! as String,
          ?(p['thumbnailId'] as String?),
        ],
    ];

    onProgress?.call(0);
    final writer = await BackupWriter.create(out, password, kdf: kdf);
    await writer.add(
      BackupRecordType.manifest,
      utf8.encode(jsonEncode(manifest)),
    );
    for (final (i, id) in blobIds.indexed) {
      final bytes = await _blobs.read(id);
      await writer.add(BackupRecordType.blob, [...ascii.encode(id), ...bytes]);
      bytes.fillRange(0, bytes.length, 0);
      onProgress?.call((i + 1) / blobIds.length);
    }
    await writer.close();
    onProgress?.call(1);
    return docs.length;
  }

  /// Restores documents from [file]. Throws [BackupAuthException] for a
  /// wrong password or a damaged file, [BackupFormatException] for files
  /// that aren't 3dotz backups. On failure nothing is added.
  Future<RestoreResult> restore(
    File file,
    String password, {
    void Function(double progress)? onProgress,
  }) async {
    final raf = await file.open();
    final saved = <String, String>{}; // backup blob id -> new blob id
    try {
      final total = await raf.length();
      final reader = await BackupReader.open(raf, password);
      List<Map<String, Object?>>? docs;
      String? signature;
      var needed = <String>{};
      var skipped = 0;

      await for (final record in reader.records()) {
        switch (record.type) {
          case BackupRecordType.manifest:
            if (docs != null) {
              throw const BackupFormatException('two manifests');
            }
            final m = _parseManifest(record.payload);
            docs = m.docs;
            signature = m.signature;
            final existing = await _store.documentIds();
            final fresh = [
              for (final d in docs)
                if (!existing.contains(d['id'])) d,
            ];
            skipped = docs.length - fresh.length;
            needed = {
              for (final d in fresh)
                for (final p
                    in (d['pages']! as List<Object?>)
                        .cast<Map<String, Object?>>()) ...[
                  p['id']! as String,
                  ?(p['thumbnailId'] as String?),
                ],
            };
          case BackupRecordType.blob:
            if (docs == null) throw const BackupFormatException('blob first');
            if (record.payload.length < 32) {
              throw const BackupFormatException('bad blob record');
            }
            final id = ascii.decode(
              Uint8List.sublistView(record.payload, 0, 32),
            );
            if (!isValidId(id) || !needed.contains(id)) break;
            final bytes = Uint8List.sublistView(record.payload, 32);
            saved[id] = await _blobs.save(bytes);
            record.payload.fillRange(0, record.payload.length, 0);
          case BackupRecordType.end:
            break;
        }
        onProgress?.call((await raf.position()) / total);
      }
      if (docs == null) throw const BackupFormatException('no manifest');

      final int added;
      try {
        added = await _store.restoreDocuments(docs, saved);
      } on TypeError {
        // Authenticated but malformed (e.g. a future or hand-edited format).
        throw const BackupFormatException('unreadable manifest');
      }
      if (signature != null &&
          await _settings.read(SettingKeys.signature) == null) {
        await _settings.write(SettingKeys.signature, signature);
      }
      onProgress?.call(1);
      return RestoreResult(added: added, skipped: skipped);
    } catch (_) {
      for (final id in saved.values) {
        try {
          await _blobs.delete(id);
        } on Exception catch (e) {
          SafeLogger.event('restore_cleanup_failed', errorType: e);
        }
      }
      rethrow;
    } finally {
      await raf.close();
    }
  }

  static ({List<Map<String, Object?>> docs, String? signature}) _parseManifest(
    Uint8List payload,
  ) {
    try {
      final m = jsonDecode(utf8.decode(payload)) as Map<String, Object?>;
      if (m['format'] != manifestFormat) {
        throw const BackupFormatException('unsupported manifest');
      }
      final docs = (m['documents']! as List<Object?>)
          .cast<Map<String, Object?>>()
          .toList();
      return (docs: docs, signature: m['signature'] as String?);
    } on BackupFormatException {
      rethrow;
    } on Object {
      throw const BackupFormatException('unreadable manifest');
    }
  }
}
