import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'key_store.dart';

/// Derives the SQLCipher key for the index database from the device master
/// key (ADR-0001: "the DB key is derived through the KEK").
///
/// HKDF-SHA256 with a fixed, versioned label keeps the database key separate
/// from the key that wraps file DEKs: neither can be computed from the other.
class DbKeyDerivation {
  const DbKeyDerivation(this._keyStore);

  final KeyStore _keyStore;

  static final _info = utf8.encode('3dz-index-db-v1');

  /// HKDF's "no salt" written out: RFC 5869 defines an absent salt as
  /// HashLen zero bytes. An empty list would mean the same, but Android's
  /// native HMAC (javax.crypto SecretKeySpec) rejects an empty key, which
  /// crashed the app at startup. Both give the same HMAC key (zero-padded
  /// to the block size), so keys derived before this change still match.
  static final _salt = Uint8List(32);

  /// 32 raw key bytes in a fresh, writable buffer, so the caller can zero it
  /// after use. The caller must not log or persist them.
  Future<Uint8List> deriveKey() async {
    final kek = await _keyStore.masterKey();
    final derived = await Hkdf(
      hmac: Hmac.sha256(),
      outputLength: 32,
    ).deriveKey(secretKey: kek, info: _info, nonce: _salt);
    return Uint8List.fromList(await derived.extractBytes());
  }

  /// SQLCipher raw-key PRAGMA value (`x'<64 hex>'`), which skips SQLCipher's
  /// own PBKDF2 because the input is already a uniformly random key.
  static String pragmaValue(List<int> key) {
    final hex = key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return "\"x'$hex'\"";
  }
}
