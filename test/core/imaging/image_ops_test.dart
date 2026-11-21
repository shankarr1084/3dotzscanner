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
}
