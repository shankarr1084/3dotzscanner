import 'dart:io';

import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../core/security/db_key.dart';
import 'app_database.dart';

/// Thrown when the bundled SQLite library is not SQLCipher, so the index
/// would be written unencrypted. Opening is refused rather than falling back.
class UnencryptedDatabaseException implements Exception {
  const UnencryptedDatabaseException();

  @override
  String toString() => 'UnencryptedDatabaseException: SQLCipher unavailable';
}

/// Opens the SQLCipher-encrypted index at [file] with [key] (32 raw bytes).
///
/// The key is applied in drift's `setup` callback, before any other
/// statement runs on the connection.
AppDatabase openEncryptedDatabase(File file, List<int> key) {
  final pragma = DbKeyDerivation.pragmaValue(key);
  return AppDatabase(
    NativeDatabase.createInBackground(
      file,
      setup: (db) => applyKey(db, pragma),
    ),
  );
}

/// In-memory encrypted database for tests.
AppDatabase openInMemoryDatabase(List<int> key) {
  final pragma = DbKeyDerivation.pragmaValue(key);
  return AppDatabase(
    NativeDatabase.memory(setup: (db) => applyKey(db, pragma)),
  );
}

void applyKey(Database db, String pragmaValue) {
  if (db.select('PRAGMA cipher_version').isEmpty) {
    throw const UnencryptedDatabaseException();
  }
  db
    ..execute('PRAGMA key = $pragmaValue')
    // Fails with "file is not a database" here, not on a later query, when
    // the key is wrong.
    ..execute('SELECT count(*) FROM sqlite_master');
}
