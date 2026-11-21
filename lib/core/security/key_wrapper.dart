import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'encryption_service.dart';
import 'key_store.dart';

/// Wraps (encrypts) per-file data keys (DEKs) with the device master key.
///
/// Keeping this behind an interface lets a hardware-backed implementation
/// (non-exportable AES key in Android Keystore/StrongBox, Secure Enclave P-256
/// ECIES on iOS, called through Pigeon) replace [SoftwareKeyWrapper] without
/// touching the file format or the repository. See docs/ADR-0001.
abstract interface class KeyWrapper {
  Future<Uint8List> wrap(List<int> dek);

  /// Throws [DecryptionException] if [wrapped] was not produced by this
  /// device's master key or has been modified.
  Future<List<int>> unwrap(Uint8List wrapped);
}

/// Wraps DEKs with AES-256-GCM using a KEK loaded from [KeyStore].
/// Output: nonce (12) || ciphertext (32) || tag (16).
class SoftwareKeyWrapper implements KeyWrapper {
  SoftwareKeyWrapper(this._keyStore);

  final KeyStore _keyStore;
  final AesGcm _aes = AesGcm.with256bits();

  static final _aad = utf8.encode('3dz-dek-v1');
  static const _nonceLength = 12;
  static const _tagLength = 16;

  @override
  Future<Uint8List> wrap(List<int> dek) async {
    final kek = await _keyStore.masterKey();
    final nonce = _aes.newNonce();
    final box = await _aes.encrypt(
      dek,
      secretKey: kek,
      nonce: nonce,
      aad: _aad,
    );
    return Uint8List.fromList([...nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  @override
  Future<List<int>> unwrap(Uint8List wrapped) async {
    if (wrapped.length <= _nonceLength + _tagLength) {
      throw const DecryptionException('Invalid key block');
    }
    final kek = await _keyStore.masterKey();
    final macStart = wrapped.length - _tagLength;
    try {
      return await _aes.decrypt(
        SecretBox(
          wrapped.sublist(_nonceLength, macStart),
          nonce: wrapped.sublist(0, _nonceLength),
          mac: Mac(wrapped.sublist(macStart)),
        ),
        secretKey: kek,
        aad: _aad,
      );
    } on SecretBoxAuthenticationError {
      throw const DecryptionException('Key mismatch or corrupted key block');
    }
  }
}
