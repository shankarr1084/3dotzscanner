import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/data/annotations.dart';
import 'package:scanner/data/ocr_text.dart';
import 'package:scanner/features/pdf/pdf_builder.dart';

Uint8List jpeg(int w, int h, {bool withExif = false}) {
  final image = img.Image(width: w, height: h);
  for (final p in image) {
    p.setRgb(200, 200, 200);
  }
  if (withExif) image.exif.imageIfd['Model'] = img.IfdValueAscii('SpyPhone');
  return img.encodeJpg(image);
}

/// Writes the PDF where an external checker (pypdf) can inspect it when
/// PDF_CHECK_DIR is set; otherwise does nothing.
void dump(String name, Uint8List pdf) {
  final dir = Platform.environment['PDF_CHECK_DIR'];
  if (dir != null) File('$dir/$name.pdf').writeAsBytesSync(pdf);
}

/// (width, height) of every page, in document order.
List<(double, double)> mediaBoxes(String pdf) => [
  for (final m in RegExp(
    r'/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)\s*\]',
  ).allMatches(pdf))
    (double.parse(m[1]!), double.parse(m[2]!)),
];

void main() {
  test('one PDF page per scan, landscape scans get landscape pages', () async {
    final pdf = await PdfBuilder.buildSync([
      jpeg(600, 800),
      jpeg(800, 600),
    ], const PdfExportOptions());
    dump('two_pages', pdf);
    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
    final text = String.fromCharCodes(
      (await PdfBuilder.buildSync(
        [jpeg(600, 800), jpeg(800, 600)],
        const PdfExportOptions(),
        compress: false,
      )),
    );
    expect(RegExp(r'/Type\s*/Page\b').allMatches(text), hasLength(2));
    // A4 portrait then landscape (595.28 x 841.89 pt).
    final boxes = mediaBoxes(text);
    expect(boxes[0].$1, closeTo(595.28, 0.01));
    expect(boxes[0].$2, closeTo(841.89, 0.01));
    expect(boxes[1].$1, closeTo(841.89, 0.01));
    expect(boxes[1].$2, closeTo(595.28, 0.01));
  });

  test('no document metadata and no EXIF in the output', () async {
    final pdf = await PdfBuilder.buildSync(
      [jpeg(400, 400, withExif: true)],
      const PdfExportOptions(),
      compress: false,
    );
    dump('metadata', pdf);
    final text = String.fromCharCodes(pdf);
    for (final key in [
      '/Info',
      '/Producer',
      '/Creator',
      '/Author',
      '/CreationDate',
      '/Metadata',
    ]) {
      expect(text, isNot(contains(key)), reason: key);
    }
    expect(text, isNot(contains('SpyPhone')));
    expect(text, isNot(contains('Exif')));
  });

  test('smaller presets produce smaller files', () async {
    final big = jpeg(3000, 4000);
    final high = await PdfBuilder.buildSync([
      big,
    ], const PdfExportOptions(quality: PdfQuality.high));
    final small = await PdfBuilder.buildSync([
      big,
    ], const PdfExportOptions(quality: PdfQuality.small));
    expect(small.length, lessThan(high.length));
  });

  test('fit page size matches the image aspect ratio', () async {
    final text = String.fromCharCodes(
      await PdfBuilder.buildSync(
        [jpeg(500, 1000)],
        const PdfExportOptions(pageSize: PdfPageSize.fit),
        compress: false,
      ),
    );
    final (w, h) = mediaBoxes(text).single;
    expect(h / w, closeTo(2, 0.01));
  });

  test('undecodable page is rejected', () {
    expect(
      PdfBuilder.buildSync([
        Uint8List.fromList([1, 2, 3]),
      ], const PdfExportOptions()),
      throwsA(isA<FormatException>()),
    );
  });

  test('watermark text is drawn on every page', () async {
    final pdf = await PdfBuilder.buildSync(
      [jpeg(400, 600), jpeg(600, 400)],
      const PdfExportOptions(watermark: 'For bank use only'),
      compress: false,
    );
    dump('watermark', pdf);
    final text = String.fromCharCodes(pdf);
    expect(text, contains('/Helvetica-Bold'));
    // Each word is drawn once per page (the library emits one TJ per word).
    for (final word in ['For', 'bank', 'use', 'only']) {
      expect('($word)'.allMatches(text), hasLength(2), reason: word);
    }
  });

  test('watermark outside Latin-1 is rejected', () {
    expect(PdfExportOptions.isSupportedWatermark('Copy – 22 Nov'), isFalse);
    expect(PdfExportOptions.isSupportedWatermark('Copie réservée'), isTrue);
    expect(
      PdfBuilder.buildSync([
        jpeg(10, 10),
      ], const PdfExportOptions(watermark: 'நகல்')),
      throwsArgumentError,
    );
  });

  test('recognised text becomes an invisible, searchable layer', () async {
    const lines = [
      OcrLine(
        text: 'Invoice 4711',
        left: 0.1,
        top: 0.1,
        width: 0.5,
        height: 0.05,
      ),
      OcrLine(text: 'Total due', left: 0.1, top: 0.8, width: 0.3, height: 0.04),
      OcrLine(text: 'நகல் only', left: 0.1, top: 0.5, width: 0.3, height: 0.04),
    ];
    final pdf = await PdfBuilder.buildSync(
      [jpeg(600, 800), jpeg(600, 800)],
      const PdfExportOptions(pageSize: PdfPageSize.fit),
      text: [lines, null],
      compress: false,
    );
    dump('searchable', pdf);
    final text = String.fromCharCodes(pdf);
    expect(text, contains('(Invoice 4711)'));
    expect(text, contains('(Total due)'));
    expect(text, contains('(only)'), reason: 'Latin part kept');
    expect(text, contains('3 Tr'), reason: 'invisible render mode');
  });

  test('text list must match the page count', () {
    expect(
      PdfBuilder.buildSync([jpeg(10, 10)], const PdfExportOptions(), text: []),
      throwsArgumentError,
    );
  });

  test('annotations are flattened into the page as vector graphics', () async {
    final marks = <Annotation>[
      InkStroke(
        points: [
          for (var i = 0; i <= 20; i++)
            NPoint(0.1 + i * 0.02, 0.2 + (i.isEven ? 0 : 0.03)),
        ],
        color: InkColor.blue,
        width: 0.006,
      ),
      const InkStroke(
        points: [NPoint(0.1, 0.4), NPoint(0.8, 0.4)],
        color: InkColor.yellow,
        width: 0.03,
        highlighter: true,
      ),
      const TextNote(
        position: NPoint(0.1, 0.55),
        text: 'Approved 22/11',
        color: InkColor.red,
        size: 0.04,
      ),
      const SignatureStamp(
        rect: NRect(0.5, 0.75, 0.4, 0.12),
        strokes: [
          [
            NPoint(0, 0.8),
            NPoint(0.2, 0.1),
            NPoint(0.35, 0.9),
            NPoint(0.5, 0.2),
            NPoint(0.7, 0.8),
            NPoint(1, 0.3),
          ],
        ],
        color: InkColor.black,
      ),
    ];
    final pdf = await PdfBuilder.buildSync(
      [jpeg(600, 800)],
      const PdfExportOptions(pageSize: PdfPageSize.fit),
      annotations: [marks],
      compress: false,
    );
    dump('annotated', pdf);
    final text = String.fromCharCodes(pdf);
    expect(text, contains('(Approved 22/11)'));
    expect(
      RegExp(r' c\b').allMatches(text).length,
      greaterThan(10),
      reason: 'smoothed strokes are cubic curves',
    );
    expect(text, matches(RegExp(r'/BM\s*/Multiply')));
    expect(text, isNot(contains('/Annots')), reason: 'flattened, not a layer');
  });

  test('annotation list must match the page count', () {
    expect(
      PdfBuilder.buildSync(
        [jpeg(10, 10)],
        const PdfExportOptions(),
        annotations: [],
      ),
      throwsArgumentError,
    );
  });

  test('ID card layout puts two scans per A4 sheet at card size', () async {
    final pdf = String.fromCharCodes(
      await PdfBuilder.buildSync(
        [jpeg(856, 540), jpeg(856, 540), jpeg(540, 856)],
        const PdfExportOptions(layout: PdfLayout.idCard),
        compress: false,
      ),
    );
    dump('id_card', Uint8List.fromList(pdf.codeUnits));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf), hasLength(2));
    for (final box in mediaBoxes(pdf)) {
      expect(box.$1, closeTo(595.28, 0.01)); // always A4 portrait
      expect(box.$2, closeTo(841.89, 0.01));
    }
    // Images are drawn at ID-1 size: 85.6 x 54 mm = 242.6 x 153.0 pt.
    final draws = RegExp(r'([\d.]+) 0 0 ([\d.]+) [\d.]+ [\d.]+ cm')
        .allMatches(pdf)
        .map((m) => (double.parse(m[1]!), double.parse(m[2]!)))
        .where((s) => s.$1 > 100 && s.$2 > 100)
        .toList();
    expect(draws, hasLength(3));
    expect(draws[0].$1, closeTo(242.6, 0.5));
    expect(draws[0].$2, closeTo(153.0, 0.5));
    expect(draws[2].$1, closeTo(153.0, 0.5)); // portrait card turned
    expect(draws[2].$2, closeTo(242.6, 0.5));
  });
}
