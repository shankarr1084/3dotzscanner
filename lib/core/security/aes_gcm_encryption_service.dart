import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'encryption_service.dart';
import 'key_wrapper.dart';
import 'secure_file_format.dart';

/// Envelope encryption: a random per-file DEK encrypts the data in 64 KiB
/// AES-256-GCM chunks; the DEK is wrapped by the device key via [KeyWrapper].
///
/// Uses the platform's native AES-GCM on device (cryptography_flutter
/// registers itself automatically) and pure Dart in unit tests.
class AesGcmEncryptionService implements EncryptionService {
  AesGcmEncryptionService(this._wrapper, {int? chunkSize})
    : _chunkSize = chunkSize ?? SecureFileHeader.defaultChunkSize;

  final KeyWrapper _wrapper;
  final int _chunkSize;
  final AesGcm _aes = AesGcm.with256bits();
  final Random _random = Random.secure();

  // ---- public API --------------------------------------------------------

  @override
  Future<Uint8List> encryptBytes(Uint8List plaintext) async {
    final sink = _BytesSink();
    await _encrypt(_BytesSource(plaintext), sink);
    return sink.takeBytes();
  }

  @override
  Future<Uint8List> decryptBytes(Uint8List ciphertext) async {
    final sink = _BytesSink();
    await _decrypt(_BytesSource(ciphertext), sink);
    return sink.takeBytes();
  }

  @override
  Future<void> encryptFile({required File source, required File destination}) =>
      _viaFiles(source, destination, _encrypt);

  @override
  Future<void> decryptFile({required File source, required File destination}) =>
      _viaFiles(source, destination, _decrypt);

  // ---- core --------------------------------------------------------------

  Future<void> _encrypt(_Source src, _Sink sink) async {
    final dek = await _aes.newSecretKey();
    final header = SecureFileHeader(
      chunkSize: _chunkSize,
      noncePrefix: _randomBytes(SecureFileHeader.noncePrefixLength),
      wrappedDek: await _wrapper.wrap(await dek.extractBytes()),
    );
    final headerBytes = header.encode();
    await sink.add(headerBytes);

    final total = await src.length();
    final count = max(1, (total + _chunkSize - 1) ~/ _chunkSize);
    if (count > 0xFFFFFFFF) {
      throw StateError('File too large for chunk counter');
    }
    for (var i = 0; i < count; i++) {
      final offset = i * _chunkSize;
      final plain = await src.read(offset, min(_chunkSize, total - offset));
      final box = await _aes.encrypt(
        plain,
        secretKey: dek,
        nonce: _chunkNonce(header.noncePrefix, i),
        aad: _chunkAad(headerBytes, i, isFinal: i == count - 1),
      );
      await sink.add(_concat(box.cipherText, box.mac.bytes));
    }
  }

  Future<void> _decrypt(_Source src, _Sink sink) async {
    final total = await src.length();
    if (total < SecureFileHeader.fixedLength) {
      throw const DecryptionException('File too short');
    }
    final fixed = await src.read(0, SecureFileHeader.fixedLength);
    final headerLen = SecureFileHeader.totalLengthFromFixed(fixed);
    if (total < headerLen) throw const DecryptionException('File too short');
    final headerBytes = await src.read(0, headerLen);
    final header = SecureFileHeader.decode(headerBytes);

    final dek = SecretKey(await _wrapper.unwrap(header.wrappedDek));

    final bodyLen = total - headerLen;
    final record = header.chunkSize + SecureFileHeader.tagLength;
    if (bodyLen < SecureFileHeader.tagLength) {
      throw const DecryptionException('Truncated file');
    }
    final count = (bodyLen + record - 1) ~/ record;
    for (var i = 0; i < count; i++) {
      final offset = i * record;
      final len = min(record, bodyLen - offset);
      if (len < SecureFileHeader.tagLength) {
        throw const DecryptionException('Truncated file');
      }
      final blob = await src.read(headerLen + offset, len);
      final cipherLen = len - SecureFileHeader.tagLength;
      try {
        final plain = await _aes.decrypt(
          SecretBox(
            blob.sublist(0, cipherLen),
            nonce: _chunkNonce(header.noncePrefix, i),
            mac: Mac(blob.sublist(cipherLen)),
          ),
          secretKey: dek,
          aad: _chunkAad(headerBytes, i, isFinal: i == count - 1),
        );
        await sink.add(Uint8List.fromList(plain));
      } on SecretBoxAuthenticationError {
        throw const DecryptionException('Authentication failed');
      }
    }
  }

  // ---- helpers -----------------------------------------------------------

  static Uint8List _concat(List<int> a, List<int> b) =>
      Uint8List(a.length + b.length)
        ..setRange(0, a.length, a)
        ..setRange(a.length, a.length + b.length, b);

  Uint8List _randomBytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));

  static Uint8List _chunkNonce(Uint8List prefix, int counter) {
    final nonce = Uint8List(SecureFileHeader.nonceLength)
      ..setRange(0, prefix.length, prefix);
    ByteData.sublistView(nonce).setUint32(prefix.length, counter);
    return nonce;
  }

  static Uint8List _chunkAad(
    Uint8List header,
    int counter, {
    required bool isFinal,
  }) {
    final aad = Uint8List(header.length + 5)
      ..setRange(0, header.length, header);
    ByteData.sublistView(aad).setUint32(header.length, counter);
    aad[header.length + 4] = isFinal ? 1 : 0;
    return aad;
  }

  /// Runs [op] file-to-file via a temp file; the destination only appears on
  /// success and a failed run leaves no plaintext/ciphertext fragments behind.
  Future<void> _viaFiles(
    File source,
    File destination,
    Future<void> Function(_Source, _Sink) op,
  ) async {
    if (source.absolute.path == destination.absolute.path) {
      throw ArgumentError('source and destination must differ');
    }
    final tmp = File('${destination.path}.${_random.nextInt(1 << 32)}.tmp');
    final input = await source.open();
    final output = _FileSink(tmp.openWrite());
    try {
      await op(_FileSource(input), output);
      await output.close();
      await tmp.rename(destination.path);
    } catch (_) {
      await output.close().catchError((_) {});
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    } finally {
      await input.close();
    }
  }
}

// ---- I/O adapters --------------------------------------------------------

abstract class _Source {
  Future<int> length();
  Future<Uint8List> read(int offset, int length);
}

abstract class _Sink {
  Future<void> add(Uint8List bytes);
}

class _BytesSource implements _Source {
  _BytesSource(this._bytes);
  final Uint8List _bytes;

  @override
  Future<int> length() async => _bytes.length;

  @override
  Future<Uint8List> read(int offset, int length) async =>
      Uint8List.sublistView(_bytes, offset, offset + length);
}

class _BytesSink implements _Sink {
  final _builder = BytesBuilder(copy: false);

  @override
  Future<void> add(Uint8List bytes) async => _builder.add(bytes);

  Uint8List takeBytes() => _builder.takeBytes();
}

class _FileSource implements _Source {
  _FileSource(this._file);
  final RandomAccessFile _file;

  @override
  Future<int> length() => _file.length();

  @override
  Future<Uint8List> read(int offset, int length) async {
    await _file.setPosition(offset);
    final data = await _file.read(length);
    if (data.length != length) {
      throw const DecryptionException('Unexpected end of file');
    }
    return data;
  }
}

class _FileSink implements _Sink {
  _FileSink(this._sink);
  final IOSink _sink;
  bool _closed = false;

  @override
  Future<void> add(Uint8List bytes) async => _sink.add(bytes);

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _sink.close();
  }
}
