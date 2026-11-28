// Generates the placeholder app icon for Android, iOS and the Play listing.
//
//   dart run tool/generate_icons.dart
//
// Design: a white document (cut corner, three text lines, three dots for
// "3dotz") inside scanner viewfinder corners, on the app's blue. Drawn at
// 2048 px and scaled down (supersampling) for smooth edges. Replace with a
// designed icon before launch if you like; then delete this script.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart' as img;

const _master = 2048;
final _blueTop = img.ColorRgba8(0x3A, 0x6E, 0xA0, 255);
final _blueBottom = img.ColorRgba8(0x22, 0x47, 0x6E, 255);
final _accent = img.ColorRgba8(0x2F, 0x5D, 0x8A, 255);
final _white = img.ColorRgba8(255, 255, 255, 255);
final _lines = img.ColorRgba8(0xB4, 0xC6, 0xDA, 255);
final _fold = img.ColorRgba8(0xD5, 0xE1, 0xEE, 255);
final _clear = img.ColorRgba8(0, 0, 0, 0);

void main() {
  final root = Directory.current.path;
  if (!File('$root/pubspec.yaml').existsSync()) {
    stderr.writeln('Run from the project root.');
    exit(1);
  }

  // Full-bleed square: iOS (opaque, iOS rounds it) and the Play listing.
  final full = _canvas(opaque: true)..let(_gradient);
  _artwork(full, inset: 0.0, scale: 1.0);

  // Legacy Android icon: rounded square on transparent.
  final legacy = _canvas();
  final legacyBg = _canvas()..let(_gradient);
  _roundedMask(legacyBg, radius: 0.22, inset: 0.04);
  img.compositeImage(legacy, legacyBg);
  _artwork(legacy, inset: 0.04, scale: 0.92);

  // Adaptive foreground (108 dp canvas): artwork only, kept inside the
  // 66 dp safe circle so round launcher masks never clip the corners.
  final foreground = _canvas();
  _artwork(foreground, inset: 0.0, scale: 0.5);

  // Themed (monochrome) icon: the shapes' alpha is what Android uses.
  final mono = _canvas();
  _artwork(mono, inset: 0.0, scale: 0.5, monochrome: true);

  final res = '$root/android/app/src/main/res';
  const legacyDp = {
    'mdpi': 48,
    'hdpi': 72,
    'xhdpi': 96,
    'xxhdpi': 144,
    'xxxhdpi': 192,
  };
  for (final e in legacyDp.entries) {
    _write(legacy, e.value, '$res/mipmap-${e.key}/ic_launcher.png');
    final adaptive = e.value * 108 ~/ 48;
    _write(
      foreground,
      adaptive,
      '$res/mipmap-${e.key}/ic_launcher_foreground.png',
    );
    _write(mono, adaptive, '$res/mipmap-${e.key}/ic_launcher_monochrome.png');
  }

  // iOS: every size listed in the asset catalogue, without alpha.
  final iconSet = '$root/ios/Runner/Assets.xcassets/AppIcon.appiconset';
  final contents =
      jsonDecode(File('$iconSet/Contents.json').readAsStringSync())
          as Map<String, Object?>;
  for (final entry
      in (contents['images']! as List<Object?>).cast<Map<String, Object?>>()) {
    final name = entry['filename'] as String?;
    if (name == null) continue;
    final points = double.parse((entry['size']! as String).split('x').first);
    final scale = int.parse((entry['scale']! as String).replaceAll('x', ''));
    _write(full, (points * scale).round(), '$iconSet/$name', opaque: true);
  }

  // Store listing icon for Google Play (upload by hand).
  _write(full, 512, '$root/docs/store/play-icon-512.png', opaque: true);
  stdout.writeln('Icons written.');
}

img.Image _canvas({bool opaque = false}) =>
    img.Image(width: _master, height: _master, numChannels: 4)
      ..clear(opaque ? _white : _clear);

void _gradient(img.Image c) {
  for (var y = 0; y < c.height; y++) {
    final t = y / (c.height - 1);
    final col = img.ColorRgba8(
      (_blueTop.r + (_blueBottom.r - _blueTop.r) * t).round(),
      (_blueTop.g + (_blueBottom.g - _blueTop.g) * t).round(),
      (_blueTop.b + (_blueBottom.b - _blueTop.b) * t).round(),
      255,
    );
    for (var x = 0; x < c.width; x++) {
      c.setPixel(x, y, col);
    }
  }
}

