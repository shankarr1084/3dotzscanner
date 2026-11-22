import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/data/ocr_text.dart';

void main() {
  test('text is in reading order: rows top to bottom, left to right', () {
    const result = OcrResult([
      OcrLine(text: 'Total', left: 0.1, top: 0.50, width: 0.2, height: 0.04),
      OcrLine(text: '1200', left: 0.7, top: 0.505, width: 0.1, height: 0.04),
      OcrLine(text: 'Invoice', left: 0.1, top: 0.10, width: 0.3, height: 0.05),
    ]);
    expect(result.text, 'Invoice\nTotal\n1200');
  });
}
