import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/data/annotations.dart';
import 'package:scanner/data/db/app_database.dart';
import 'package:scanner/data/db/open_database.dart';
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/data/document_store.dart';

import '../helpers/memory_key_store.dart';

void main() {
  group('model', () {
    test('every annotation type survives a JSON round trip', () {
      final list = <Annotation>[
        const InkStroke(
          points: [NPoint(0.1, 0.2), NPoint(0.3, 0.4)],
          color: InkColor.blue,
          width: 0.004,
        ),
        const InkStroke(
          points: [NPoint(0.5, 0.5), NPoint(0.9, 0.5)],
          color: InkColor.yellow,
          width: 0.03,
          highlighter: true,
        ),
        const TextNote(
          position: NPoint(0.2, 0.7),
          text: 'Approved – no', // en dash: allowed in JSON, not in PDF
          color: InkColor.red,
          size: 0.025,
        ),
        const SignatureStamp(
          rect: NRect(0.6, 0.8, 0.3, 0.1),
          strokes: [
            [NPoint(0, 0.5), NPoint(1, 0.5)],
          ],
          color: InkColor.black,
        ),
      ];
      final back = decodeAnnotations(encodeAnnotations(list));
      expect(back, hasLength(4));
      final ink = back[0] as InkStroke;
      expect(ink.points.last.x, 0.3);
      expect(ink.color, InkColor.blue);
      expect((back[1] as InkStroke).highlighter, isTrue);
      expect((back[2] as TextNote).text, 'Approved – no');
      final sig = back[3] as SignatureStamp;
      expect(sig.rect.width, 0.3);
      expect(sig.strokes.single, hasLength(2));
    });

    test('coordinates are rounded to keep JSON small', () {
      const s = InkStroke(
        points: [NPoint(0.123456789, 0.987654321)],
        color: InkColor.black,
        width: 0.0041234,
      );
      expect(encodeAnnotations([s]), contains('0.1235'));
      expect(encodeAnnotations([s]), isNot(contains('0.123456')));
    });

    test('stroke hit testing and simplification', () {
      final s = InkStroke(
        points: [for (var i = 0; i <= 100; i++) NPoint(i / 100 * 0.5, 0.5)],
        color: InkColor.black,
        width: 0.004,
      );
      expect(s.hits(const NPoint(0.25, 0.505), 0.01), isTrue);
      expect(s.hits(const NPoint(0.25, 0.6), 0.01), isFalse);
      final simple = s.simplified(minStep: 0.02);
      expect(simple.points.length, lessThan(s.points.length));
      expect(simple.points.first.x, 0);
      expect(simple.points.last.x, 0.5);
    });

    test('signature strokes are normalised into a unit box', () {
      final sig = Signature.fromRawStrokes([
        [const NPoint(100, 50), const NPoint(300, 50)],
        [const NPoint(200, 100)],
      ])!;
      expect(sig.aspect, closeTo(4, 0.001)); // 200 wide, 50 high
      expect(sig.strokes[0].first.x, 0);
      expect(sig.strokes[0].last.x, 1);
      expect(sig.strokes[1].single.y, 1);
      final back = Signature.fromJson(sig.toJson());
      expect(back.aspect, sig.aspect);
      expect(Signature.fromRawStrokes([]), isNull);
    });

    test('text notes must be Latin-1 for PDF export', () {
      expect(TextNote.isSupportedText('Paid on 22/11'), isTrue);
      expect(TextNote.isSupportedText('Reçu'), isTrue);
      expect(TextNote.isSupportedText('ok – done'), isTrue);
      expect(TextNote.isSupportedText('கையொப்பம் இங்கே'), isTrue);
      expect(TextNote.isSupportedText('two\nlines'), isFalse);
      expect(TextNote.isSupportedText('   '), isFalse);
    });
  });

  group('store', () {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    late Directory dir;
    late DocumentRepository blobs;
    late AppDatabase db;
    late DocumentStore store;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('annot_test');
      blobs = DocumentRepository(root: dir, encryption: testEncryption());
      db = openInMemoryDatabase(List.filled(32, 2));
      store = DocumentStore(db: db, blobs: blobs);
    });
    tearDown(() async {
      await db.close();
      dir.deleteSync(recursive: true);
    });

    const ink = InkStroke(
      points: [NPoint(0.1, 0.1), NPoint(0.2, 0.2)],
      color: InkColor.black,
      width: 0.004,
    );

    test('annotations are saved, read back and cleared', () async {
      final page = await blobs.save(Uint8List.fromList([1]));
      final id = await store.create([page]);
      await store.saveAnnotations(page, [ink]);
      var detail = (await store.watch(id).first)!;
      expect(detail.pages.single.annotations.single, isA<InkStroke>());

      await store.saveAnnotations(page, []);
      detail = (await store.watch(id).first)!;
      expect(detail.pages.single.annotations, isEmpty);
    });

    test('a new thumbnail replaces the old one and its blob', () async {
      final page = await blobs.save(Uint8List.fromList([1]));
      final id = await store.create([page]);
      final oldThumb = (await store.watch(id).first)!.pages.single.thumbnailId;

      await store.saveAnnotations(page, [
        ink,
      ], thumbnail: Uint8List.fromList([9, 9]));
      final newThumb = (await store.watch(id).first)!.pages.single.thumbnailId;
      expect(newThumb, isNotNull);
      expect(newThumb, isNot(oldThumb));
      expect(await store.readThumbnail(newThumb!), [9, 9]);
      final ids = await blobs.listIds();
      if (oldThumb != null) expect(ids, isNot(contains(oldThumb)));
      expect(await store.sweepOrphans(), 0);
    });

    test('saving for a deleted page fails and leaves no orphan', () async {
      final page = await blobs.save(Uint8List.fromList([1]));
      final id = await store.create([page]);
      await store.delete(id);
      await expectLater(
        store.saveAnnotations(page, [ink], thumbnail: Uint8List(2)),
        throwsStateError,
      );
      expect(await blobs.listIds(), isEmpty);
    });
  });
}
