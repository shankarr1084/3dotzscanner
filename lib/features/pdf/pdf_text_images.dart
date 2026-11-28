import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../data/annotations.dart';

/// Visible text drawn into a PDF as an image: watermarks and text notes in
/// scripts the PDF's built-in font can't show (Tamil, Hindi, Arabic,
/// Chinese, emoji...). Flutter lays the text out with the device's own
/// fonts, so complex scripts are shaped correctly, which PDF text with
/// embedded fonts would not do here. The image only needs drawing once per
/// document; every page reuses it.
class PdfTextImage {
  const PdfTextImage({
    required this.rgba,
    required this.width,
    required this.height,
    required this.fontPx,
  });

  /// Straight (non-premultiplied) RGBA pixels.
  final Uint8List rgba;
  final int width, height;

  /// Font size it was drawn at, to scale it to a font size in the PDF.
  final double fontPx;

  static String watermarkKey(String text) => 'watermark\u0000$text';
  static String noteKey(TextNote n) =>
      'note\u0000${n.color.name}\u0000${n.text}';

  /// True if [text] needs an image: the built-in PDF font (Helvetica,
  /// WinAnsi) only covers Latin-1.
  static bool needed(String text) =>
      !text.codeUnits.every((c) => c >= 0x20 && c <= 0xFF && c != 0x7F);

  /// Watermark colour and weight, matching the Latin-1 watermark.
  static const watermarkArgb = 0xFFC62828;
}

/// Draws [text] in one line with Flutter's text engine.
Future<PdfTextImage> rasterizeText(
  String text, {
  required int argb,
  double fontPx = 96,
  bool bold = false,
}) async {
  final builder =
      ui.ParagraphBuilder(
          ui.ParagraphStyle(maxLines: 1, textDirection: ui.TextDirection.ltr),
        )
        ..pushStyle(
          ui.TextStyle(
            color: ui.Color(argb),
            fontSize: fontPx,
            height: 1.1,
            fontWeight: bold ? ui.FontWeight.bold : ui.FontWeight.normal,
          ),
        )
        ..addText(text);
  final paragraph = builder.build()
    ..layout(const ui.ParagraphConstraints(width: double.infinity));
  final width = paragraph.maxIntrinsicWidth.ceil().clamp(1, 8192);
  final height = paragraph.height.ceil().clamp(1, 8192);
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawParagraph(paragraph, ui.Offset.zero);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    return PdfTextImage(
      rgba: data!.buffer.asUint8List(),
      width: width,
      height: height,
      fontPx: fontPx,
    );
  } finally {
    image.dispose();
    picture.dispose();
    paragraph.dispose();
  }
}

/// Images for every watermark/note in a document that needs one.
Future<Map<String, PdfTextImage>> textImagesFor({
  String? watermark,
  required List<List<Annotation>> annotations,
}) async {
  final out = <String, PdfTextImage>{};
  if (watermark != null && PdfTextImage.needed(watermark)) {
    out[PdfTextImage.watermarkKey(watermark)] = await rasterizeText(
      watermark,
      argb: PdfTextImage.watermarkArgb,
      bold: true,
    );
  }
  for (final page in annotations) {
    for (final a in page) {
      if (a is! TextNote || !PdfTextImage.needed(a.text)) continue;
      final key = PdfTextImage.noteKey(a);
      if (out.containsKey(key)) continue;
      out[key] = await rasterizeText(a.text, argb: a.color.argb, fontPx: 64);
    }
  }
  return out;
}
