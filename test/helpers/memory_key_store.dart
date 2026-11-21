import 'package:cryptography/cryptography.dart';
import 'package:scanner/core/security/aes_gcm_encryption_service.dart';
import 'package:scanner/core/security/key_store.dart';
import 'package:scanner/core/security/key_wrapper.dart';

class MemoryKeyStore implements KeyStore {
  SecretKey? _key;

  @override
  Future<SecretKey> masterKey() async =>
      _key ??= await AesGcm.with256bits().newSecretKey();

  @override
  void clearMemory() {}

  @override
  Future<void> wipe() async => _key = null;
}

/// Encryption service with an independent in-memory master key.
AesGcmEncryptionService testEncryption({int? chunkSize}) =>
    AesGcmEncryptionService(
      SoftwareKeyWrapper(MemoryKeyStore()),
      chunkSize: chunkSize,
    );
