import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../data/annotations.dart';
import '../../data/ocr_text.dart';
import 'pdf_annotations.dart';
import 'pdf_aes256_encryption.dart';

enum PdfPageSize {
  a4('A4'),
  letter('Letter'),
  fit('Fit to page');

  const PdfPageSize(this.label);
  final String label;
}

/// Size/quality trade-off for the page images embedded in the PDF.
enum PdfQuality {
  high('High', 'Best for printing', maxSide: 2480, jpegQuality: 85),
  balanced('Balanced', 'Good for most uses', maxSide: 1754, jpegQuality: 72),
  small('Small', 'Smallest file, for email', maxSide: 1240, jpegQuality: 55);

  const PdfQuality(
    this.label,
    this.description, {
    required this.maxSide,
    required this.jpegQuality,
  });

  final String label;
  final String description;

  /// Longest image side in pixels (2480 ≈ A4 at 300 dpi, 1754 ≈ 212 dpi,
  /// 1240 ≈ 150 dpi).
  final int maxSide;
  final int jpegQuality;
}

/// How scanned pages are placed on PDF pages.
enum PdfLayout {
  /// One scanned page per PDF page.
  page,

  /// Two scans (e.g. the front and back of an ID card) per sheet, each
  /// printed at real ID-1 card size (85.6 × 54 mm), as banks and offices ask
  /// for photocopies of ID cards.
  idCard,
}

class PdfExportOptions {
  const PdfExportOptions({
    this.pageSize = PdfPageSize.a4,
    this.quality = PdfQuality.balanced,
    this.layout = PdfLayout.page,
    this.watermark,
    this.password,
  });

  final PdfPageSize pageSize;
  final PdfQuality quality;
  final PdfLayout layout;

  /// Diagonal text stamped on every page (e.g. "Copy for bank use only"),
  /// limiting misuse of shared ID or KYC copies. Null or blank: none.
  final String? watermark;

  /// If set, the PDF is encrypted with AES-256 and needs this password to
  /// open (see PdfAes256Encryption.isValidPassword).
  final String? password;

  static const maxWatermarkLength = 80;

  /// The built-in PDF font (Helvetica, WinAnsi encoding) only covers Latin-1;
  /// other scripts would need an embedded font.
  static bool isSupportedWatermark(String text) =>
      text.length <= maxWatermarkLength &&
      text.codeUnits.every((c) => c >= 0x20 && c <= 0xFF && c != 0x7F);

  PdfExportOptions copyWith({
    PdfPageSize? pageSize,
    PdfQuality? quality,
    PdfLayout? layout,
    String? Function()? watermark,
    String? Function()? password,
  }) => PdfExportOptions(
    pageSize: pageSize ?? this.pageSize,
    quality: quality ?? this.quality,
    layout: layout ?? this.layout,
    watermark: watermark != null ? watermark() : this.watermark,
    password: password != null ? password() : this.password,
  );
}

/// Builds a PDF from page JPEGs, off the UI isolate.
///
/// Privacy: the document has no Info dictionary or XMP metadata (no title,
/// author, creator, producer or dates) and a random document ID. Every page
/// image is re-encoded, so no camera EXIF data is embedded.
class PdfBuilder {
  const PdfBuilder();

  /// [text] (optional, same length as [pages]) holds each page's recognised
  /// lines; they become an invisible text layer, so the PDF is searchable
  /// and its text selectable.
  Future<Uint8List> build(
    List<Uint8List> pages,
    PdfExportOptions options, {
    List<List<OcrLine>?>? text,
    List<List<Annotation>>? annotations,
  }) {
    if (pages.isEmpty) throw ArgumentError.value(pages, 'pages');
    return Isolate.run(
      () => buildSync(pages, options, text: text, annotations: annotations),
    );
  }

