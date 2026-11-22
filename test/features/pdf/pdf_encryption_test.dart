import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/features/pdf/pdf_aes256_encryption.dart';
import 'package:scanner/features/pdf/pdf_builder.dart';

Uint8List jpeg() {
  final image = img.Image(width: 300, height: 400);
  for (final p in image) {
    p.setRgb(120, 160, 200);
  }
  return img.encodeJpg(image);
}

void dump(String name, Uint8List pdf) {
  final dir = Platform.environment['PDF_CHECK_DIR'];
  if (dir != null) File('$dir/$name.pdf').writeAsBytesSync(pdf);
}

void main() {
  test('encrypted PDF declares AES-256 R6 and hides content', () async {
    final pdf = await PdfBuilder.buildSync(
      [jpeg(), jpeg()],
      const PdfExportOptions(watermark: 'SECRETMARK', password: 'pa55-word'),
      compress: false,
    );
    dump('encrypted', pdf);
    final text = String.fromCharCodes(pdf);
    expect(text, matches(RegExp(r'/Filter\s*/Standard')));
    expect(text, matches(RegExp(r'/V\s+5\b')));
    expect(text, matches(RegExp(r'/R\s+6\b')));
    expect(text, matches(RegExp(r'/CFM\s*/AESV3')));
    // Content streams are encrypted: the watermark text is not readable.
    expect(text, isNot(contains('SECRETMARK')));
  });

  test('two exports with the same password differ (random keys/IVs)', () async {
    const options = PdfExportOptions(password: 'same-pass');
    final a = await PdfBuilder.buildSync([jpeg()], options);
    final b = await PdfBuilder.buildSync([jpeg()], options);
    expect(a, isNot(b));
  });

  test('password rules', () {
    expect(PdfAes256Encryption.isValidPassword('abcd'), isTrue);
    expect(PdfAes256Encryption.isValidPassword('abc'), isFalse);
    expect(PdfAes256Encryption.isValidPassword('pässword'), isFalse);
    expect(PdfAes256Encryption.isValidPassword('a' * 128), isFalse);
  });

  test('hash (Algorithm 2.B) is deterministic and salt-dependent', () {
    final pw = Uint8List.fromList('test'.codeUnits);
    final salt = Uint8List.fromList(List.generate(8, (i) => i));
    final h1 = PdfAes256Encryption.hash(pw, salt, Uint8List(0));
    final h2 = PdfAes256Encryption.hash(pw, salt, Uint8List(0));
    final h3 = PdfAes256Encryption.hash(
      pw,
      Uint8List.fromList(List.generate(8, (i) => i + 1)),
      Uint8List(0),
    );
    expect(h1, hasLength(32));
    expect(h1, h2);
    expect(h1, isNot(h3));
  });
}
