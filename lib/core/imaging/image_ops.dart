import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

enum PageFilter { original, greyscale, blackWhite, magicColour, removeShadows }

/// How hard "Compress document" shrinks stored pages (in place; the
/// original resolution is not kept).
enum PageCompression {
  medium(
    'Medium',
    'About 180 dpi. Still sharp on screen and for most printing.',
    maxSide: 2100,
    quality: 72,
  ),
  strong(
    'Strong',
    'About 140 dpi. Smallest; fine for reading and email.',
    maxSide: 1600,
    quality: 58,
  );

  const PageCompression(
    this.label,
    this.description, {
    required this.maxSide,
    required this.quality,
  });

  final String label;
  final String description;
  final int maxSide;
  final int quality;
}

/// Crop rectangle in normalised coordinates (0..1) of the *rotated* image.
class NormalizedRect {
  const NormalizedRect(this.left, this.top, this.right, this.bottom)
    : assert(left < right && top < bottom);

  static const full = NormalizedRect(0, 0, 1, 1);

  final double left, top, right, bottom;

  bool get isFull => left <= 0 && top <= 0 && right >= 1 && bottom >= 1;

  double get width => right - left;
  double get height => bottom - top;

  /// The same area after the image is turned a quarter clockwise.
  NormalizedRect rotatedClockwise() =>
      NormalizedRect(1 - bottom, left, 1 - top, right);

  /// This rectangle in the coordinates of [crop] (which is in the same space
  /// as this one), clipped to it; null if they don't overlap.
  NormalizedRect? relativeTo(NormalizedRect crop) {
    final l = ((left - crop.left) / crop.width).clamp(0.0, 1.0);
    final t = ((top - crop.top) / crop.height).clamp(0.0, 1.0);
    final r = ((right - crop.left) / crop.width).clamp(0.0, 1.0);
    final b = ((bottom - crop.top) / crop.height).clamp(0.0, 1.0);
    return l < r && t < b ? NormalizedRect(l, t, r, b) : null;
  }

  @override
  bool operator ==(Object other) =>
      other is NormalizedRect &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);
}

/// Everything the page editor can change. Applied in a fixed order:
/// rotate -> crop -> filter -> brightness/contrast -> redact.
class EditParams {
  const EditParams({
    this.quarterTurns = 0,
    this.crop = NormalizedRect.full,
    this.filter = PageFilter.original,
    this.brightness = 0,
    this.contrast = 0,
    this.redactions = const [],
  });

  /// Clockwise quarter turns, 0..3.
  final int quarterTurns;
  final NormalizedRect crop;
  final PageFilter filter;

  /// -1..1, 0 means unchanged.
  final double brightness;

  /// -1..1, 0 means unchanged.
  final double contrast;

  /// Areas to black out, in the same space as [crop] (the rotated,
  /// uncropped image). Painted last with opaque black, so the original
  /// pixels are gone from the saved page (true redaction, not an overlay).
  final List<NormalizedRect> redactions;

  bool get isIdentity =>
      quarterTurns % 4 == 0 &&
      crop.isFull &&
      filter == PageFilter.original &&
      brightness == 0 &&
      contrast == 0 &&
      redactions.isEmpty;

  EditParams copyWith({
    int? quarterTurns,
    NormalizedRect? crop,
    PageFilter? filter,
    double? brightness,
    double? contrast,
    List<NormalizedRect>? redactions,
  }) => EditParams(
    quarterTurns: quarterTurns ?? this.quarterTurns,
    crop: crop ?? this.crop,
    filter: filter ?? this.filter,
    brightness: brightness ?? this.brightness,
    contrast: contrast ?? this.contrast,
    redactions: redactions ?? this.redactions,
  );
}

class ImageDecodeException implements Exception {
  const ImageDecodeException();
  @override
  String toString() => 'ImageDecodeException';
}

/// Pure image operations. Every public method runs off the UI isolate.
///
/// All output is re-encoded JPEG without EXIF, so GPS position, device model
/// and capture time from the camera never reach storage or a share target.
class ImageOps {
  const ImageOps();

  static const jpegQuality = 88;
  static const thumbnailWidth = 360;
  static const previewMaxSide = 1400;

  /// Applies [params] at full resolution.
  Future<Uint8List> apply(Uint8List jpeg, EditParams params) =>
      Isolate.run(() => applySync(jpeg, params));