  /// [compress] is off only in tests, to inspect the PDF structure.
  static Future<Uint8List> buildSync(
    List<Uint8List> pages,
    PdfExportOptions options, {
    List<List<OcrLine>?>? text,
    List<List<Annotation>>? annotations,
    bool compress = true,
  }) async {
    if (text != null && text.length != pages.length) {
      throw ArgumentError.value(text, 'text', 'one entry per page');
    }
    if (annotations != null && annotations.length != pages.length) {
      throw ArgumentError.value(annotations, 'annotations', 'one per page');
    }
    final mark = options.watermark?.trim();
    if (mark != null &&
        mark.isNotEmpty &&
        !PdfExportOptions.isSupportedWatermark(mark)) {
      throw ArgumentError.value(mark, 'watermark', 'unsupported characters');
    }
    final doc = pw.Document(compress: compress);
    final password = options.password;
    if (password != null) {
      doc.document.encryption = PdfAes256Encryption(
        doc.document,
        userPassword: password,
      );
    }
    final textFont = PdfFont.helvetica(doc.document);
    final watermark = mark != null && mark.isNotEmpty ? mark : null;
    final prepared = [
      for (final (index, page) in pages.indexed)
        _Prepared(
          _prepare(page, options.quality),
          text?[index],
          annotations?[index] ?? const <Annotation>[],
        ),
    ];
    if (options.layout == PdfLayout.idCard) {
      _addIdCardSheets(doc, prepared, options, textFont, watermark);
      return doc.save();
    }
    for (final p in prepared) {
      final image = p.image;
      final format = switch (options.pageSize) {
        PdfPageSize.a4 => PdfPageFormat.a4,
        PdfPageSize.letter => PdfPageFormat.letter,
        // Page exactly the image's aspect ratio, A4 width.
        PdfPageSize.fit => PdfPageFormat(
          PdfPageFormat.a4.width,
          PdfPageFormat.a4.width * image.height / image.width,
        ),
      };
      // Rotate A4/Letter to landscape for landscape scans.
      final oriented =
          options.pageSize != PdfPageSize.fit && image.width > image.height
          ? format.landscape
          : format;
      doc.addPage(
        pw.Page(
          pageFormat: oriented,
          margin: pw.EdgeInsets.zero,
          build: (_) => pw.Stack(
            alignment: pw.Alignment.center,
            children: [
              ..._imageLayers(
                p,
                PdfPoint(oriented.width, oriented.height),
                textFont,
              ),
              if (watermark != null) _watermark(watermark, oriented),
            ],
          ),
        ),
      );
    }
    return doc.save();
  }

  /// ID-1 card size (ISO/IEC 7810) in PDF points.
  static const idCardLong = 85.6 * PdfPageFormat.mm;
  static const idCardShort = 53.98 * PdfPageFormat.mm;

  /// Two scans per portrait sheet, one in the middle of each half, each
  /// scaled to fit an ID-1 card (turned to match the scan's orientation).
  static void _addIdCardSheets(
    pw.Document doc,
    List<_Prepared> pages,
    PdfExportOptions options,
    PdfFont font,
    String? watermark,
  ) {
    final sheet = options.pageSize == PdfPageSize.letter
        ? PdfPageFormat.letter
        : PdfPageFormat.a4;
    for (var i = 0; i < pages.length; i += 2) {
      final pair = pages.sublist(i, math.min(i + 2, pages.length));
      doc.addPage(
        pw.Page(
          pageFormat: sheet,
          margin: pw.EdgeInsets.zero,
          build: (_) => pw.Stack(
            alignment: pw.Alignment.center,
            children: [
              for (final (slot, p) in pair.indexed)
                _idCardSlot(p, slot, sheet, font),
              if (watermark != null) _watermark(watermark, sheet),
            ],
          ),
        ),
      );
    }
  }

  static pw.Widget _idCardSlot(
    _Prepared p,
    int slot,
    PdfPageFormat sheet,
    PdfFont font,
  ) {
    final landscape = p.image.width >= p.image.height;
    final boxW = landscape ? idCardLong : idCardShort;
    final boxH = landscape ? idCardShort : idCardLong;
    final aspect = p.image.width / p.image.height;
    final w = aspect > boxW / boxH ? boxW : boxH * aspect;
    final h = aspect > boxW / boxH ? boxW / aspect : boxH;
    final half = sheet.height / 2;
    return pw.Positioned(
      left: (sheet.width - w) / 2,
      top: slot * half + (half - h) / 2,
      child: pw.SizedBox(
        width: w,
        height: h,
        child: pw.Stack(children: _imageLayers(p, PdfPoint(w, h), font)),
      ),
    );
  }

