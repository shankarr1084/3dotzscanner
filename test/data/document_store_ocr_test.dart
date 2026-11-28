import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show driftRuntimeOptions, OpeningDetails, QueryExecutor, QueryExecutorUser;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/data/db/app_database.dart';
import 'package:scanner/data/db/open_database.dart';
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/data/document_store.dart';
import 'package:scanner/data/ocr_text.dart';

import '../helpers/memory_key_store.dart';

Uint8List jpeg() => img.encodeJpg(img.Image(width: 40, height: 60));

OcrResult ocr(String text) => OcrResult([
  for (final (i, line) in text.split('\n').indexed)
    OcrLine(text: line, left: 0.1, top: 0.1 * i, width: 0.8, height: 0.05),
]);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DocumentRepository blobs;
  late AppDatabase db;
  late DocumentStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ocr_store_test');
    blobs = DocumentRepository(root: dir, encryption: testEncryption());
    db = openInMemoryDatabase(List.filled(32, 9));
    store = DocumentStore(db: db, blobs: blobs);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<(String, List<String>)> doc(String title, int pages) async {
    final ids = [for (var i = 0; i < pages; i++) await blobs.save(jpeg())];
    return (await store.create(ids, title: title), ids);
  }

  Future<List<String>> titles(String q) async => [
    for (final d in await store.watchAll(query: q).first) d.title,
  ];

  test('new pages are pending until text is saved', () async {
    final (id, pages) = await doc('Lease', 2);
    expect(await store.pendingOcrPages(), pages);
    expect(await store.watchPendingOcrCount().first, 2);

    await store.saveOcr(pages[0], ocr('Monthly rent\nDeposit'));
    await store.markOcrFailed(pages[1]);

    expect(await store.pendingOcrPages(), isEmpty);
    final detail = (await store.watch(id).first)!;
    expect(detail.pages.map((p) => p.ocrStatus), [
      OcrStatus.done,
      OcrStatus.failed,
    ]);
    expect(await store.readPageText(pages[0]), 'Monthly rent\nDeposit');
    expect((await store.readOcrLines(pages[0]))!.first.text, 'Monthly rent');
  });

  test(
    'search finds recognised text by word prefix, ignoring accents',
    () async {
      final (_, a) = await doc('Scan 1', 1);
      final (_, b) = await doc('Scan 2', 1);
      await store.saveOcr(a[0], ocr('Electricity bill\nCafé Résumé'));
      await store.saveOcr(b[0], ocr('Passport number'));

      expect(await titles('electric'), ['Scan 1']);
      expect(await titles('cafe resume'), ['Scan 1']);
      expect(await titles('passport numb'), ['Scan 2']);
      expect(await titles('passport bill'), isEmpty); // all words must match
      final hit = (await store.watchAll(query: 'passport').first).single;
      expect(hit.matchSnippet, contains('Passport'));
    },
  );

  test('title matches still work, without a snippet', () async {
    await doc('Tax invoice', 1);
    final hit = (await store.watchAll(query: 'invoice').first).single;
    expect(hit.title, 'Tax invoice');
    expect(hit.matchSnippet, isNull);
  });

  test('FTS syntax in the query is treated as text, not operators', () async {
    final (_, p) = await doc('Doc', 1);
    await store.saveOcr(p[0], ocr('alpha beta'));
    for (final q in [
      'alpha OR',
      'NEAR(alpha',
      '"alpha',
      'body:alpha',
      '*',
      '-',
    ]) {
      await expectLater(store.watchAll(query: q).first, completes, reason: q);
    }
    expect(DocumentStore.ftsQuery('a "b" c*'), '"a"* """b"""* "c*"*');
    expect(DocumentStore.ftsQuery('  % - '), isNull);
  });

  test('index follows deletes, merges and splits', () async {
    final (a, pa) = await doc('A', 2);
    final (b, pb) = await doc('B', 1);
    await store.saveOcr(pa[0], ocr('apple'));
    await store.saveOcr(pa[1], ocr('banana'));
    await store.saveOcr(pb[0], ocr('cherry'));

    await store.merge(targetId: a, sourceId: b);
    expect(await titles('cherry'), ['A']);

    final split = await store.extractPages(a, [pa[1]], title: 'Split');
    expect(await titles('banana'), ['Split']);
    expect(await titles('apple'), ['A']);

    await store.deletePage(a, pa[0]);
    expect(await titles('apple'), isEmpty);
    await store.delete(split);
    expect(await titles('banana'), isEmpty);
    expect(await store.readPageText(pa[1]), isNull);
  });

  test('saving text for a page deleted meanwhile is ignored', () async {
    final (id, p) = await doc('Gone', 1);
    await store.delete(id);
    await store.saveOcr(p[0], ocr('orphan'));
    expect(await store.readPageText(p[0]), isNull);
  });

  test('corrected text keeps line boxes and replaces the index', () async {
    final (_, p) = await doc('Bill', 1);
    await store.saveOcr(p[0], ocr('Totl due\nlnvoice 42'));
    await store.saveEditedText(p[0], 'Total due\nInvoice 42');
    expect(await store.readPageText(p[0]), 'Total due\nInvoice 42');
    final lines = (await store.readOcrLines(p[0]))!;
    expect(lines.map((l) => l.text), ['Total due', 'Invoice 42']);
    expect(lines.map((l) => l.top), [0.0, 0.1], reason: 'same boxes');
    expect(await titles('lnvoice'), isEmpty);
    expect(await titles('invoice'), ['Bill']);

    // A different number of lines: spread over the original text area.
    await store.saveEditedText(p[0], 'One\nTwo\nThree');
    final spread = (await store.readOcrLines(p[0]))!;
    expect(spread, hasLength(3));
    expect(spread.first.top, 0.0);
    expect(spread.last.top + spread.last.height, lessThanOrEqualTo(0.15));
  });

  test('upgrades a version 1 database: existing pages become pending', () async {
    final key = List.filled(32, 4);
    final file = File('${dir.path}/v1.db');
    // Build a v1 database by hand (schema as shipped in iteration 2).
    final v1 = NativeDatabase(
      file,
      setup: (raw) {
        applyKey(
          raw,
          "\"x'${key.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}'\"",
        );
        raw.execute('''
        CREATE TABLE documents (id TEXT NOT NULL PRIMARY KEY, title TEXT NOT NULL,
          created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
        CREATE TABLE pages (id TEXT NOT NULL PRIMARY KEY,
          document_id TEXT NOT NULL REFERENCES documents (id) ON DELETE CASCADE,
          position INTEGER NOT NULL, thumbnail_id TEXT NULL);
        CREATE TABLE tags (document_id TEXT NOT NULL REFERENCES documents (id)
          ON DELETE CASCADE, tag TEXT NOT NULL, PRIMARY KEY (document_id, tag));
        CREATE TABLE settings (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL);
        CREATE INDEX pages_by_document ON pages (document_id, position);
        INSERT INTO documents VALUES ('${'a' * 32}', 'Old scan', 0, 0);
        INSERT INTO pages VALUES ('${'b' * 32}', '${'a' * 32}', 0, NULL);
        PRAGMA user_version = 1;
      ''');
      },
    );
    await v1.ensureOpen(_NoUser());
    await v1.close();

    final upgraded = openEncryptedDatabase(file, key);
    final s = DocumentStore(db: upgraded, blobs: blobs);
    expect(await s.pendingOcrPages(), ['b' * 32]);
    await s.saveOcr('b' * 32, ocr('migrated text'));
    expect(
      (await s.watchAll(query: 'migrated').first).single.title,
      'Old scan',
    );
    await upgraded.close();
  });
}

class _NoUser extends QueryExecutorUser {
  @override
  int get schemaVersion => 1;
  @override
  Future<void> beforeOpen(
    QueryExecutor executor,
    OpeningDetails details,
  ) async {}
}
