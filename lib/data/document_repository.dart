import 'dart:io';
import 'dart:typed_data';

import '../core/security/encryption_service.dart';
import '../core/util/ids.dart';

/// Encrypted blob storage, one `<id>.3dz` file per page or document.
/// Plaintext never touches disk through this class except via [decryptToFile],
/// which is meant for the share flow only.
class DocumentRepository {
  DocumentRepository({
    required Directory root,
    required EncryptionService encryption,
  }) : _root = root,
       _enc = encryption;

  final Directory _root;
  final EncryptionService _enc;
  static const _ext = '.3dz';

  /// Saves [bytes] (e.g. a JPEG page or PDF) encrypted; returns the new id.
  Future<String> save(Uint8List bytes) async {
    await _root.create(recursive: true);
    final id = newId();
    final blob = await _enc.encryptBytes(bytes);
    final tmp = File('${_root.path}/$id.tmp');
    try {
      await tmp.writeAsBytes(blob, flush: true);
      await tmp.rename(_path(id));
    } catch (_) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
    return id;
  }

  Future<Uint8List> read(String id) async =>
      _enc.decryptBytes(await _file(id).readAsBytes());

  /// Decrypts into [destination]. Caller owns deletion of the plaintext file.
  Future<void> decryptToFile(String id, File destination) =>
      _enc.decryptFile(source: _file(id), destination: destination);

  Future<void> delete(String id) async {
    final f = _file(id);
    if (await f.exists()) await f.delete();
  }

  /// Size of the encrypted blob on disk, in bytes (0 if missing).
  Future<int> sizeOf(String id) async {
    final f = _file(id);
    return await f.exists() ? f.length() : 0;
  }

  Future<List<String>> listIds() async {
    final ids = <String>[];
    if (!await _root.exists()) return ids;
    await for (final e in _root.list()) {
      final name = e.uri.pathSegments.last;
      if (e is File && name.endsWith(_ext)) {
        ids.add(name.substring(0, name.length - _ext.length));
      }
    }
    return ids;
  }

  /// True if any encrypted document exists. Used to refuse silently creating a
  /// new master key when the old one is lost (see SecureKeyStore).
  Future<bool> hasAny() async => (await listIds()).isNotEmpty;

  File _file(String id) => File(_path(id));

  String _path(String id) {
    // Ids are generated internally; reject anything else (path traversal).
    if (!isValidId(id)) throw ArgumentError.value(id, 'id');
    return '${_root.path}/$id$_ext';
  }
}
