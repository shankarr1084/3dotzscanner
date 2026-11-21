import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'key_store.dart';

/// KEK held in the iOS Keychain / Android Keystore-backed storage.
///
/// - iOS: `first_unlock_this_device`, so the key is never synced to iCloud
///   Keychain and never restored onto another device.
/// - Android: flutter_secure_storage 10 encrypts values with a key held in the
///   AndroidKeyStore (the Jetpack EncryptedSharedPreferences mode is deprecated
///   upstream and is not used). `allowBackup=false` keeps it off backups.
class SecureKeyStore implements KeyStore {
  SecureKeyStore({
    FlutterSecureStorage? storage,
    Future<bool> Function()? hasEncryptedData,
  }) : _storage =
           storage ??
           const FlutterSecureStorage(
             iOptions: IOSOptions(
               accessibility: KeychainAccessibility.first_unlock_this_device,
             ),
           ),
       _hasEncryptedData = hasEncryptedData ?? (() async => false);

  static const _kekName = 'scanner.kek.v1';
  final FlutterSecureStorage _storage;
  final Future<bool> Function() _hasEncryptedData;

  /// Shared in-flight load: concurrent first calls must not each create a
  /// different key.
  Future<SecretKey>? _pending;

  @override
  Future<SecretKey> masterKey() => _pending ??= _loadOrCreate();

  Future<SecretKey> _loadOrCreate() async {
    try {
      String? stored;
      try {
        stored = await _storage.read(key: _kekName);
      } on PlatformException {
        throw const KeyUnavailableException('Master key could not be read');
      }
      if (stored != null) return SecretKey(base64Decode(stored));

      if (await _hasEncryptedData()) {
        throw const KeyUnavailableException(
          'Master key missing but encrypted documents exist',
        );
      }
      final key = await AesGcm.with256bits().newSecretKey();
      await _storage.write(
        key: _kekName,
        value: base64Encode(await key.extractBytes()),
      );
      return key;
    } catch (_) {
      _pending = null; // allow a retry, e.g. after the device is unlocked
      rethrow;
    }
  }

  @override
  void clearMemory() => _pending = null;

  @override
  Future<void> wipe() async {
    _pending = null;
    await _storage.delete(key: _kekName);
  }
}