  /// The page image fitted into [size], with its annotations and invisible
  /// text layer on top.
  static List<pw.Widget> _imageLayers(
    _Prepared p,
    PdfPoint size,
    PdfFont font,
  ) {
    final aspect = p.image.width / p.image.height;
    final lines = p.lines;
    return [
      pw.Center(
        child: pw.Image(pw.MemoryImage(p.image.jpeg), fit: pw.BoxFit.contain),
      ),
      if (p.marks.isNotEmpty)
        pw.CustomPaint(
          size: size,
          foregroundPainter: (canvas, s) => paintPdfAnnotations(
            canvas,
            PageImageBox(s, aspect),
            font,
            p.marks,
          ),
        ),
      if (lines != null && lines.isNotEmpty)
        pw.CustomPaint(
          size: size,
          foregroundPainter: (canvas, s) =>
              _paintTextLayer(canvas, s, font, lines, aspect),
        ),
    ];
  }

  /// Draws each recognised line invisibly (text render mode 3) over the
  /// same spot in the page image: sized to the line height and horizontally
  /// scaled to the line width, so search hits and selections line up with
  /// the visible words. The built-in font only encodes Latin-1; other
  /// characters are left out of the layer (they stay visible in the image).
  static void _paintTextLayer(
    PdfGraphics canvas,
    PdfPoint page,
    PdfFont font,
    List<OcrLine> lines,
    double imageAspect,
  ) {
    final box = PageImageBox(page, imageAspect);

    for (final line in lines) {
      final text = String.fromCharCodes(
        line.text.runes.map((c) => c >= 0x20 && c <= 0xFF ? c : 0x20),
      ).trim();
      if (text.isEmpty) continue;
      final lineH = line.height * box.h;
      final targetW = line.width * box.w;
      if (lineH <= 0 || targetW <= 0) continue;
      final fontSize = lineH * 0.78;
      final natural = font.stringMetrics(text).width * fontSize;
      if (natural <= 0) continue;
      final x = box.x(line.left);
      // Baseline: bottom of the box plus Helvetica's descent (~0.21 em).
      final y = box.y(line.top + line.height) + fontSize * 0.21;
      canvas.drawString(
        font,
        fontSize,
        text,
        x,
        y,
        scale: (targetW / natural).clamp(0.1, 10.0),
        mode: PdfTextRenderingMode.invisible,
      );
    }
  }

  /// Large, semi-transparent text along the page diagonal. It is drawn as
  /// page content over the image, so it can't be removed by deleting an
  /// annotation layer.
  static pw.Widget _watermark(String text, PdfPageFormat page) {
    final angle = math.atan2(page.height, page.width);
    final diagonal = math.sqrt(
      page.width * page.width + page.height * page.height,
    );
    // Helvetica averages ~0.55 em per character.
    final fontSize = math.min(72.0, diagonal * 0.8 / (text.length * 0.55));
    return pw.Transform.rotate(
      angle: angle,
      // The rotated line is longer than the page is wide: let it overflow
      // the page-width constraint instead of wrapping word by word.
      child: pw.OverflowBox(
        maxWidth: diagonal,
        child: pw.Opacity(
          opacity: 0.28,
          child: pw.Text(
            text,
            softWrap: false,
            maxLines: 1,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(
              fontSize: fontSize,
              color: PdfColors.red800,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }

  static ({Uint8List jpeg, int width, int height}) _prepare(
    Uint8List bytes,
    PdfQuality q,
  ) {
    var image = img.decodeImage(bytes);
    if (image == null) throw const FormatException('Undecodable page');
    image = img.bakeOrientation(image);
    final longest = math.max(image.width, image.height);
    if (longest > q.maxSide) {
      image = image.width >= image.height
          ? img.copyResize(image, width: q.maxSide)
          : img.copyResize(image, height: q.maxSide);
    }
    image.exif = img.ExifData();
    return (
      jpeg: img.encodeJpg(image, quality: q.jpegQuality),
      width: image.width,
      height: image.height,
    );
  }
}

class _Prepared {
  const _Prepared(this.image, this.lines, this.marks);
  final ({Uint8List jpeg, int width, int height}) image;
  final List<OcrLine>? lines;
  final List<Annotation> marks;
}
