import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/data/document_repository.dart';

import '../helpers/memory_key_store.dart';

void main() {
  late Directory dir;
  late DocumentRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('repo_test');
    repo = DocumentRepository(root: dir, encryption: testEncryption());
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('save, read, list, delete', () async {
    final data = Uint8List.fromList(List.generate(5000, (i) => i % 251));
    final id = await repo.save(data);

    expect(await repo.read(id), data);
    expect(await repo.listIds(), [id]);
    expect(await repo.hasAny(), isTrue);

    await repo.delete(id);
    expect(await repo.listIds(), isEmpty);
  });

  test('files on disk are not plaintext', () async {
    final data = Uint8List.fromList(List.filled(1000, 0x41));
    await repo.save(data);
    final onDisk = dir.listSync().whereType<File>().single.readAsBytesSync();
    expect(String.fromCharCodes(onDisk).contains('A' * 16), isFalse);
  });

  test('rejects ids that could escape the directory', () {
    expect(() => repo.read('../../etc/passwd'), throwsArgumentError);
  });
}
