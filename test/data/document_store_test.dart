import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/data/db/app_database.dart';
import 'package:scanner/data/db/open_database.dart';
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/data/document_store.dart';

import '../helpers/memory_key_store.dart';

Uint8List jpeg(int seed) {
  final image = img.Image(width: 400, height: 300);
  for (final p in image) {
    p.setRgb(seed % 256, 100, 200);
  }
  return img.encodeJpg(image);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DocumentRepository blobs;
  late AppDatabase db;
  late DocumentStore store;
  var now = DateTime(2026, 11, 21, 9, 5);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('store_test');
    blobs = DocumentRepository(root: dir, encryption: testEncryption());
    db = openInMemoryDatabase(List.filled(32, 7));
    now = DateTime(2026, 11, 21, 9, 5);
    store = DocumentStore(db: db, blobs: blobs, clock: () => now);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<List<String>> savePages(int n) async => [
    for (var i = 0; i < n; i++) await blobs.save(jpeg(i)),
  ];

  test('create indexes pages in order with thumbnails', () async {
    final pages = await savePages(3);
    final id = await store.create(pages);

    final doc = (await store.watch(id).first)!;
    expect(doc.title, 'Scan 2026-11-21 09:05');
    expect(doc.pages.map((p) => p.id), pages);
    expect(doc.pages.map((p) => p.position), [0, 1, 2]);
    for (final p in doc.pages) {
      final thumb = img.decodeJpg(await store.readThumbnail(p.thumbnailId!))!;
      expect(thumb.width, 360);
    }

    final list = await store.watchAll().first;
    expect(list.single.pageCount, 3);
    expect(list.single.coverThumbnailId, doc.pages.first.thumbnailId);
  });

  test('list is newest first and searchable by title', () async {
    await store.create(await savePages(1), title: 'Tax invoice');
    now = now.add(const Duration(minutes: 1));
    await store.create(await savePages(1), title: '100% receipt_2');

    expect((await store.watchAll().first).map((d) => d.title), [
      '100% receipt_2',
      'Tax invoice',
    ]);
    expect(
      (await store.watchAll(query: 'INVOICE').first).single.title,
      'Tax invoice',
    );
    // LIKE wildcards in the query are matched literally.
    expect(
      (await store.watchAll(query: '%').first).single.title,
      '100% receipt_2',
    );
    expect(await store.watchAll(query: 't_x').first, isEmpty);
  });

  test('addPages appends and deletePage renumbers', () async {
    final first = await savePages(2);
    final id = await store.create(first);
    final more = await savePages(2);
    await store.addPages(id, more);

    var doc = (await store.watch(id).first)!;
    expect(doc.pages.map((p) => p.id), [...first, ...more]);

    final removed = doc.pages[1];
    await store.deletePage(id, removed.id);
    doc = (await store.watch(id).first)!;
    expect(doc.pages.map((p) => p.position), [0, 1, 2]);
    expect(doc.pages.map((p) => p.id), [first[0], ...more]);
    expect(await blobs.listIds(), isNot(contains(removed.id)));
    expect(await blobs.listIds(), isNot(contains(removed.thumbnailId)));
  });

  test('deleting the last page deletes the document', () async {
    final id = await store.create(await savePages(1));
    final page = (await store.watch(id).first)!.pages.single;
    await store.deletePage(id, page.id);
    expect(await store.watch(id).first, isNull);
    expect(await blobs.listIds(), isEmpty);
  });

  test('delete removes rows, pages and thumbnails', () async {
    final keep = await store.create(await savePages(1));
    final gone = await store.create(await savePages(2));
    await store.delete(gone);

    expect((await store.watchAll().first).single.id, keep);
    final keepDoc = (await store.watch(keep).first)!;
    expect((await blobs.listIds()).toSet(), {
      keepDoc.pages.single.id,
      keepDoc.pages.single.thumbnailId,
    });
  });

  test('rename and tags are cleaned', () async {
    final id = await store.create(await savePages(1));
    await store.rename(id, '  My\nDoc  ');
    await store.setTags(id, ['Tax', 'tax ', '', 'ID']);
    final doc = (await store.watch(id).first)!;
    expect(doc.title, 'My Doc');
    expect(doc.tags, ['id', 'tax']);
  });

  test('sweepOrphans removes unindexed blobs only', () async {
    final id = await store.create(await savePages(1));
    final orphan = await blobs.save(jpeg(9));
    expect(await store.sweepOrphans(), 1);
    expect(await blobs.listIds(), isNot(contains(orphan)));
    expect((await store.watch(id).first)!.pages, hasLength(1));
  });

  test('reorderPages sets the new order and rejects other page sets', () async {
    final pages = await savePages(3);
    final id = await store.create(pages);
    await store.reorderPages(id, [pages[2], pages[0], pages[1]]);
    final doc = (await store.watch(id).first)!;
    expect(doc.pages.map((p) => p.id), [pages[2], pages[0], pages[1]]);
    expect(doc.pages.map((p) => p.position), [0, 1, 2]);

    expect(
      () => store.reorderPages(id, [pages[0], pages[1]]),
      throwsArgumentError,
    );
  });

  test('merge appends the source pages and removes the source', () async {
    final a = await savePages(2);
    final b = await savePages(2);
    final target = await store.create(a, title: 'A');
    final source = await store.create(b, title: 'B');
    await store.setTags(source, ['gone']);

    await store.merge(targetId: target, sourceId: source);

    final doc = (await store.watch(target).first)!;
    expect(doc.pages.map((p) => p.id), [...a, ...b]);
    expect(doc.pages.map((p) => p.position), [0, 1, 2, 3]);
    expect(await store.watch(source).first, isNull);
    expect((await store.watchAll().first).single.id, target);
    // Blobs are moved, not deleted.
    expect(await store.sweepOrphans(), 0);
    expect(
      () => store.merge(targetId: target, sourceId: target),
      throwsArgumentError,
    );
  });

  test('extractPages moves pages to a new document in order', () async {
    final pages = await savePages(4);
    final id = await store.create(pages, title: 'Bundle');
    final newId = await store.extractPages(id, [pages[3], pages[1]]);

    final original = (await store.watch(id).first)!;
    final extracted = (await store.watch(newId).first)!;
    expect(original.pages.map((p) => p.id), [pages[0], pages[2]]);
    expect(original.pages.map((p) => p.position), [0, 1]);
    expect(extracted.title, 'Bundle (part)');
    expect(extracted.pages.map((p) => p.id), [pages[1], pages[3]]);
    expect(extracted.pages.map((p) => p.position), [0, 1]);
  });

  test('extracting every page removes the original document', () async {
    final pages = await savePages(2);
    final id = await store.create(pages);
    final newId = await store.extractPages(id, pages, title: 'All');
    expect(await store.watch(id).first, isNull);
    expect((await store.watch(newId).first)!.pages, hasLength(2));
  });
}
