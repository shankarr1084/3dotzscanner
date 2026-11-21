import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/core/security/aes_gcm_encryption_service.dart';
import 'package:scanner/core/security/encryption_service.dart';

import '../../helpers/memory_key_store.dart';

Uint8List _data(int n) {
  final r = Random(42);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

void main() {
  late AesGcmEncryptionService svc;

  setUp(() {
    // Small chunks so multi-chunk paths are exercised cheaply.
    svc = testEncryption(chunkSize: 1024);
  });

  group('round trip', () {
    for (final size in [0, 1, 1023, 1024, 1025, 5000]) {
      test('$size bytes', () async {
        final plain = _data(size);
        final enc = await svc.encryptBytes(plain);
        expect(await svc.decryptBytes(enc), plain);
      });
    }

    test('same plaintext encrypts differently each time', () async {
      final plain = _data(100);
      expect(
        await svc.encryptBytes(plain),
        isNot(await svc.encryptBytes(plain)),
      );
    });

    test('ciphertext does not contain plaintext', () async {
      final plain = Uint8List.fromList(List.filled(256, 0x41));
      final enc = await svc.encryptBytes(plain);
      expect(String.fromCharCodes(enc).contains('A' * 32), isFalse);
    });
  });

  group('integrity', () {
    late Uint8List enc;
    setUp(() async => enc = await svc.encryptBytes(_data(3000)));

    test('flipped body bit is rejected', () {
      enc[enc.length - 20] ^= 1;
      expect(svc.decryptBytes(enc), throwsA(isA<DecryptionException>()));
    });

    test('flipped header bit is rejected', () {
      enc[10] ^= 1;
      expect(svc.decryptBytes(enc), throwsA(isA<DecryptionException>()));
    });

    test('dropping the final chunk is rejected', () {
      final cut = Uint8List.sublistView(
        enc,
        0,
        enc.length - (3000 % 1024 + 16),
      );
      expect(svc.decryptBytes(cut), throwsA(isA<DecryptionException>()));
    });

    test('truncated mid-chunk is rejected', () {
      final cut = Uint8List.sublistView(enc, 0, enc.length - 5);
      expect(svc.decryptBytes(cut), throwsA(isA<DecryptionException>()));
    });

    test('swapped chunks are rejected', () {
      final swapped = Uint8List.fromList(enc);
      const headerLen = 19 + 60; // fixed part + wrapped DEK
      final a = swapped.sublist(headerLen, headerLen + 1040);
      final b = swapped.sublist(headerLen + 1040, headerLen + 2080);
      swapped
        ..setRange(headerLen, headerLen + 1040, b)
        ..setRange(headerLen + 1040, headerLen + 2080, a);
      expect(svc.decryptBytes(swapped), throwsA(isA<DecryptionException>()));
    });

    test('wrong master key is rejected', () {
      final other = testEncryption(chunkSize: 1024);
      expect(other.decryptBytes(enc), throwsA(isA<DecryptionException>()));
    });

    test('garbage is rejected', () {
      expect(svc.decryptBytes(_data(200)), throwsA(isA<DecryptionException>()));
    });
  });

  group('files', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('enc_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('round trip and no leftover temp files', () async {
      final plain = _data(10000);
      final src = File('${dir.path}/in')..writeAsBytesSync(plain);
      final enc = File('${dir.path}/enc');
      final out = File('${dir.path}/out');
      await svc.encryptFile(source: src, destination: enc);
      await svc.decryptFile(source: enc, destination: out);
      expect(out.readAsBytesSync(), plain);
      expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test('failed decrypt leaves no output or temp file', () async {
      final enc = File('${dir.path}/enc')..writeAsBytesSync(_data(500));
      final out = File('${dir.path}/out');
      await expectLater(
        svc.decryptFile(source: enc, destination: out),
        throwsA(isA<DecryptionException>()),
      );
      expect(out.existsSync(), isFalse);
      expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });
  });
}
