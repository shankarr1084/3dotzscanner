import 'dart:io';

import 'package:cunning_document_scanner/cunning_document_scanner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/features/scan/cunning_page_capture.dart';

void main() {
  late Directory dir;
  var cleaned = 0;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('capture_test');
    cleaned = 0;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  File page(String name, List<int> bytes) =>
      File('${dir.path}/$name')..writeAsBytesSync(bytes);

  test('reads pages in order and deletes the plugin files', () async {
    final a = page('a.jpg', [1, 2]);
    final b = page('b.jpg', [3]);
    final capture = CunningPageCapture.custom(
      scan: () async => ScanResult(images: [a.path, b.path]),
      clean: () async => cleaned++,
    );

    final pages = await capture.capture();
    expect(pages, [
      [1, 2],
      [3],
    ]);
    expect(a.existsSync(), isFalse);
    expect(b.existsSync(), isFalse);
    expect(cleaned, 1);
  });

  test('cancel returns null and still cleans up', () async {
    final capture = CunningPageCapture.custom(
      scan: () async => null,
      clean: () async => cleaned++,
    );
    expect(await capture.capture(), isNull);
    expect(cleaned, 1);
  });

  test('a read error still deletes every file', () async {
    final a = page('a.jpg', [1]);
    final capture = CunningPageCapture.custom(
      scan: () async => ScanResult(images: [a.path, '${dir.path}/missing.jpg']),
      clean: () async => cleaned++,
    );
    await expectLater(capture.capture(), throwsA(isA<FileSystemException>()));
    expect(a.existsSync(), isFalse);
    expect(cleaned, 1);
  });

  test('asks for camera access before the scan starts', () async {
    final order = <String>[];
    final capture = CunningPageCapture.custom(
      beforeScan: () async => order.add('permission'),
      scan: () async {
        order.add('scan');
        return null;
      },
      clean: () async => cleaned++,
    );
    await capture.capture();
    expect(order, ['permission', 'scan']);
  });
}
