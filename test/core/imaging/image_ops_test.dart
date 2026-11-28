import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/core/imaging/image_ops.dart';

Uint8List jpeg(int w, int h, {bool withGps = false}) {
  final image = img.Image(width: w, height: h);
  for (final p in image) {
    // Dark "text" stripe on light paper with a lighting gradient.
    final paper = 170 + (p.x * 60 ~/ w);
    final v = (p.y > h * 0.4 && p.y < h * 0.6) ? 20 : paper;
    p.setRgb(v, v, v);
  }
  if (withGps) {
    image.exif.gpsIfd['GPSLatitudeRef'] = img.IfdValueAscii('N');
    image.exif.imageIfd['Model'] = img.IfdValueAscii('SecretPhone');
  }
  return img.encodeJpg(image);
}

void main() {
  test('rotation swaps dimensions', () {
    final out = img.decodeJpg(
      ImageOps.applySync(jpeg(40, 20), const EditParams(quarterTurns: 1)),
    )!;
    expect([out.width, out.height], [20, 40]);
  });

  test('crop uses normalised coordinates', () {
    final out = img.decodeJpg(
      ImageOps.applySync(
        jpeg(100, 50),
        const EditParams(crop: NormalizedRect(0.1, 0.2, 0.6, 1)),
      ),
    )!;
    expect([out.width, out.height], [50, 40]);
  });

  test('black & white output is (near) binary and keeps the text', () {
    final grey = img.grayscale(img.decodeJpg(jpeg(64, 64))!);
    final bw = ImageOps.adaptiveThreshold(grey);
    final values = {for (final p in bw) p.r.toInt()};
    expect(values, {0, 255});
    expect(bw.getPixel(32, 32).r, 0); // text stripe
    expect(bw.getPixel(32, 5).r, 255); // paper, despite the gradient
  });

  test('output carries no EXIF metadata', () {
    final src = jpeg(32, 32, withGps: true);
    expect(img.decodeJpg(src)!.exif.isEmpty, isFalse);
    final out = ImageOps.applySync(src, const EditParams());
    expect(img.decodeJpg(out)!.exif.isEmpty, isTrue);
  });

  test('thumbnail is downscaled', () async {
    final thumb = img.decodeJpg(
      await const ImageOps().thumbnail(jpeg(1000, 500)),
    )!;
    expect(thumb.width, ImageOps.thumbnailWidth);
  });

  test('undecodable input throws ImageDecodeException', () {
    expect(
      () =>
          ImageOps.applySync(Uint8List.fromList([1, 2, 3]), const EditParams()),
      throwsA(isA<ImageDecodeException>()),
    );
  });

  group('redaction', () {
    img.Image white(int w, int h) {
      final image = img.Image(width: w, height: h);
      for (final p in image) {
        p.setRgb(250, 250, 250);
      }
      return image;
    }

    test('blacks out the box and leaves the rest', () {
      final out = ImageOps.applyToImage(
        white(100, 100),
        const EditParams(redactions: [NormalizedRect(0.2, 0.2, 0.5, 0.4)]),
      );
      expect(out.getPixel(30, 30).r, 0);
      expect(out.getPixel(49, 39).r, 0);
      expect(out.getPixel(10, 10).r, 250);
      expect(out.getPixel(60, 30).r, 250);
    });

    test('stays black after filters and brightness', () {
      for (final filter in PageFilter.values) {
        final out = ImageOps.applyToImage(
          white(80, 80),
          EditParams(
            filter: filter,
            brightness: 1,
            redactions: const [NormalizedRect(0, 0, 0.5, 0.5)],
          ),
        );
        expect(out.getPixel(10, 10).r, 0, reason: filter.name);
      }
    });

    test('box is mapped into the crop', () {
      // Crop to the right half; the box covers x 0.6..0.8 of the full image,
      // i.e. 0.2..0.6 of the cropped one.
      final out = ImageOps.applyToImage(
        white(100, 50),
        const EditParams(
          crop: NormalizedRect(0.5, 0, 1, 1),
          redactions: [NormalizedRect(0.6, 0, 0.8, 1)],
        ),
      );
      expect(out.width, 50);
      expect(out.getPixel(15, 25).r, 0);
      expect(out.getPixel(5, 25).r, 250);
      expect(out.getPixel(35, 25).r, 250);
    });

    test('box outside the crop is ignored', () {
      expect(
        const NormalizedRect(
          0,
          0,
          0.2,
          0.2,
        ).relativeTo(const NormalizedRect(0.5, 0.5, 1, 1)),
        isNull,
      );
    });

    test('rotating the box follows a clockwise page turn', () {
      // Top-left corner of a page ends up top-right after turning clockwise.
      final r = const NormalizedRect(0, 0, 0.2, 0.1).rotatedClockwise();
      expect([r.left, r.top, r.right, r.bottom], [0.9, 0, 1, 0.2]);

      final src = white(40, 20);
      final rotatedFirst = ImageOps.applyToImage(
        src,
        EditParams(quarterTurns: 1, redactions: [r]),
      );
      expect(rotatedFirst.getPixel(19, 0).r, 0); // top-right is black
      expect(rotatedFirst.getPixel(0, 0).r, 250);
    });

    test('isIdentity is false with redactions', () {
      expect(
        const EditParams(redactions: [NormalizedRect(0, 0, 1, 1)]).isIdentity,
        isFalse,
      );
    });
  });

  test('No shadow evens out a shadowed page and keeps the text dark', () {
    // Paper lit from the right: 120 (deep shadow) on the left to 235 on the
    // right, with dark text strokes on both sides.
    const w = 600, h = 400;
    final page = img.Image(width: w, height: h);
    bool text(int x, int y) => (y % 40 < 4) && (x % 100 < 60);
    for (final p in page) {
      final paper = 120 + (p.x * 115 ~/ w);
      final v = text(p.x, p.y) ? paper ~/ 4 : paper;
      p.setRgb(v, v, v);
    }
    final out = ImageOps.applyToImage(
      page,
      const EditParams(filter: PageFilter.removeShadows),
    );
    int at(int x, int y) => out.getPixel(x, y).r.toInt();
    // Paper: both sides close to white, despite a 115-level gradient.
    expect(at(30, 20), greaterThan(225));
    expect(at(570, 20), greaterThan(225));
    expect((at(30, 20) - at(570, 20)).abs(), lessThan(20));
    // Text: still dark on both sides.
    expect(at(30, 1), lessThan(90));
    expect(at(530, 1), lessThan(90));
    expect([out.width, out.height], [w, h]);
  });

  test('No shadow keeps colour', () {
    final page = img.Image(width: 300, height: 300);
    for (final p in page) {
      // Blue handwriting-like strokes, 3 px wide.
      final stroke = p.y % 30 < 3 && p.x > 60 && p.x < 240;
      if (stroke) {
        p.setRgb(40, 60, 200); // blue ink
      } else {
        p.setRgb(200, 195, 185);
      }
    }
    final out = ImageOps.removeShadows(page);
    final ink = out.getPixel(120, 121);
    expect(ink.b, greaterThan(ink.r + 80));
    expect(out.getPixel(10, 10).r, greaterThan(240));
  });

  test('long image stacks pages at one width, without metadata', () {
    final out = img.decodeJpg(
      ImageOps.longImageSync([jpeg(400, 600, withGps: true), jpeg(800, 400)]),
    )!;
    expect(out.width, ImageOps.longImageWidth);
    // 1080 * 1.5 + 12 gap + 1080 * 0.5
    expect(out.height, 1620 + 12 + 540);
    expect(out.exif.gpsIfd.isEmpty, isTrue);
  });

  test('long image narrows very long documents to bound memory', () {
    final pages = [for (var i = 0; i < 40; i++) jpeg(100, 200)];
    final out = img.decodeJpg(ImageOps.longImageSync(pages))!;
    expect(
      out.width * out.height,
      lessThanOrEqualTo(ImageOps.longImageMaxPixels),
    );
    expect(out.width, lessThan(ImageOps.longImageWidth));
  });
}
