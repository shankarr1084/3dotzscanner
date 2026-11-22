import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/features/share/share_service.dart';

import '../../helpers/memory_key_store.dart';

void main() {
  late Directory root;
  late Directory tempDir;
  late Directory platformDir;
  late DocumentRepository repo;
  late String id;
  final payload = Uint8List.fromList(List.generate(3000, (i) => i % 256));

  setUp(() async {
    root = Directory.systemTemp.createTempSync('share_test');
    tempDir = Directory('${root.path}/share_tmp');
    platformDir = Directory('${root.path}/share_plus')..createSync();
    repo = DocumentRepository(
      root: Directory('${root.path}/docs'),
      encryption: testEncryption(),
    );
    id = await repo.save(payload);
  });
  tearDown(() => root.deleteSync(recursive: true));

  ShareService service(Sharer sharer) => ShareService(
    repository: repo,
    tempDir: tempDir,
    platformShareDirs: [platformDir],
    sharer: sharer,
  );

  test('shares decrypted content, then deletes it', () async {
    File? seen;
    final svc = service((file, _, _) async {
      seen = file;
      expect(file.readAsBytesSync(), payload);
    });
    await svc.share(id, fileName: 'Invoice.pdf');
    svc.dispose();

    expect(seen!.path.endsWith('/Invoice.pdf'), isTrue);
    expect(seen!.existsSync(), isFalse);
    expect(tempDir.listSync(), isEmpty);
  });

  test('deletes plaintext when the share fails', () async {
    final svc = service((_, _, _) async => throw StateError('share failed'));
    await expectLater(svc.share(id, fileName: 'a.pdf'), throwsStateError);
    svc.dispose();
    expect(tempDir.listSync(), isEmpty);
  });

  test('resume does not purge while a share is in flight', () async {
    late ShareService svc;
    svc = service((file, _, _) async {
      File('${platformDir.path}/copy.pdf').writeAsBytesSync([1, 2, 3]);
      await svc.onAppResumed(); // e.g. iOS bounce while the sheet is open
      expect(file.existsSync(), isTrue);
      expect(platformDir.listSync(), isNotEmpty);
    });
    await svc.share(id, fileName: 'a.pdf');

    await svc.onAppResumed(); // user returned after sharing
    svc.dispose();
    expect(platformDir.listSync(), isEmpty);
  });

  test('sanitises file names', () {
    expect(ShareService.sanitizeFileName('../../etc/passwd'), '_.._etc_passwd');
    expect(ShareService.sanitizeFileName('  '), 'document.pdf');
    expect(ShareService.sanitizeFileName('a\nb.pdf'), 'a_b.pdf');
  });
}
