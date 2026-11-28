import 'package:drift/drift.dart';

part 'app_database.g.dart';

/// A scanned document. Page images live in encrypted blobs; this table only
/// indexes them. The whole database is encrypted with SQLCipher.
@DataClassName('DocumentRow')
class Documents extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withLength(min: 1, max: 200)();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  /// Set while the document is in the recycle bin; null otherwise. Trashed
  /// documents stay encrypted and are purged after DocumentStore.trashRetention.
  /// (Schema v4.)
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// One page of a document. [id] and [thumbnailId] are blob ids in
/// DocumentRepository.
@DataClassName('PageRow')
class Pages extends Table {
  TextColumn get id => text()();
  TextColumn get documentId =>
      text().references(Documents, #id, onDelete: KeyAction.cascade)();
  IntColumn get position => integer()();
  TextColumn get thumbnailId => text().nullable()();

  /// OcrStatus index: 0 pending, 1 done, 2 failed. (Schema v2.)
  IntColumn get ocrStatus => integer().withDefault(const Constant(0))();

  /// Recognised lines with boxes, JSON (for the searchable-PDF text layer).
  /// The plain text is in the FTS5 table `page_text`. (Schema v2.)
  TextColumn get ocrLines => text().nullable()();

  /// Ink, text and signature annotations, JSON (data/annotations.dart).
  /// Never baked into the page image; flattened only into exported PDFs.
  /// (Schema v3.)
  TextColumn get annotations => text().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

@DataClassName('TagRow')
class Tags extends Table {
  TextColumn get documentId =>
      text().references(Documents, #id, onDelete: KeyAction.cascade)();
  TextColumn get tag => text().withLength(min: 1, max: 40)();

  @override
  Set<Column<Object>> get primaryKey => {documentId, tag};
}

/// Small key/value store for app preferences (app lock and so on). Kept in
/// the encrypted database rather than plain shared preferences.
@DataClassName('SettingRow')
class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

@DriftDatabase(tables: [Documents, Pages, Tags, Settings])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await customStatement(
        'CREATE INDEX pages_by_document ON pages (document_id, position)',
      );
      await _createTextIndex();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.addColumn(pages, pages.ocrStatus);
        await m.addColumn(pages, pages.ocrLines);
        await _createTextIndex();
      }
      if (from < 3) {
        await m.addColumn(pages, pages.annotations);
      }
      if (from < 4) {
        await m.addColumn(documents, documents.deletedAt);
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// Full-text index of recognised page text (iteration 4). Lives in the
  /// SQLCipher database, so it is encrypted like everything else. Triggers
  /// keep it in step with `pages`, including deletes cascaded from
  /// `documents` and pages moved by merge/split.
  Future<void> _createTextIndex() async {
    await customStatement(
      'CREATE VIRTUAL TABLE page_text USING fts5('
      'body, page_id UNINDEXED, document_id UNINDEXED, '
      "tokenize = 'unicode61 remove_diacritics 2')",
    );
    await customStatement(
      'CREATE TRIGGER pages_text_delete AFTER DELETE ON pages BEGIN '
      'DELETE FROM page_text WHERE page_id = old.id; END',
    );
    await customStatement(
      'CREATE TRIGGER pages_text_move AFTER UPDATE OF document_id ON pages '
      'BEGIN UPDATE page_text SET document_id = new.document_id '
      'WHERE page_id = new.id; END',
    );
  }
}
