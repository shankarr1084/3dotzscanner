import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/core/security/key_store.dart';
import 'package:scanner/core/security/secure_key_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('concurrent first calls produce a single key', () async {
    final store = SecureKeyStore();
    final keys = await Future.wait([store.masterKey(), store.masterKey()]);
    expect(await keys[0].extractBytes(), await keys[1].extractBytes());
  });

  test('key persists across instances', () async {
    final a = await SecureKeyStore().masterKey();
    final b = await SecureKeyStore().masterKey();
    expect(await a.extractBytes(), await b.extractBytes());
  });

  test('refuses to create a new key when encrypted data exists', () async {
    final store = SecureKeyStore(hasEncryptedData: () async => true);
    await expectLater(
      store.masterKey(),
      throwsA(isA<KeyUnavailableException>()),
    );
  });

  test('wipe makes the next call create a different key', () async {
    final store = SecureKeyStore();
    final before = await (await store.masterKey()).extractBytes();
    await store.wipe();
    final after = await (await store.masterKey()).extractBytes();
    expect(after, isNot(before));
  });
}
