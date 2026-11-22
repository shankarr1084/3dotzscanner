import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../core/imaging/image_ops.dart';
import '../../data/annotations.dart';

/// Paints annotations over a page image occupying the whole canvas. Shared
/// by the page viewer, the editor and thumbnail rendering, so they match.
class AnnotationPainter extends CustomPainter {
  AnnotationPainter(this.annotations, {this.selected});

  final List<Annotation> annotations;

  /// Highlighted with a dashed frame (moving / resizing in the editor).
  final Annotation? selected;

  @override
  void paint(Canvas canvas, Size size) {
    // Highlighters first, so pen strokes and signatures stay crisp on top.
    for (final a in annotations) {
      if (a is InkStroke && a.highlighter) paintAnnotation(canvas, size, a);
    }
    for (final a in annotations) {
      if (!(a is InkStroke && a.highlighter)) paintAnnotation(canvas, size, a);
    }
    final sel = selected;
    if (sel != null) _paintSelection(canvas, size, sel);
  }

  static void paintAnnotation(Canvas canvas, Size size, Annotation a) {
    switch (a) {
      case InkStroke():
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = a.highlighter ? StrokeCap.square : StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = a.width * size.width
          ..color = Color(
            a.color.argb,
          ).withValues(alpha: a.highlighter ? 0.38 : 1)
          ..blendMode = a.highlighter ? BlendMode.multiply : BlendMode.srcOver;
        canvas.drawPath(smoothPath(a.points, size, Offset.zero), paint);
      case TextNote():
        final tp = TextPainter(
          text: TextSpan(
            text: a.text,
            style: TextStyle(
              color: Color(a.color.argb),
              fontSize: a.size * size.height,
              fontFamily: 'Helvetica',
              height: 1.1,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(
          canvas,
          Offset(a.position.x * size.width, a.position.y * size.height),
        );
        tp.dispose();
      case SignatureStamp():
        final origin = Offset(
          a.rect.left * size.width,
          a.rect.top * size.height,
        );
        final box = Size(
          a.rect.width * size.width,
          a.rect.height * size.height,
        );
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          // Pen width scales with the signature's size.
          ..strokeWidth = (box.height * 0.045).clamp(0.6, 8.0)
          ..color = Color(a.color.argb);
        for (final s in a.strokes) {
          canvas.drawPath(smoothPath(s, box, origin), paint);
        }
    }
  }

  /// Quadratic curves through stroke midpoints: smooth ink from sparse
  /// touch samples. [unit] maps 0..1 coordinates; [origin] offsets them.
  static Path smoothPath(List<NPoint> pts, Size unit, Offset origin) {
    Offset o(NPoint p) => origin + Offset(p.x * unit.width, p.y * unit.height);
    final path = Path();
    if (pts.isEmpty) return path;
    final first = o(pts.first);
    path.moveTo(first.dx, first.dy);
    if (pts.length == 1) {
      path.lineTo(first.dx + 0.01, first.dy); // a dot
      return path;
    }
    for (var i = 1; i < pts.length - 1; i++) {
      final c = o(pts[i]), n = o(pts[i + 1]);
      path.quadraticBezierTo(c.dx, c.dy, (c.dx + n.dx) / 2, (c.dy + n.dy) / 2);
    }
    final last = o(pts.last);
    path.lineTo(last.dx, last.dy);
    return path;
  }

  void _paintSelection(Canvas canvas, Size size, Annotation a) {
    final rect = pixelBounds(a, size).inflate(4);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = const Color(0xFF1A73E8);
    canvas.drawRect(rect, paint);
    if (a is SignatureStamp) {
      canvas.drawCircle(
        rect.bottomRight,
        9,
        Paint()..color = const Color(0xFF1A73E8),
      );
      canvas.drawCircle(
        rect.bottomRight,
        6,
        Paint()..color = const Color(0xFFFFFFFF),
      );
    }
  }

  @override
  bool shouldRepaint(AnnotationPainter old) =>
      old.annotations != annotations || old.selected != selected;
}

/// Bounds of [a] in pixels on a page drawn at [size]. TextNote widths are
/// estimated in page-height units (font size), so they scale by height.
Rect pixelBounds(Annotation a, Size size) {
  final b = a.bounds;
  return Rect.fromLTWH(
    b.left * size.width,
    b.top * size.height,
    b.width * (a is TextNote ? size.height : size.width),
    b.height * size.height,
  );
}

/// Renders [jpeg] with [annotations] on top into a thumbnail JPEG (no EXIF),
/// so document grids show signatures and markings.
Future<Uint8List> renderAnnotatedThumbnail(
  Uint8List jpeg,
  List<Annotation> annotations, {
  int width = ImageOps.thumbnailWidth,
}) async {
  final codec = await ui.instantiateImageCodec(jpeg, targetWidth: width);
  final frame = await codec.getNextFrame();
  final image = frame.image;
  final size = Size(image.width.toDouble(), image.height.toDouble());
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawImage(image, Offset.zero, Paint());
  AnnotationPainter(annotations).paint(canvas, size);
  final rendered = await recorder.endRecording().toImage(
    image.width,
    image.height,
  );
  final png = await rendered.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  rendered.dispose();
  codec.dispose();
  return const ImageOps().reencodeJpeg(png!.buffer.asUint8List(), quality: 75);
}
