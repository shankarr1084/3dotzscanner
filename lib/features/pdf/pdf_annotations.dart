import 'package:pdf/pdf.dart';

import '../../data/annotations.dart';
import 'pdf_text_images.dart';

/// Where BoxFit.contain placed the page image on a PDF page, and the mapping
/// from normalised image coordinates (origin top-left) to PDF user space
/// (origin bottom-left). Shared by annotations and the OCR text layer, so
/// both line up with the image.
class PageImageBox {
  factory PageImageBox(PdfPoint page, double imageAspect) {
    final pageAspect = page.x / page.y;
    final w = imageAspect > pageAspect ? page.x : page.y * imageAspect;
    final h = imageAspect > pageAspect ? page.x / imageAspect : page.y;
    return PageImageBox._((page.x - w) / 2, (page.y - h) / 2, w, h);
  }
  const PageImageBox._(this.dx, this.dy, this.w, this.h);

  final double dx, dy, w, h;

  double x(double nx) => dx + nx * w;
  double y(double ny) => dy + h - ny * h;
}

/// Flattens annotations into the page content as vector graphics: not a
/// removable annotation layer, so a recipient can't just delete them.
///
/// Text notes outside Latin-1 are drawn from [textImages] (see
/// PdfTextImage); without one, unsupported characters show as "?".
void paintPdfAnnotations(
  PdfGraphics canvas,
  PageImageBox box,
  PdfFont font,
  List<Annotation> annotations, {
  Map<String, PdfImage> textImages = const {},
  Map<String, PdfTextImage> textImageInfo = const {},
}) {
  void paint(Annotation a) =>
      _paint(canvas, box, font, a, textImages, textImageInfo);
  // Same order as on screen: highlighters under everything else.
  for (final a in annotations) {
    if (a is InkStroke && a.highlighter) paint(a);
  }
  for (final a in annotations) {
    if (!(a is InkStroke && a.highlighter)) paint(a);
  }
}

void _paint(
  PdfGraphics canvas,
  PageImageBox box,
  PdfFont font,
  Annotation a,
  Map<String, PdfImage> textImages,
  Map<String, PdfTextImage> textImageInfo,
) {
  canvas.saveContext();
  switch (a) {
    case InkStroke():
      if (a.highlighter) {
        canvas.setGraphicState(
          const PdfGraphicState(
            opacity: 0.38,
            blendMode: PdfBlendMode.multiply,
          ),
        );
      }
      canvas
        ..setStrokeColor(PdfColor.fromInt(a.color.argb))
        ..setLineWidth(a.width * box.w)
        ..setLineCap(a.highlighter ? PdfLineCap.square : PdfLineCap.round)
        ..setLineJoin(PdfLineJoin.round);
      _smoothPath(canvas, a.points, box.x, box.y);
      canvas.strokePath();
    case TextNote() when textImages.containsKey(PdfTextImage.noteKey(a)):
      final key = PdfTextImage.noteKey(a);
      final info = textImageInfo[key]!;
      // Same layout as on screen: top-left at the note position, the
      // image's font size scaled to the note's.
      final scale = a.size * box.h / info.fontPx;
      final w = info.width * scale, h = info.height * scale;
      canvas.drawImage(
        textImages[key]!,
        box.x(a.position.x),
        box.y(a.position.y) - h,
        w,
        h,
      );
    case TextNote():
      final size = a.size * box.h;
      final text = String.fromCharCodes(
        a.text.runes.map((c) => c >= 0x20 && c <= 0xFF ? c : 0x3F),
      );
      canvas
        ..setFillColor(PdfColor.fromInt(a.color.argb))
        // Position is the top-left of the text; drawString wants the baseline.
        ..drawString(
          font,
          size,
          text,
          box.x(a.position.x),
          box.y(a.position.y) - size * 0.9,
        );
    case SignatureStamp():
      final r = a.rect;
      double sx(double ux) => box.x(r.left + ux * r.width);
      double sy(double uy) => box.y(r.top + uy * r.height);
      final heightPt = r.height * box.h;
      canvas
        ..setStrokeColor(PdfColor.fromInt(a.color.argb))
        ..setLineWidth((heightPt * 0.045).clamp(0.4, 6.0))
        ..setLineCap(PdfLineCap.round)
        ..setLineJoin(PdfLineJoin.round);
      for (final s in a.strokes) {
        _smoothPath(canvas, s, sx, sy);
      }
      canvas.strokePath();
  }
  canvas.restoreContext();
}

/// Same smoothing as the screen painter (quadratic curves through midpoints),
/// expressed as the equivalent cubic Béziers PDF supports.
void _smoothPath(
  PdfGraphics canvas,
  List<NPoint> pts,
  double Function(double) mx,
  double Function(double) my,
) {
  if (pts.isEmpty) return;
  var px = mx(pts.first.x), py = my(pts.first.y);
  canvas.moveTo(px, py);
  if (pts.length == 1) {
    canvas.lineTo(px + 0.01, py); // a dot (round cap)
    return;
  }
  for (var i = 1; i < pts.length - 1; i++) {
    final cx = mx(pts[i].x), cy = my(pts[i].y);
    final ex = (cx + mx(pts[i + 1].x)) / 2, ey = (cy + my(pts[i + 1].y)) / 2;
    // Quadratic (p, c, e) == cubic (p, p + 2/3(c-p), e + 2/3(c-e), e).
    canvas.curveTo(
      px + 2 / 3 * (cx - px),
      py + 2 / 3 * (cy - py),
      ex + 2 / 3 * (cx - ex),
      ey + 2 / 3 * (cy - ey),
      ex,
      ey,
    );
    px = ex;
    py = ey;
  }
  canvas.lineTo(mx(pts.last.x), my(pts.last.y));
}
