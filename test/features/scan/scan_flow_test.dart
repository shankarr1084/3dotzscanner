import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/features/scan/scan_flow.dart';

import '../../helpers/memory_key_store.dart';

class _Capture implements PageCapture {
  _Capture(this.pages);
  final List<Uint8List>? pages;
  @override
  Future<List<Uint8List>?> capture() async => pages;
}

class _Editor implements PageEditor {
  _Editor({this.cancelAt});
  final int? cancelAt;
  int _calls = 0;

  @override
  Future<Uint8List?> edit(Uint8List image) async {
    if (_calls++ == cancelAt) return null;
    return Uint8List.fromList(image.reversed.toList());
  }
}

void main() {
  late Directory dir;
  late DocumentRepository repo;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('scan_test');
    repo = DocumentRepository(root: dir, encryption: testEncryption());
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Uint8List page(int seed) =>
      Uint8List.fromList(List.generate(100, (i) => (i + seed) % 256));

  test('saves every edited page encrypted, in order', () async {
    final pages = [page(1), page(2)];
    final expected = pages.map((p) => p.reversed.toList()).toList();
    final ids = await ScanFlow(
      capture: _Capture(pages),
      editor: _Editor(),
      repository: repo,
    ).run();

    expect(ids, hasLength(2));
    expect(await repo.read(ids[0]), expected[0]);
    expect(await repo.read(ids[1]), expected[1]);
  });

  test('cancel at capture saves nothing', () async {
    final ids = await ScanFlow(
      capture: _Capture(null),
      editor: _Editor(),
      repository: repo,
    ).run();
    expect(ids, isEmpty);
    expect(await repo.listIds(), isEmpty);
  });

  test('cancel mid-edit rolls back saved pages', () async {
    final ids = await ScanFlow(
      capture: _Capture([page(1), page(2), page(3)]),
      editor: _Editor(cancelAt: 2),
      repository: repo,
    ).run();
    expect(ids, isEmpty);
    expect(await repo.listIds(), isEmpty);
  });
}
