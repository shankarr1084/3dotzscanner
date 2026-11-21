import 'package:cryptography/cryptography.dart';

/// The master key exists but cannot be read (OS key invalidated, keychain
/// locked before first unlock, storage corrupted), or it is missing while
/// encrypted documents still exist. Callers must NOT respond by creating a new
/// key: that would silently orphan every existing document.
class KeyUnavailableException implements Exception {
  const KeyUnavailableException(this.message);
  final String message;

  @override
  String toString() => 'KeyUnavailableException: $message';
}

/// Source of the key-encryption key (KEK). Implementations must persist the
/// key only in hardware/OS-protected storage and never log it.
abstract interface class KeyStore {
  /// Returns the existing 256-bit master key, creating it on first use.
  /// Throws [KeyUnavailableException] instead of replacing an unreadable key.
  Future<SecretKey> masterKey();

  /// Drops any in-memory copy (call when the app is backgrounded).
  void clearMemory();

  /// Irreversibly deletes the master key. Every document becomes
  /// unrecoverable (crypto-shredding / "wipe all data").
  Future<void> wipe();
}
