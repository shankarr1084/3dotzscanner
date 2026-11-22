import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// Password-protected backup file (.3dzbak), version 1.
///
/// ```
/// header (plaintext, authenticated as AAD of every chunk):
///   "3DZB" | version u8 = 1 | kdf u8 = 1 (Argon2id)
///   | memory KiB u32 | iterations u32 | parallelism u8
///   | salt[16] | noncePrefix[8] | chunkSize u32          (43 bytes)
/// chunks, until the one marked final:
///   length u32 | AES-256-GCM(ciphertext || tag[16])
///   nonce = noncePrefix || index u32,  AAD = header || index u32 || final u8
/// ```
/// The plaintext is a record stream: type u8 | length u32 | payload.
/// Changing the header (e.g. weaker KDF settings), reordering, dropping or
/// truncating chunks, or appending data all fail authentication.
abstract final class BackupFormat {
  static const magic = [0x33, 0x44, 0x5A, 0x42]; // "3DZB"
  static const version = 1;
  static const kdfArgon2id = 1;
  static const headerLength = 43;
  static const defaultChunkSize = 64 * 1024;
  static const tagLength = 16;
  static const fileExtension = '3dzbak';
  static const minPasswordLength = 8;

  /// OWASP minimum for Argon2id: 19 MiB, 2 passes, 1 lane.
  static const defaultKdf = KdfParams(
    memoryKiB: 19456,
    iterations: 2,
    parallelism: 1,
  );

  /// Refuse absurd parameters from a crafted file (memory exhaustion).
  static const maxMemoryKiB = 256 * 1024;
  static const maxIterations = 20;
}

class KdfParams {
  const KdfParams({
    required this.memoryKiB,
    required this.iterations,
    required this.parallelism,
  });
  final int memoryKiB, iterations, parallelism;
}

enum BackupRecordType {
  manifest(1),
  blob(2),
  end(0xFF);

  const BackupRecordType(this.code);
  final int code;
}

class BackupRecord {
  const BackupRecord(this.type, this.payload);
  final BackupRecordType type;
  final Uint8List payload;
}

/// Wrong password, or the file was modified or damaged (GCM can't tell
/// these apart, by design).
class BackupAuthException implements Exception {
  const BackupAuthException();
  @override
  String toString() => 'BackupAuthException';
}

/// Not a backup file, unsupported version, or structurally broken.
class BackupFormatException implements Exception {
  const BackupFormatException(this.message);
  final String message;
  @override
  String toString() => 'BackupFormatException: $message';
}

