import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/data/annotations.dart';
import 'package:scanner/data/db/app_database.dart';
import 'package:scanner/data/db/open_database.dart';
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/data/document_store.dart';
import 'package:scanner/data/ocr_text.dart';
import 'package:scanner/data/settings_repository.dart';
import 'package:scanner/features/backup/backup_format.dart';
import 'package:scanner/features/backup/backup_service.dart';

import '../../helpers/memory_key_store.dart';

const fastKdf = KdfParams(memoryKiB: 8, iterations: 1, parallelism: 1);

/// One simulated phone: its own master key, database and blob storage.
class Device {
  Device(Directory root, int seed)
    : blobs = DocumentRepository(
        root: Directory('${root.path}/blobs$seed'),
        encryption: testEncryption(),
      ),
      db = openInMemoryDatabase(List.filled(32, seed)) {
    store = DocumentStore(db: db, blobs: blobs);
    settings = SettingsRepository(db);
    backup = BackupService(store: store, blobs: blobs, settings: settings);
  }

  final DocumentRepository blobs;
  final AppDatabase db;
  late final DocumentStore store;
  late final SettingsRepository settings;
  late final BackupService backup;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late Device phoneA, phoneB;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('backup_svc');
    phoneA = Device(dir, 1);
    phoneB = Device(dir, 2);
  });
  tearDown(() async {
    await phoneA.db.close();
    await phoneB.db.close();
    dir.deleteSync(recursive: true);
  });

  /// A real JPEG, so the source device also creates thumbnails.
  final pages = <int, Uint8List>{};
  Uint8List page(int seed) => pages.putIfAbsent(seed, () {
    final image = img.Image(width: 200 + seed, height: 300);
    for (final p in image) {
      p.setRgb(seed * 40 % 256, 120, 200);
    }
    return img.encodeJpg(image);
  });

  Future<File> exportFrom(Device d, String password) async {
    final f = File('${dir.path}/backup.3dzbak');
    final sink = f.openWrite();
    await d.backup.export(sink, password, kdf: fastKdf);
    await sink.close();
    return f;
  }

  Future<String> seed(Device d) async {
    final p1 = await d.blobs.save(page(1));
    final p2 = await d.blobs.save(page(2));
    final id = await d.store.create([p1, p2], title: 'Rental agreement');
    await d.store.setTags(id, ['legal', 'home']);
    await d.store.saveOcr(
      p1,
      const OcrResult([
        OcrLine(
          text: 'Monthly rent 1200',
          left: 0.1,
          top: 0.1,
          width: 0.5,
          height: 0.04,
        ),
      ]),
    );
    await d.store.saveAnnotations(p2, const [
      InkStroke(
        points: [NPoint(0.1, 0.1), NPoint(0.5, 0.5)],
        color: InkColor.red,
        width: 0.004,
      ),
    ]);
    await d.settings.write(SettingKeys.signature, '{"s":[[0,0,1,1]],"a":3}');
    return id;
  }

  test('everything survives a backup to another device', () async {
    final id = await seed(phoneA);
    final file = await exportFrom(phoneA, 'long enough password');

    final result = await phoneB.backup.restore(file, 'long enough password');
    expect(result.added, 1);
    expect(result.skipped, 0);

    final doc = (await phoneB.store.watch(id).first)!;
    expect(doc.title, 'Rental agreement');
    expect(doc.tags, ['home', 'legal']);
    expect(doc.pages, hasLength(2));
    // Images are identical but re-encrypted under phone B's key (new ids).
    expect(await phoneB.store.readPage(doc.pages[0].id), page(1));
    expect(await phoneB.store.readPage(doc.pages[1].id), page(2));
    expect(doc.pages[0].ocrStatus, OcrStatus.done);
    expect(doc.pages[1].annotations.single, isA<InkStroke>());
    expect(doc.pages.every((p) => p.thumbnailId != null), isTrue);
    expect(
      (await phoneB.store.watchAll(query: 'rent').first).single.title,
      'Rental agreement',
    );
    expect(await phoneB.settings.read(SettingKeys.signature), isNotNull);
    expect(await phoneB.store.sweepOrphans(), 0);
  });

  test('the backup file does not contain readable content', () async {
    await seed(phoneA);
    final file = await exportFrom(phoneA, 'long enough password');
    final text = String.fromCharCodes(file.readAsBytesSync());
    expect(text, isNot(contains('Rental')));
    expect(text, isNot(contains('Monthly rent')));
  });

  test('restoring twice skips documents that already exist', () async {
    await seed(phoneA);
    final file = await exportFrom(phoneA, 'long enough password');
    await phoneB.backup.restore(file, 'long enough password');
    final blobsAfterFirst = (await phoneB.blobs.listIds()).length;

    final again = await phoneB.backup.restore(file, 'long enough password');
    expect(again.added, 0);
    expect(again.skipped, 1);
    expect((await phoneB.blobs.listIds()).length, blobsAfterFirst);
  });

  test('wrong password adds nothing', () async {
    await seed(phoneA);
    final file = await exportFrom(phoneA, 'long enough password');
    await expectLater(
      phoneB.backup.restore(file, 'not the password'),
      throwsA(isA<BackupAuthException>()),
    );
    expect(await phoneB.store.watchAll().first, isEmpty);
    expect(await phoneB.blobs.listIds(), isEmpty);
  });

  test(
    'a file damaged near the end adds nothing and leaves no blobs',
    () async {
      await seed(phoneA);
      final file = await exportFrom(phoneA, 'long enough password');
      final bytes = file.readAsBytesSync();
      bytes[bytes.length - 20] ^= 0xFF; // last chunk: after blobs were saved
      file.writeAsBytesSync(bytes);
      await expectLater(
        phoneB.backup.restore(file, 'long enough password'),
        throwsA(isA<BackupAuthException>()),
      );
      expect(await phoneB.store.watchAll().first, isEmpty);
      expect(await phoneB.blobs.listIds(), isEmpty);
    },
  );

  test('short passwords are refused on export', () async {
    final sink = File('${dir.path}/x').openWrite();
    await expectLater(phoneA.backup.export(sink, 'short'), throwsArgumentError);
    await sink.close();
  });
}
