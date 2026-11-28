import 'db/app_database.dart';

/// Keys of values in the settings table that other features share.
abstract final class SettingKeys {
  /// Saved signature (data/annotations.dart Signature JSON).
  static const signature = 'signature.v1';

  /// DocumentSort name for the home list.
  static const documentSort = 'documents.sort';

  /// OcrLanguage name for text recognition.
  static const ocrLanguage = 'ocr.language';
}

/// Preferences stored in the encrypted index database.
class SettingsRepository {
  SettingsRepository(this._db);

  final AppDatabase _db;

  Future<String?> read(String key) async => (await (_db.select(
    _db.settings,
  )..where((s) => s.key.equals(key))).getSingleOrNull())?.value;

  Future<void> write(String key, String value) => _db
      .into(_db.settings)
      .insertOnConflictUpdate(SettingsCompanion.insert(key: key, value: value));

  Future<bool?> readBool(String key) async => switch (await read(key)) {
    'true' => true,
    'false' => false,
    _ => null,
  };

  Future<int?> readInt(String key) async => int.tryParse(await read(key) ?? '');

  Future<void> delete(String key) =>
      (_db.delete(_db.settings)..where((s) => s.key.equals(key))).go();
}
