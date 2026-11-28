import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/core/imaging/image_ops.dart';
import 'package:scanner/data/annotations.dart';
import 'package:scanner/data/db/app_database.dart';
import 'package:scanner/data/db/open_database.dart';
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/data/document_store.dart';
import 'package:scanner/data/ocr_text.dart';

import '../helpers/memory_key_store.dart';

Uint8List jpeg(int seed) {
  final image = img.Image(width: 40, height: 60);
  for (final p in image) {
    p.setRgb(seed % 256, 100, 200);
  }
  return img.encodeJpg(image);
}

OcrResult ocr(String text) => OcrResult([
  OcrLine(text: text, left: 0.1, top: 0.1, width: 0.8, height: 0.05),
]);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DocumentRepository blobs;
  late AppDatabase db;
  late DocumentStore store;
  late DateTime now;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('store_features_test');
    blobs = DocumentRepository(root: dir, encryption: testEncryption());
    db = openInMemoryDatabase(List.filled(32, 5));
    now = DateTime(2026, 11, 28, 10);
    store = DocumentStore(db: db, blobs: blobs, clock: () => now);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<String> doc(String title, {int pages = 1}) async {
    final ids = [for (var i = 0; i < pages; i++) await blobs.save(jpeg(i))];
    return store.create(ids, title: title);
  }

  Future<List<String>> titles({
    DocumentSort sort = DocumentSort.modified,
    String? tag,
  }) async => [
    for (final d in await store.watchAll(sort: sort, tag: tag).first) d.title,
  ];

  group('sorting and tag filter', () {
    test('sorts by modified, created and name', () async {
      final b = await doc('banana');
      now = now.add(const Duration(minutes: 1));
      await doc('Apple');
      now = now.add(const Duration(minutes: 1));
      await doc('cherry');
      now = now.add(const Duration(minutes: 1));
      await store.rename(b, 'banana'); // touch: newest modification

      expect(await titles(), ['banana', 'cherry', 'Apple']);
      expect(await titles(sort: DocumentSort.created), [
        'cherry',
        'Apple',
        'banana',
      ]);
      expect(await titles(sort: DocumentSort.name), [
        'Apple',
        'banana',
        'cherry',
      ]);
    });

    test('filters by tag and lists tags in use', () async {
      final a = await doc('Lease');
      final b = await doc('Payslip');
      await doc('Untagged');
      await store.setTags(a, ['home', 'legal']);
      await store.setTags(b, ['work']);

      expect(await titles(tag: 'home'), ['Lease']);
      expect(await titles(tag: 'work'), ['Payslip']);
      expect(await store.watchAllTags().first, ['home', 'legal', 'work']);

      await store.moveToTrash([b]);
      expect(await store.watchAllTags().first, ['home', 'legal']);
    });

    test('sort names round-trip, unknown names fall back', () {
      expect(DocumentSort.byName('name'), DocumentSort.name);
      expect(DocumentSort.byName('bogus'), DocumentSort.modified);
      expect(DocumentSort.byName(null), DocumentSort.modified);
    });
  });

  group('recycle bin', () {
    test('trash hides, restore brings back', () async {
      final id = await doc('Lease');
      await store.moveToTrash([id]);

      expect(await titles(), isEmpty);
      final trash = await store.watchTrash().first;
      expect(trash.single.title, 'Lease');
      expect(trash.single.deletedAt, now);
      expect((await store.watch(id).first)!.inTrash, isTrue);

      await store.restoreFromTrash([id]);
      expect(await titles(), ['Lease']);
      expect(await store.watchTrash().first, isEmpty);
    });

    test('trashed documents are not searchable or backed up', () async {
      final id = await doc('Lease');
      await store.saveOcr(
        (await store.watch(id).first)!.pages.single.id,
        ocr('landlord'),
      );
      await store.moveToTrash([id]);
      expect(await store.watchAll(query: 'landlord').first, isEmpty);
      expect(await store.watchAll(query: 'Lease').first, isEmpty);
      expect(await store.backupManifest(), isEmpty);
    });

    test('expired entries are purged with their blobs', () async {
      final old = await doc('Old');
      final recent = await doc('Recent');
      await store.moveToTrash([old]);
      now = now.add(const Duration(days: 20));
      await store.moveToTrash([recent]);
      now = now.add(const Duration(days: 11)); // old: 31 days, recent: 11

      expect(await store.purgeExpiredTrash(), 1);
      expect(await store.watch(old).first, isNull);
      expect((await store.watchTrash().first).single.title, 'Recent');
      // Only Recent's page + thumbnail remain.
      expect(await blobs.listIds(), hasLength(2));
    });

    test('empty erases everything in the bin, nothing else', () async {
      final a = await doc('A');
      await doc('Keep');
      await store.moveToTrash([a]);
      expect(await store.emptyTrash(), 1);
      expect(await store.watchTrash().first, isEmpty);
      expect(await titles(), ['Keep']);
      expect(await blobs.listIds(), hasLength(2));
    });
  });

  group('page editing', () {
    test('replacePage keeps the position, re-queues OCR, drops '
        'annotations and old blobs', () async {
      final id = await doc('Doc', pages: 3);
      final before = (await store.watch(id).first)!;
      final old = before.pages[1];
      await store.saveOcr(old.id, ocr('secret account 1234'));
      await store.saveAnnotations(old.id, [
        const TextNote(
          position: NPoint(0.5, 0.5),
          text: 'hi',
          color: InkColor.black,
          size: 0.03,
        ),
      ]);
      final oldThumb = (await store.watch(id).first)!.pages[1].thumbnailId!;

      final replacement = await blobs.save(jpeg(99));
      await store.replacePage(id, old.id, replacement);

      final after = (await store.watch(id).first)!;
      expect(after.pages.map((p) => p.id), [
        before.pages[0].id,
        replacement,
        before.pages[2].id,
      ]);
      expect(after.pages[1].ocrStatus, OcrStatus.pending);
      expect(after.pages[1].annotations, isEmpty);
      expect(after.pages[1].thumbnailId, isNotNull);
      // Redacted words leave the search index.
      expect(await store.watchAll(query: 'secret').first, isEmpty);
      final remaining = await blobs.listIds();
      expect(remaining, isNot(contains(old.id)));
      expect(remaining, isNot(contains(oldThumb)));
    });

    test('replacePage rejects a page from another document', () async {
      final a = await doc('A');
      final b = await doc('B');
      final pageOfB = (await store.watch(b).first)!.pages.single.id;
      final replacement = await blobs.save(jpeg(1));
      await expectLater(
        store.replacePage(a, pageOfB, replacement),
        throwsStateError,
      );
      expect((await store.watch(b).first)!.pages.single.id, pageOfB);
    });

    test('retryOcr clears text and marks the page pending', () async {
      final id = await doc('A');
      final page = (await store.watch(id).first)!.pages.single.id;
      await store.markOcrFailed(page);
      await store.retryOcr(page);
      expect(await store.pendingOcrPages(), [page]);

      await store.saveOcr(page, ocr('hello'));
      await store.retryOcr(page);
      expect(await store.readPageText(page), isNull);
      expect(await store.readOcrLines(page), isNull);
    });
  });

  group('duplicate and text export', () {
    test('duplicate copies pages, text, annotations and tags into new '
        'blobs', () async {
      final id = await doc('Lease', pages: 2);
      final src = (await store.watch(id).first)!;
      await store.setTags(id, ['home']);
      await store.saveOcr(src.pages[0].id, ocr('landlord'));
      await store.saveAnnotations(src.pages[1].id, [
        const TextNote(
          position: NPoint(0.2, 0.2),
          text: 'sign here',
          color: InkColor.blue,
          size: 0.03,
        ),
      ]);

      final copyId = await store.duplicate(id);
      final copy = (await store.watch(copyId).first)!;
      expect(copy.title, 'Lease (copy)');
      expect(copy.tags, ['home']);
      expect(copy.pages, hasLength(2));
      expect(
        copy.pages
            .map((p) => p.id)
            .toSet()
            .intersection(src.pages.map((p) => p.id).toSet()),
        isEmpty,
      );
      expect(await store.readPage(copy.pages[0].id), isNotEmpty);
      expect(await store.readPageText(copy.pages[0].id), 'landlord');
      expect(copy.pages[0].ocrStatus, OcrStatus.done);
      expect(copy.pages[1].annotations, hasLength(1));
      expect(
        (await store.watchAll(query: 'landlord').first).map((d) => d.id),
        unorderedEquals([id, copyId]),
      );

      // Deleting the original leaves the copy intact.
      await store.delete(id);
      expect(await store.readPage(copy.pages[1].id), isNotEmpty);
    });

    test('readDocumentText joins pages with headings', () async {
      final id = await doc('A', pages: 2);
      final pages = (await store.watch(id).first)!.pages;
      await store.saveOcr(pages[0].id, ocr('first page'));
      expect(
        await store.readDocumentText(id),
        '--- Page 1 ---\nfirst page\n\n--- Page 2 ---\n(no recognised text)\n',
      );

      final single = await doc('B');
      final p = (await store.watch(single).first)!.pages.single.id;
      await store.saveOcr(p, ocr('only'));
      expect(await store.readDocumentText(single), 'only\n');
    });
  });

  group('compress', () {
    /// A big, detailed page (noise compresses badly, like real scans).
    Uint8List bigPage(int w, int h) {
      final image = img.Image(width: w, height: h);
      var seed = 7;
      for (final p in image) {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        final v = seed % 256;
        p.setRgb(v, (v * 3) % 256, 255 - v);
      }
      return img.encodeJpg(image, quality: 95);
    }

    test('shrinks big pages in place, keeping text and annotations', () async {
      final big = await blobs.save(bigPage(2600, 1800));
      final small = await blobs.save(jpeg(1)); // 40x60: nothing to gain
      final id = await store.create([big, small], title: 'Statement');
      await store.saveOcr(big, ocr('account 1234'));
      await store.saveAnnotations(big, [
        const TextNote(
          position: NPoint(0.3, 0.3),
          text: 'ok',
          color: InkColor.red,
          size: 0.03,
        ),
      ]);
      final progress = <(int, int)>[];

      final r = await store.compress(
        id,
        PageCompression.strong,
        onProgress: (d, t) => progress.add((d, t)),
      );

      expect(r.pagesChanged, 1);
      expect(r.after, lessThan(r.before));
      expect(progress.last, (2, 2));
      final doc = (await store.watch(id).first)!;
      final page = doc.pages.first;
      expect(page.id, isNot(big));
      expect(doc.pages[1].id, small);
      final decoded = img.decodeJpg(await store.readPage(page.id))!;
      expect(decoded.width, PageCompression.strong.maxSide);
      expect(decoded.height, (1800 * 1600 / 2600).round());
      expect(page.ocrStatus, OcrStatus.done);
      expect(await store.readPageText(page.id), 'account 1234');
      expect(await store.readOcrLines(page.id), hasLength(1));
      expect(page.annotations, hasLength(1));
      expect((await store.watchAll(query: 'account').first).single.id, id);
      expect(await blobs.listIds(), isNot(contains(big)));
      expect(await store.documentSize(id), r.after);
    });

    test('running it again changes nothing', () async {
      final id = await store.create([await blobs.save(bigPage(2600, 1800))]);
      await store.compress(id, PageCompression.medium);
      final again = await store.compress(id, PageCompression.medium);
      expect(again.pagesChanged, 0);
      expect(again.after, again.before);
    });

    test('pending OCR stays pending', () async {
      final id = await store.create([await blobs.save(bigPage(2400, 1600))]);
      await store.compress(id, PageCompression.medium);
      expect(
        (await store.watch(id).first)!.pages.single.ocrStatus,
        OcrStatus.pending,
      );
    });
  });
}