  /// Downscaled copy used as the editor's working image, so live previews
  /// stay fast. Orientation is baked in and EXIF dropped.
  ///
  /// The phone's own image decoder shrinks the photo while decoding, which
  /// is many times faster than decoding a 12 MP camera photo in Dart first
  /// (that took seconds after every capture). Photos with an EXIF rotation
  /// keep the Dart path, so the preview is turned exactly as the saved
  /// page (see [_decode]) and crop coordinates match.
  Future<Uint8List> preview(Uint8List jpeg) async {
    if (_isJpeg(jpeg) && _orientation(jpeg) <= 1) {
      try {
        return await _platformPreview(jpeg);
      } on Object {
        // Fall through to the Dart decoder.
      }
    }
    return Isolate.run(() => _encode(_fit(_decode(jpeg), previewMaxSide)));
  }

  static bool _isJpeg(Uint8List b) =>
      b.length > 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF;

  /// EXIF orientation (1 = upright; 0 if absent). Reads the header only.
  static int _orientation(Uint8List jpeg) {
    try {
      return img.decodeJpgExif(jpeg)?.imageIfd.orientation ?? 0;
    } on Object {
      return 9; // unreadable: take the Dart path
    }
  }

  static Future<Uint8List> _platformPreview(Uint8List jpeg) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(jpeg);
    final codec = await ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (w, h) {
        // Same factor on both sides: the aspect ratio is kept exactly.
        final s = math.min(1.0, previewMaxSide / math.max(w, h));
        return ui.TargetImageSize(
          width: math.max(1, (w * s).round()),
          height: math.max(1, (h * s).round()),
        );
      },
    );
    final ui.Image image;
    try {
      image = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    final ByteData? rgba;
    final int w = image.width, h = image.height;
    try {
      rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    } finally {
      image.dispose();
    }
    if (rgba == null) throw const ImageDecodeException();
    final pixels = rgba.buffer;
    return Isolate.run(
      () => _encode(
        img.Image.fromBytes(
          width: w,
          height: h,
          bytes: pixels,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        ).convert(numChannels: 3),
      ),
    );
  }

  Future<Uint8List> thumbnail(Uint8List jpeg) => Isolate.run(() {
    final src = _decode(jpeg);
    final thumb = src.width > thumbnailWidth
        ? img.copyResize(src, width: thumbnailWidth)
        : src;
    return _encode(thumb, quality: 75);
  });

  /// Any decodable image (e.g. a rendered PNG) to JPEG, without metadata.
  Future<Uint8List> reencodeJpeg(
    Uint8List bytes, {
    int quality = jpegQuality,
  }) => Isolate.run(() => _encode(_decode(bytes), quality: quality));

  /// Re-encodes a stored page smaller: longest side at most
  /// [PageCompression.maxSide], JPEG at its quality. Same aspect ratio, so
  /// annotations and text positions (normalised) still line up.
  Future<Uint8List> compress(Uint8List jpeg, PageCompression level) =>
      Isolate.run(
        () =>
            _encode(_fit(_decode(jpeg), level.maxSide), quality: level.quality),
      );

  /// Width of a long image (pages stacked vertically).
  static const longImageWidth = 1080;

  /// Upper bound on a long image's pixels (~60 MB while composing), so a
  /// long document can't exhaust memory on small phones.
  static const longImageMaxPixels = 20000000;

  /// Every page scaled to the same width and stacked top to bottom with a
  /// thin grey gap, as one JPEG (no metadata). All the work runs in one
  /// background isolate; pages are decoded one at a time, and very long
  /// documents get a narrower image to stay within [longImageMaxPixels].
  Future<Uint8List> longImage(List<Uint8List> pages) =>
      Isolate.run(() => longImageSync(pages));

  static Uint8List longImageSync(List<Uint8List> pages) {
    if (pages.isEmpty) throw ArgumentError.value(pages, 'pages');
    // Aspect ratios from the headers only (no full decode yet).
    final aspects = [
      for (final bytes in pages)
        switch (img.findDecoderForData(bytes)?.startDecode(bytes)) {
          null => throw const ImageDecodeException(),
          final info => info.height / info.width,
        },
    ];
    const gap = 12;
    int heightFor(int w) =>
        aspects.fold(0, (h, a) => h + (w * a).round()) +
        gap * (pages.length - 1);
    var width = longImageWidth;
    while (width > 200 && width * heightFor(width) > longImageMaxPixels) {
      width = (width * 0.9).round();
    }
    final canvas = img.Image(width: width, height: heightFor(width))
      ..clear(img.ColorRgb8(200, 200, 200));
    var y = 0;
    for (final (i, bytes) in pages.indexed) {
      final pageH = (width * aspects[i]).round();
      final scaled = img.copyResize(
        _decode(bytes),
        width: width,
        height: pageH,
        interpolation: img.Interpolation.average,
      );
      img.compositeImage(canvas, scaled, dstX: 0, dstY: y);
      y += pageH + gap;
    }
    return _encode(canvas, quality: 82);
  }

  /// Strips metadata, bakes in the orientation and shrinks the image so its
  /// longest side is at most [maxSide] (imported photos can be 50 MP+).
  Future<Uint8List> fitAndSanitize(Uint8List bytes, int maxSide) =>
      Isolate.run(() => _encode(_fit(_decode(bytes), maxSide)));

  /// Strips metadata and normalises orientation without other changes.
  Future<Uint8List> sanitize(Uint8List jpeg) =>
      Isolate.run(() => _encode(_decode(jpeg)));

  // ---- synchronous core (public for tests) --------------------------------

  static Uint8List applySync(Uint8List jpeg, EditParams p) =>
      _encode(applyToImage(_decode(jpeg), p));

  static img.Image applyToImage(img.Image src, EditParams p) {
    var out = src;
    final turns = p.quarterTurns % 4;
    if (turns != 0) out = img.copyRotate(out, angle: 90 * turns);
    if (!p.crop.isFull) out = _crop(out, p.crop);
    out = switch (p.filter) {
      PageFilter.original => out,
      PageFilter.greyscale => img.grayscale(out),
      PageFilter.blackWhite => adaptiveThreshold(img.grayscale(out)),
      PageFilter.removeShadows => removeShadows(out),
      PageFilter.magicColour => img.adjustColor(
        img.normalize(out, min: 0, max: 255),
        contrast: 1.25,
        saturation: 1.3,
        brightness: 1.05,
      ),
    };
    if (p.brightness != 0 || p.contrast != 0) {
      out = img.adjustColor(
        out,
        brightness: 1 + p.brightness.clamp(-1.0, 1.0) * 0.6,
        contrast: 1 + p.contrast.clamp(-1.0, 1.0) * 0.8,
      );
    }
    for (final r in p.redactions) {
      final area = r.relativeTo(p.crop);
      if (area != null) out = _blackOut(out, area);
    }
    return out;
  }

  /// Overwrites every pixel in [r] with opaque black (no blending).
  static img.Image _blackOut(img.Image src, NormalizedRect r) {
    final x1 = (r.left * src.width).floor().clamp(0, src.width);
    final y1 = (r.top * src.height).floor().clamp(0, src.height);
    final x2 = (r.right * src.width).ceil().clamp(0, src.width);
    final y2 = (r.bottom * src.height).ceil().clamp(0, src.height);
    if (x2 <= x1 || y2 <= y1) return src;
    return img.fillRect(
      src,
      x1: x1,
      y1: y1,
      x2: x2 - 1,
      y2: y2 - 1,
      color: img.ColorRgb8(0, 0, 0),
      alphaBlend: false,
    );
  }

  /// Flattens shadows and uneven lighting while keeping colour ("No
  /// shadow"): estimates the paper background at low resolution (a max
  /// filter removes text and lines, a blur smooths it), then divides each
  /// pixel by its background, so paper becomes white wherever it was lit
  /// from, and ink keeps its contrast relative to the paper around it.
  static img.Image removeShadows(img.Image src) {
    final rgb = src.numChannels == 3 && src.format == img.Format.uint8
        ? src
        : src.convert(numChannels: 3, format: img.Format.uint8);
    final w = rgb.width, h = rgb.height;
    final step = math.max(1, math.max(w, h) ~/ 256);
    var small = img.copyResize(
      rgb,
      width: math.max(1, w ~/ step),
      height: math.max(1, h ~/ step),
      interpolation: img.Interpolation.average,
    );
    // Window ≈ 4 % of the page: wider than text strokes, so they vanish
    // from the background. Solid areas bigger than that (large photos or
    // logos) are partly treated as background and lightened.
    small = _maxFilter(
      small,
      math.max(3, math.max(small.width, small.height) ~/ 50),
    );
    small = img.gaussianBlur(small, radius: 3);
    final bg = img
        .copyResize(
          small,
          width: w,
          height: h,
          interpolation: img.Interpolation.linear,
        )
        .toUint8List();
    final px = rgb.toUint8List();
    final out = Uint8List(px.length);
    for (var i = 0; i < px.length; i++) {
      // Divide by the background, then stretch so faint paper texture and
      // JPEG noise near white go fully white.
      final v = px[i] * 255 / math.max(bg[i], 24);
      out[i] = ((v - 25) * 255 / 215).round().clamp(0, 255);
    }
    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  /// Per-channel maximum over a (2r+1)² window: lightens away dark detail.
  /// Separable (rows, then columns).
  static img.Image _maxFilter(img.Image src, int r) {
    final w = src.width, h = src.height;
    final a = src.toUint8List();
    final tmp = Uint8List(a.length);
    final out = Uint8List(a.length);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        for (var c = 0; c < 3; c++) {
          var m = 0;
          for (var k = math.max(0, x - r); k <= math.min(w - 1, x + r); k++) {
            final v = a[(y * w + k) * 3 + c];
            if (v > m) m = v;
          }
          tmp[(y * w + x) * 3 + c] = m;
        }
      }
    }
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        for (var c = 0; c < 3; c++) {
          var m = 0;
          for (var k = math.max(0, y - r); k <= math.min(h - 1, y + r); k++) {
            final v = tmp[(k * w + x) * 3 + c];
            if (v > m) m = v;
          }
          out[(y * w + x) * 3 + c] = m;
        }
      }
    }
    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: out.buffer,
      numChannels: 3,
    );
  }

  /// Local-mean (Bradley) threshold on a greyscale image: text stays black
  /// and paper turns white even under uneven lighting, unlike a global
  /// threshold. Runs in O(pixels) using an integral image.
  ///
  /// Pixels darker than [darkFloor] are always black, so solid dark areas
  /// wider than the window (logos, thick headings) don't wash out to white.
  static img.Image adaptiveThreshold(
    img.Image grey, {
    double bias = 0.12,
    int darkFloor = 64,
  }) {
    final w = grey.width, h = grey.height;
    final lum = Uint8List(w * h);
    for (final px in grey) {
      lum[px.y * w + px.x] = px.r.toInt();
    }
    final integral = Uint32List((w + 1) * (h + 1));
    for (var y = 0; y < h; y++) {
      var rowSum = 0;
      for (var x = 0; x < w; x++) {
        rowSum += lum[y * w + x];
        integral[(y + 1) * (w + 1) + x + 1] =
            integral[y * (w + 1) + x + 1] + rowSum;
      }
    }
    final half = math.max(4, w ~/ 8) ~/ 2;
    final out = img.Image(width: w, height: h, numChannels: 1);
    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - half), y1 = math.min(h - 1, y + half);
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - half), x1 = math.min(w - 1, x + half);
        final count = (x1 - x0 + 1) * (y1 - y0 + 1);
        final sum =
            integral[(y1 + 1) * (w + 1) + x1 + 1] -
            integral[y0 * (w + 1) + x1 + 1] -
            integral[(y1 + 1) * (w + 1) + x0] +
            integral[y0 * (w + 1) + x0];
        final l = lum[y * w + x];
        final v = l < darkFloor || l * count < sum * (1 - bias) ? 0 : 255;
        out.setPixelRgb(x, y, v, v, v);
      }
    }
    return out;
  }

  static img.Image _crop(img.Image src, NormalizedRect r) {
    final x = (r.left.clamp(0.0, 1.0) * src.width).round();
    final y = (r.top.clamp(0.0, 1.0) * src.height).round();
    final right = (r.right.clamp(0.0, 1.0) * src.width).round();
    final bottom = (r.bottom.clamp(0.0, 1.0) * src.height).round();
    return img.copyCrop(
      src,
      x: x,
      y: y,
      width: math.max(1, right - x),
      height: math.max(1, bottom - y),
    );
  }

  static img.Image _fit(img.Image src, int maxSide) {
    if (math.max(src.width, src.height) <= maxSide) return src;
    return src.width >= src.height
        ? img.copyResize(src, width: maxSide)
        : img.copyResize(src, height: maxSide);
  }

  static img.Image _decode(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) throw const ImageDecodeException();
    return img.bakeOrientation(decoded);
  }

  static Uint8List _encode(img.Image image, {int quality = jpegQuality}) {
    image.exif = img.ExifData();
    return img.encodeJpg(image, quality: quality);
  }
}
