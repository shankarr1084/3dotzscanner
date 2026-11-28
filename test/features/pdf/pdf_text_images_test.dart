import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/data/annotations.dart';
import 'package:scanner/features/pdf/pdf_text_images.dart';

void main() {
  testWidgets('rasterises text with Flutter, one image per distinct text', (
    tester,
  ) async {
    await tester.runAsync(() async {
      const note = TextNote(
        position: NPoint(0, 0),
        text: 'கையொப்பம்',
        color: InkColor.red,
        size: 0.05,
      );
      final images = await textImagesFor(
        watermark: 'நகல் மட்டும்',
        annotations: [
          [note, note], // same note twice: drawn once
          [
            const TextNote(
              position: NPoint(0, 0),
              text: 'Latin only',
              color: InkColor.red,
              size: 0.05,
            ),
          ],
        ],
      );
      expect(images.keys, {
        PdfTextImage.watermarkKey('நகல் மட்டும்'),
        PdfTextImage.noteKey(note),
      });
      final wm = images[PdfTextImage.watermarkKey('நகல் மட்டும்')]!;
      expect(wm.fontPx, 96);
      expect(wm.height, greaterThanOrEqualTo(96));
      expect(wm.width, greaterThan(wm.height));
      expect(wm.rgba.length, wm.width * wm.height * 4);
      // Something was actually drawn (not fully transparent).
      expect(
        [
          for (var i = 3; i < wm.rgba.length; i += 4) wm.rgba[i],
        ].any((a) => a > 0),
        isTrue,
      );
    });
  });
}
