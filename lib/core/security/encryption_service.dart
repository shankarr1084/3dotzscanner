import 'dart:io';
import 'dart:typed_data';

/// Thrown when ciphertext is malformed, truncated, tampered with, or was
/// produced under a different key. Messages never contain key or plaintext data.
class DecryptionException implements Exception {
  const DecryptionException(this.message);
  final String message;

  @override
  String toString() => 'DecryptionException: $message';
}

/// Abstraction over at-rest encryption so the repository and share flow never
/// depend on a concrete cipher or key store.
abstract interface class EncryptionService {
  Future<Uint8List> encryptBytes(Uint8List plaintext);
  Future<Uint8List> decryptBytes(Uint8List ciphertext);

  /// Streams in fixed-size chunks; memory use does not grow with file size.
  /// Writes atomically (temp file + rename); no partial output is left on failure.
  Future<void> encryptFile({required File source, required File destination});
  Future<void> decryptFile({required File source, required File destination});
}
