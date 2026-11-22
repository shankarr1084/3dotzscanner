import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/data/annotations.dart';
import 'package:scanner/features/annotate/annotation_painter.dart';

void main() {
  testWidgets('thumbnail shows the annotations', (tester) async {
    final page = img.Image(width: 800, height: 1000);
    for (final p in page) {
      p.setRgb(255, 255, 255);
    }
    final jpeg = img.encodeJpg(page);
    final thumb = await tester.runAsync(
      () => renderAnnotatedThumbnail(jpeg, const [
        InkStroke(
          points: [NPoint(0.1, 0.5), NPoint(0.9, 0.5)],
          color: InkColor.black,
          width: 0.02,
        ),
      ]),
    );
    final out = img.decodeJpg(thumb!)!;
    expect(out.width, 360);
    expect(out.exif.isEmpty, isTrue);
    final onStroke = out.getPixel(180, out.height ~/ 2);
    final offStroke = out.getPixel(180, out.height ~/ 4);
    expect(onStroke.r, lessThan(80), reason: 'stroke drawn');
    expect(offStroke.r, greaterThan(200), reason: 'page untouched elsewhere');
  });
}
