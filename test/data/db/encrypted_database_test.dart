import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/core/security/db_key.dart';
import 'package:scanner/data/db/app_database.dart';
import 'package:scanner/data/db/open_database.dart';

import '../../helpers/memory_key_store.dart';

List<int> key(int seed) => List.generate(32, (i) => (i * 7 + seed) % 256);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('db_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> insertDoc(AppDatabase db, String title) => db
      .into(db.documents)
      .insert(
        DocumentsCompanion.insert(
          id: 'a' * 32,
          title: title,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
      );

  test('database file is not readable as plain SQLite', () async {
    final file = File('${dir.path}/index.db');
    final db = openEncryptedDatabase(file, key(1));
    await insertDoc(db, 'Passport scan SECRET-TITLE');
    await db.close();

    final raw = await file.readAsBytes();
    expect(
      String.fromCharCodes(raw.take(16)),
      isNot(startsWith('SQLite format 3')),
    );
    expect(_contains(raw, 'SECRET-TITLE'.codeUnits), isFalse);
  });

  test('reopens with the same key, refuses a different key', () async {
    final file = File('${dir.path}/index.db');
    final db = openEncryptedDatabase(file, key(1));
    await insertDoc(db, 'Doc');
    await db.close();

    final again = openEncryptedDatabase(file, key(1));
    expect((await again.select(again.documents).get()).single.title, 'Doc');
    await again.close();

    final wrong = openEncryptedDatabase(file, key(2));
    await expectLater(wrong.select(wrong.documents).get(), throwsA(anything));
    await wrong.close();
  });

  test('derived key is stable and differs from the master key', () async {
    final store = MemoryKeyStore();
    final derivation = DbKeyDerivation(store);
    final a = await derivation.deriveKey();
    final b = await derivation.deriveKey();
    final master = await (await store.masterKey()).extractBytes();
    expect(a, hasLength(32));
    expect(a, b);
    expect(a, isNot(master));
  });

  test('derived key matches the earlier empty-salt derivation', () async {
    // Databases created before the explicit zero salt must still open.
    final store = MemoryKeyStore();
    final legacy = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: await store.masterKey(),
      info: utf8.encode('3dz-index-db-v1'),
      nonce: const [],
    );
    expect(
      await DbKeyDerivation(store).deriveKey(),
      await legacy.extractBytes(),
    );
  });

  test('pragma value is a raw hex key', () {
    expect(DbKeyDerivation.pragmaValue([0, 1, 255]), "\"x'0001ff'\"");
  });
}

bool _contains(Uint8List haystack, List<int> needle) {
  outer:
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}
