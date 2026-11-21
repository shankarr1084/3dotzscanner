import 'dart:typed_data';

import 'encryption_service.dart';

/// On-disk layout (big-endian):
///
///   magic "3DZS" (4) | version (1) | chunkSize u32 (4) | noncePrefix (8) |
///   wrappedDekLen u16 (2) | wrappedDek (n)
///   then chunk records: AES-GCM ciphertext || 16-byte tag, each chunkSize+16
///   bytes except the last.
///
/// wrappedDek is opaque here; its layout belongs to the KeyWrapper.
/// Every chunk is authenticated with AAD = header || counter u32 || finalFlag,
/// which binds chunks to this file, their position, and the end-of-file marker.
class SecureFileHeader {
  SecureFileHeader({
    required this.chunkSize,
    required this.noncePrefix,
    required this.wrappedDek,
  });

  static const version = 1;
  static const tagLength = 16;
  static const nonceLength = 12;
  static const noncePrefixLength = 8;
  static const defaultChunkSize = 64 * 1024;
  static const minWrappedDekLength = 32;
  static const maxWrappedDekLength = 1024;
  static const _magic = [0x33, 0x44, 0x5A, 0x53]; // "3DZS"
  static const _fixedLength = 4 + 1 + 4 + 8 + 2;

  final int chunkSize;
  final Uint8List noncePrefix;
  final Uint8List wrappedDek;

  int get encodedLength => _fixedLength + wrappedDek.length;

  Uint8List encode() {
    final out = Uint8List(encodedLength);
    final data = ByteData.sublistView(out);
    out.setRange(0, 4, _magic);
    out[4] = version;
    data.setUint32(5, chunkSize);
    out.setRange(9, 17, noncePrefix);
    data.setUint16(17, wrappedDek.length);
    out.setRange(_fixedLength, out.length, wrappedDek);
    return out;
  }

  /// Parses and validates the header from the first bytes of [bytes].
  static SecureFileHeader decode(Uint8List bytes) {
    if (bytes.length < _fixedLength) {
      throw const DecryptionException('File too short');
    }
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != _magic[i]) {
        throw const DecryptionException('Not an encrypted scan file');
      }
    }
    if (bytes[4] != version) {
      throw const DecryptionException('Unsupported format version');
    }
    final data = ByteData.sublistView(bytes);
    final chunkSize = data.getUint32(5);
    if (chunkSize < 1024 || chunkSize > 16 * 1024 * 1024) {
      throw const DecryptionException('Invalid chunk size');
    }
    // Length depends on the KeyWrapper (software AES-GCM: 60 bytes; hardware
    // ECIES wrappers are larger), so only bound it.
    final dekLen = data.getUint16(17);
    if (dekLen < minWrappedDekLength ||
        dekLen > maxWrappedDekLength ||
        bytes.length < _fixedLength + dekLen) {
      throw const DecryptionException('Invalid key block');
    }
    return SecureFileHeader(
      chunkSize: chunkSize,
      noncePrefix: Uint8List.fromList(bytes.sublist(9, 17)),
      wrappedDek: Uint8List.fromList(
        bytes.sublist(_fixedLength, _fixedLength + dekLen),
      ),
    );
  }

  /// Length of the header for a buffer whose fixed part has been read.
  static int totalLengthFromFixed(Uint8List fixed) =>
      _fixedLength + ByteData.sublistView(fixed).getUint16(17);

  static int get fixedLength => _fixedLength;
}