/// Derives the 256-bit file key from [password] off the UI isolate (Argon2id
/// takes seconds by design).
Future<List<int>> deriveBackupKey(
  String password,
  List<int> salt,
  KdfParams kdf,
) => Isolate.run(() async {
  final key = await DartArgon2id(
    memory: kdf.memoryKiB,
    iterations: kdf.iterations,
    parallelism: kdf.parallelism,
    hashLength: 32,
  ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
  return key.extractBytes();
});

/// Streams records into an encrypted backup file.
class BackupWriter {
  BackupWriter._(
    this._out,
    this._key,
    this._header,
    this._prefix,
    this._chunkSize,
  );

  /// Creates the header with a fresh salt and nonce prefix, derives the key
  /// and writes the header to [out].
  static Future<BackupWriter> create(
    IOSink out,
    String password, {
    KdfParams kdf = BackupFormat.defaultKdf,
    int chunkSize = BackupFormat.defaultChunkSize,
    Random? random,
  }) async {
    final rnd = random ?? Random.secure();
    List<int> bytes(int n) => List.generate(n, (_) => rnd.nextInt(256));
    final salt = bytes(16), prefix = bytes(8);
    final header = BytesBuilder()
      ..add(BackupFormat.magic)
      ..addByte(BackupFormat.version)
      ..addByte(BackupFormat.kdfArgon2id)
      ..add(_u32(kdf.memoryKiB))
      ..add(_u32(kdf.iterations))
      ..addByte(kdf.parallelism)
      ..add(salt)
      ..add(prefix)
      ..add(_u32(chunkSize));
    final h = header.toBytes();
    assert(h.length == BackupFormat.headerLength);
    final key = SecretKey(await deriveBackupKey(password, salt, kdf));
    out.add(h);
    return BackupWriter._(out, key, h, Uint8List.fromList(prefix), chunkSize);
  }

  final IOSink _out;
  final SecretKey _key;
  final Uint8List _header, _prefix;
  final int _chunkSize;
  final _aes = AesGcm.with256bits();
  final _buffer = BytesBuilder(copy: false);
  int _index = 0;
  bool _closed = false;

  Future<void> add(BackupRecordType type, List<int> payload) async {
    if (_closed) throw StateError('closed');
    _buffer
      ..addByte(type.code)
      ..add(_u32(payload.length))
      ..add(payload);
    while (_buffer.length >= _chunkSize) {
      final all = _buffer.takeBytes();
      await _writeChunk(
        Uint8List.sublistView(all, 0, _chunkSize),
        isFinal: false,
      );
      _buffer.add(Uint8List.sublistView(all, _chunkSize));
    }
  }

  /// Writes the end record and the final chunk, then flushes.
  Future<void> close() async {
    await add(BackupRecordType.end, const []);
    _closed = true;
    await _writeChunk(_buffer.takeBytes(), isFinal: true);
    await _out.flush();
  }

  Future<void> _writeChunk(Uint8List plain, {required bool isFinal}) async {
    final box = await _aes.encrypt(
      plain,
      secretKey: _key,
      nonce: _nonce(_prefix, _index),
      aad: _aad(_header, _index, isFinal),
    );
    _out
      ..add(_u32(box.cipherText.length + BackupFormat.tagLength))
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    _index++;
  }
}

/// Reads and authenticates a backup file chunk by chunk.
class BackupReader {
  BackupReader._(
    this._file,
    this._key,
    this._header,
    this._prefix,
    this._chunkSize,
  );

  /// Parses the header and derives the key. Throws [BackupFormatException]
  /// for files that aren't backups (before spending time on the KDF).
  static Future<BackupReader> open(
    RandomAccessFile file,
    String password,
  ) async {
    final h = await file.read(BackupFormat.headerLength);
    if (h.length != BackupFormat.headerLength ||
        !_startsWith(h, BackupFormat.magic)) {
      throw const BackupFormatException('not a 3dotz backup');
    }
    final d = ByteData.sublistView(h);
    if (h[4] != BackupFormat.version) {
      throw const BackupFormatException('unsupported backup version');
    }
    if (h[5] != BackupFormat.kdfArgon2id) {
      throw const BackupFormatException('unsupported key derivation');
    }
    final kdf = KdfParams(
      memoryKiB: d.getUint32(6),
      iterations: d.getUint32(10),
      parallelism: h[14],
    );
    if (kdf.memoryKiB < 8 ||
        kdf.memoryKiB > BackupFormat.maxMemoryKiB ||
        kdf.iterations < 1 ||
        kdf.iterations > BackupFormat.maxIterations ||
        kdf.parallelism < 1 ||
        kdf.parallelism > 8) {
      throw const BackupFormatException('invalid key derivation settings');
    }
    final salt = h.sublist(15, 31);
    final prefix = h.sublist(31, 39);
    final chunkSize = d.getUint32(39);
    if (chunkSize < 1024 || chunkSize > 4 * 1024 * 1024) {
      throw const BackupFormatException('invalid chunk size');
    }
    final key = SecretKey(await deriveBackupKey(password, salt, kdf));
    return BackupReader._(file, key, h, prefix, chunkSize);
  }

  final RandomAccessFile _file;
  final SecretKey _key;
  final Uint8List _header, _prefix;
  final int _chunkSize;
  final _aes = AesGcm.with256bits();

  /// Decrypted records in order, ending with [BackupRecordType.end].
  Stream<BackupRecord> records() async* {
    final pending = BytesBuilder(copy: false);
    var index = 0;
    var sawEnd = false;
    while (true) {
      final lenBytes = await _file.read(4);
      if (lenBytes.isEmpty) {
        throw const BackupFormatException('file is truncated');
      }
      if (lenBytes.length != 4) {
        throw const BackupFormatException('file is truncated');
      }
      final len = ByteData.sublistView(lenBytes).getUint32(0);
      if (len < BackupFormat.tagLength ||
          len > _chunkSize + BackupFormat.tagLength) {
        throw const BackupAuthException();
      }
      final chunk = await _file.read(len);
      if (chunk.length != len) {
        throw const BackupFormatException('file is truncated');
      }
      // The final flag isn't stored; the last chunk in the file must be the
      // one encrypted as final. A file cut at a chunk boundary ends on a
      // non-final chunk, and appended data pushes the real final chunk off
      // the end: both fail authentication.
      final atEof = await _file.position() == await _file.length();
      final plain = await _decrypt(chunk, index, isFinal: atEof);
      index++;
      pending.add(plain);
      // Emit complete records.
      var data = pending.takeBytes();
      var off = 0;
      while (data.length - off >= 5) {
        final type = data[off];
        final size = ByteData.sublistView(data, off + 1, off + 5).getUint32(0);
        if (data.length - off - 5 < size) break;
        final recordType = BackupRecordType.values
            .where((t) => t.code == type)
            .firstOrNull;
        if (recordType == null || sawEnd) {
          throw const BackupFormatException('unexpected record');
        }
        yield BackupRecord(
          recordType,
          Uint8List.fromList(
            Uint8List.sublistView(data, off + 5, off + 5 + size),
          ),
        );
        if (recordType == BackupRecordType.end) sawEnd = true;
        off += 5 + size;
      }
      data = Uint8List.sublistView(data, off);
      pending.add(data);
      if (atEof) {
        if (!sawEnd || pending.length != 0) {
          throw const BackupFormatException('incomplete backup');
        }
        return;
      }
    }
  }

  Future<Uint8List> _decrypt(
    Uint8List chunk,
    int index, {
    required bool isFinal,
  }) async {
    final macStart = chunk.length - BackupFormat.tagLength;
    try {
      final plain = await _aes.decrypt(
        SecretBox(
          Uint8List.sublistView(chunk, 0, macStart),
          nonce: _nonce(_prefix, index),
          mac: Mac(Uint8List.sublistView(chunk, macStart)),
        ),
        secretKey: _key,
        aad: _aad(_header, index, isFinal),
      );
      return Uint8List.fromList(plain);
    } on SecretBoxAuthenticationError {
      throw const BackupAuthException();
    }
  }
}

// ---- helpers ---------------------------------------------------------------

Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);

List<int> _nonce(Uint8List prefix, int index) => [...prefix, ..._u32(index)];

List<int> _aad(Uint8List header, int index, bool isFinal) => [
  ...header,
  ..._u32(index),
  if (isFinal) 1 else 0,
];

bool _startsWith(List<int> data, List<int> prefix) {
  for (var i = 0; i < prefix.length; i++) {
    if (data[i] != prefix[i]) return false;
  }
  return true;
}