/// Clears everything outside a rounded square (radius as a fraction).
void _roundedMask(
  img.Image c, {
  required double radius,
  required double inset,
}) {
  final n = c.width.toDouble();
  final lo = n * inset, hi = n * (1 - inset), r = (hi - lo) * radius;
  for (var y = 0; y < c.height; y++) {
    for (var x = 0; x < c.width; x++) {
      final cx = x.clamp(lo + r, hi - r).toDouble();
      final cy = y.clamp(lo + r, hi - r).toDouble();
      final outside =
          x < lo ||
          x > hi ||
          y < lo ||
          y > hi ||
          math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy)) > r;
      if (outside) c.setPixel(x, y, _clear);
    }
  }
}

/// Draws the artwork centred, occupying [scale] of the canvas.
void _artwork(
  img.Image c, {
  required double inset,
  required double scale,
  bool monochrome = false,
}) {
  final n = c.width.toDouble();
  final box = n * scale;
  final ox = (n - box) / 2, oy = (n - box) / 2;
  int px(double fx) => (ox + fx * box).round();
  int py(double fy) => (oy + fy * box).round();
  final ink = _white;
  // Monochrome: lines and dots are cut out of the document (transparent),
  // which needs drawing without alpha blending.
  final hole = monochrome ? _clear : null;

  // Viewfinder corners.
  const t = 0.04, len = 0.2, lo = 0.1, hi = 0.9;
  for (final (x, y, dx, dy) in [
    (lo, lo, 1, 1),
    (hi, lo, -1, 1),
    (lo, hi, 1, -1),
    (hi, hi, -1, -1),
  ]) {
    img.fillRect(
      c,
      x1: px(x),
      y1: py(y),
      x2: px(x + dx * len),
      y2: py(y + dy * t),
      color: ink,
      radius: box * t / 2,
    );
    img.fillRect(
      c,
      x1: px(x),
      y1: py(y),
      x2: px(x + dx * t),
      y2: py(y + dy * len),
      color: ink,
      radius: box * t / 2,
    );
  }

  // Document with a cut top-right corner.
  const l = 0.27, r = 0.73, top = 0.2, bottom = 0.8, cut = 0.12;
  img.fillPolygon(
    c,
    vertices: [
      img.Point(px(l), py(top)),
      img.Point(px(r - cut), py(top)),
      img.Point(px(r), py(top + cut)),
      img.Point(px(r), py(bottom)),
      img.Point(px(l), py(bottom)),
    ],
    color: ink,
  );
  if (!monochrome) {
    img.fillPolygon(
      c,
      vertices: [
        img.Point(px(r - cut), py(top)),
        img.Point(px(r - cut), py(top + cut)),
        img.Point(px(r), py(top + cut)),
      ],
      color: _fold,
    );
  }

  // Text lines and the three dots.
  for (final (y, w) in [(0.36, 0.3), (0.45, 0.34), (0.54, 0.22)]) {
    img.fillRect(
      c,
      x1: px(0.33),
      y1: py(y),
      x2: px(0.33 + w),
      y2: py(y + 0.04),
      color: hole ?? _lines,
      radius: hole == null ? box * 0.02 : 0,
      alphaBlend: hole == null,
    );
  }
  for (final x in [0.39, 0.5, 0.61]) {
    img.fillCircle(
      c,
      x: px(x),
      y: py(0.68),
      radius: (box * 0.04).round(),
      color: hole ?? _accent,
      antialias: hole == null,
      blend: hole == null ? img.BlendMode.alpha : img.BlendMode.direct,
    );
  }
}

void _write(img.Image master, int size, String path, {bool opaque = false}) {
  var out = img.copyResize(
    master,
    width: size,
    height: size,
    interpolation: img.Interpolation.average,
  );
  if (opaque) out = out.convert(numChannels: 3);
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(img.encodePng(out));
}

extension<T> on T {
  T let(void Function(T) f) {
    f(this);
    return this;
  }
}
