import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/data/db/app_database.dart';
import 'package:scanner/data/db/open_database.dart';
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/data/document_store.dart';
import 'package:scanner/features/ocr/ocr_engine.dart';
import 'package:scanner/features/ocr/ocr_indexer.dart';

import '../../helpers/memory_key_store.dart';

class FakeEngine implements OcrEngine {
  FakeEngine(this.respond);
  final Future<OcrResult> Function(Uint8List image) respond;
  int calls = 0;

  @override
  Future<OcrResult> recognize(Uint8List jpeg) {
    calls++;
    return respond(jpeg);
  }
}

OcrResult text(String t) =>
    OcrResult([OcrLine(text: t, left: 0, top: 0, width: 1, height: 0.1)]);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DocumentRepository blobs;
  late AppDatabase db;
  late DocumentStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('indexer_test');
    blobs = DocumentRepository(root: dir, encryption: testEncryption());
    db = openInMemoryDatabase(List.filled(32, 5));
    store = DocumentStore(db: db, blobs: blobs);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<List<String>> pages(int n) async => [
    for (var i = 0; i < n; i++) await blobs.save(Uint8List.fromList([i])),
  ];

  Future<void> settle(OcrIndexer indexer) async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await indexer.idle;
      if (await store.watchPendingOcrCount().first == 0) return;
    }
  }

  test('indexes existing and newly added pages', () async {
    final first = await pages(2);
    final id = await store.create(first);
    final engine = FakeEngine((img) async => text('page ${img.first}'));
    final indexer = OcrIndexer(store: store, engine: engine)..start();
    await settle(indexer);
    expect(await store.readPageText(first[1]), 'page 1');

    await store.addPages(id, await pages(1));
    await settle(indexer);
    expect(engine.calls, 3);
    expect(await store.pendingOcrPages(), isEmpty);
    await indexer.stop();
  });

  test('a failing page is marked failed and does not block others', () async {
    final ids = await pages(3);
    await store.create(ids);
    final engine = FakeEngine((img) async {
      if (img.first == 1) throw const OcrException('ocr_failed');
      return text('ok');
    });
    final indexer = OcrIndexer(store: store, engine: engine)..start();
    await settle(indexer);
    final doc = (await store.watchAll().first).single;
    final detail = (await store.watch(doc.id).first)!;
    expect(detail.pages.map((p) => p.ocrStatus), [
      OcrStatus.done,
      OcrStatus.failed,
      OcrStatus.done,
    ]);
    await indexer.stop();
  });

  test('no native engine leaves pages pending (no mass failure)', () async {
    await store.create(await pages(2));
    final indexer = OcrIndexer(
      store: store,
      engine: FakeEngine((_) async => throw const OcrException('unavailable')),
    )..start();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await indexer.idle;
    expect(await store.pendingOcrPages(), hasLength(2));
    await indexer.stop();
  });

  test('waits while a language model downloads, then resumes', () async {
    var modelReady = false;
    final engine = FakeEngine((_) async {
      if (!modelReady) throw const OcrException('model_unavailable');
      return text('नमस्ते');
    });
    final p = await pages(2);
    await store.create(p);
    final indexer = OcrIndexer(store: store, engine: engine)..start();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await indexer.idle;

    // Not failed: still pending, and no more attempts until resumed.
    expect(await store.pendingOcrPages(), p);
    final attempts = engine.calls;
    expect(attempts, 1);

    modelReady = true;
    indexer.resume();
    await settle(indexer);
    expect(await store.readPageText(p[0]), 'नमस्ते');
    expect(await store.pendingOcrPages(), isEmpty);
    await indexer.stop();
  });

  test('retryAllOcr re-queues every page', () async {
    final p = await pages(3);
    await store.create(p);
    for (final id in p) {
      await store.saveOcr(id, text('old'));
    }
    expect(await store.pendingOcrPages(), isEmpty);
    expect(await store.retryAllOcr(), 3);
    expect(await store.pendingOcrPages(), p);
    expect(await store.readPageText(p[0]), isNull);
    expect(await store.readOcrLines(p[0]), isNull);
  });

  test('language choices per platform', () {
    expect(OcrLanguage.forPlatform(ios: false), OcrLanguage.values);
    expect(
      OcrLanguage.forPlatform(ios: true),
      isNot(contains(OcrLanguage.devanagari)),
    );
    expect(OcrLanguage.byName('korean'), OcrLanguage.korean);
    expect(OcrLanguage.byName(null), OcrLanguage.auto);
  });
}
