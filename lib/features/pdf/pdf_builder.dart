import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../data/annotations.dart';
import '../../data/ocr_text.dart';
import 'pdf_annotations.dart';
import 'pdf_text_images.dart';
import 'pdf_text_layer_font.dart';
import 'pdf_aes256_encryption.dart';

enum PdfPageSize {
  a4('A4', PdfPageFormat.a4),
  letter('Letter', PdfPageFormat.letter),
  legal('Legal', PdfPageFormat.legal),
  a5('A5', PdfPageFormat.a5),
  fit('Fit to page', null);

  const PdfPageSize(this.label, this.format);
  final String label;

  /// Portrait paper size; null for [fit] (each page takes the image's
  /// aspect ratio).
  final PdfPageFormat? format;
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
    this.pageNumbers = false,
    this.watermark,
    this.password,
  });

  /// "3 / 12" at the bottom of every PDF page.
  final bool pageNumbers;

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

  /// Any script; one line. Text outside Latin-1 is drawn as an image
  /// (PdfTextImage), which the caller provides.
  static bool isSupportedWatermark(String text) =>
      text.length <= maxWatermarkLength &&
      !text.codeUnits.any((c) => c < 0x20 || c == 0x7F);

  PdfExportOptions copyWith({
    PdfPageSize? pageSize,
    PdfQuality? quality,
    PdfLayout? layout,
    bool? pageNumbers,
    String? Function()? watermark,
    String? Function()? password,
  }) => PdfExportOptions(
    pageSize: pageSize ?? this.pageSize,
    quality: quality ?? this.quality,
    layout: layout ?? this.layout,
    pageNumbers: pageNumbers ?? this.pageNumbers,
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
    Map<String, PdfTextImage> textImages = const {},
  }) {
    if (pages.isEmpty) throw ArgumentError.value(pages, 'pages');
    return Isolate.run(
      () => buildSync(
        pages,
        options,
        text: text,
        annotations: annotations,
        textImages: textImages,
      ),
    );
  }

  /// [compress] is off only in tests, to inspect the PDF structure.
  static Future<Uint8List> buildSync(
    List<Uint8List> pages,
    PdfExportOptions options, {
    List<List<OcrLine>?>? text,
    List<List<Annotation>>? annotations,
    Map<String, PdfTextImage> textImages = const {},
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
    final textFont = _Fonts(
      PdfFont.helvetica(doc.document),
      // Only added to the PDF when there is recognised text to embed.
      text?.any((l) => l != null && l.isNotEmpty) ?? false
          ? PdfTextLayerFont(doc.document)
          : null,
      {
        for (final e in textImages.entries)
          e.key: PdfImage(
            doc.document,
            image: e.value.rgba,
            width: e.value.width,
            height: e.value.height,
          ),
      },
      textImages,
    );
    final watermark = mark != null && mark.isNotEmpty ? mark : null;
    if (watermark != null &&
        PdfTextImage.needed(watermark) &&
        !textImages.containsKey(PdfTextImage.watermarkKey(watermark))) {
      throw ArgumentError.value(watermark, 'watermark', 'needs a text image');
    }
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
    for (final (index, p) in prepared.indexed) {
      final image = p.image;
      final format =
          options.pageSize.format ??
          // Page exactly the image's aspect ratio, A4 width.
          PdfPageFormat(
            PdfPageFormat.a4.width,
            PdfPageFormat.a4.width * image.height / image.width,
          );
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
              if (watermark != null) _watermark(watermark, oriented, textFont),
              if (options.pageNumbers) _pageNumber(index + 1, prepared.length),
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
    _Fonts font,
    String? watermark,
  ) {
    final sheet = options.pageSize.format ?? PdfPageFormat.a4;
    final sheets = (pages.length + 1) ~/ 2;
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
              if (watermark != null) _watermark(watermark, sheet, font),
              if (options.pageNumbers) _pageNumber(i ~/ 2 + 1, sheets),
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
    _Fonts font,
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
  static List<pw.Widget> _imageLayers(_Prepared p, PdfPoint size, _Fonts font) {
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
            font.annotations,
            p.marks,
            textImages: font.images,
            textImageInfo: font.imageInfo,
          ),
        ),
      if ((lines, font.textLayer) case (
        final lines?,
        final layerFont?,
      ) when lines.isNotEmpty)
        pw.CustomPaint(
          size: size,
          foregroundPainter: (canvas, s) =>
              _paintTextLayer(canvas, s, layerFont, lines, aspect),
        ),
    ];
  }

  /// Draws each recognised line invisibly (text render mode 3) over the
  /// same spot in the page image: one em tall (the font's box is exactly
  /// 0..1 em) and horizontally scaled to the line width, so search hits and
  /// selections line up with the visible words. Any script works: the text
  /// layer font maps codes straight to Unicode (see PdfTextLayerFont).
  static void _paintTextLayer(
    PdfGraphics canvas,
    PdfPoint page,
    PdfTextLayerFont font,
    List<OcrLine> lines,
    double imageAspect,
  ) {
    final box = PageImageBox(page, imageAspect);

    for (final line in lines) {
      final text = visualOrder(
        String.fromCharCodes(
          line.text.runes.map((c) => c < 0x20 || c == 0x7F ? 0x20 : c),
        ).trim(),
      );
      if (text.isEmpty) continue;
      final fontSize = line.height * box.h;
      final targetW = line.width * box.w;
      if (fontSize <= 0 || targetW <= 0) continue;
      final natural = text.runes.length * PdfTextLayerFont.advance * fontSize;
      canvas.drawString(
        font,
        fontSize,
        text,
        box.x(line.left),
        box.y(line.top + line.height),
        scale: (targetW / natural).clamp(0.05, 20.0),
        mode: PdfTextRenderingMode.invisible,
      );
    }
  }

  static final _rtlChar = RegExp(r'[\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFF]');
  static final _strongChar = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final _cluster = RegExp(r'\P{M}\p{M}*|\p{M}+', unicode: true);

  /// PDF text is read in visual (left-to-right on the page) order, so
  /// right-to-left runs (Arabic, Hebrew...) are reversed as they would be
  /// displayed, keeping combining marks with their letter, and LTR runs
  /// (numbers, Latin words) inside RTL text stay as they are. Viewers undo
  /// this when extracting, so copied and searched text is in reading order.
  static String visualOrder(String s) {
    if (!_rtlChar.hasMatch(s)) return s;
    final clusters = [for (final m in _cluster.allMatches(s)) m[0]!];
    // 1 = RTL, -1 = LTR, 0 = neutral (spaces, punctuation).
    final types = [
      for (final c in clusters)
        _rtlChar.hasMatch(c)
            ? 1
            : _strongChar.hasMatch(c)
            ? -1
            : 0,
    ];
    final base = types.firstWhere((t) => t != 0, orElse: () => 1);
    // Neutrals take the direction of their neighbours if both agree,
    // otherwise the line's base direction.
    for (var i = 0; i < types.length; i++) {
      if (types[i] != 0) continue;
      var j = i;
      while (j < types.length && types[j] == 0) {
        j++;
      }
      final before = i > 0 ? types[i - 1] : base;
      final after = j < types.length ? types[j] : base;
      final t = before == after ? before : base;
      types.fillRange(i, j, t);
      i = j - 1;
    }
    final runs = <(int, List<String>)>[];
    for (final (i, c) in clusters.indexed) {
      if (runs.isEmpty || runs.last.$1 != types[i]) {
        runs.add((types[i], [c]));
      } else {
        runs.last.$2.add(c);
      }
    }
    final ordered = base == 1 ? runs.reversed : runs;
    return [
      for (final (dir, cs) in ordered) (dir == 1 ? cs.reversed : cs).join(),
    ].join();
  }

  /// "3 / 12", small and centred near the bottom edge, on a white pill so it
  /// stays readable over the scan.
  static pw.Widget _pageNumber(int n, int total) => pw.Positioned(
    left: 0,
    right: 0,
    bottom: 12,
    child: pw.Center(
      child: pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          borderRadius: pw.BorderRadius.circular(4),
        ),
        child: pw.Text(
          '$n / $total',
          style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800),
        ),
      ),
    ),
  );

  /// Large, semi-transparent text along the page diagonal. It is drawn as
  /// page content over the image, so it can't be removed by deleting an
  /// annotation layer.
  static pw.Widget _watermark(String text, PdfPageFormat page, _Fonts fonts) {
    final angle = math.atan2(page.height, page.width);
    final diagonal = math.sqrt(
      page.width * page.width + page.height * page.height,
    );
    final key = PdfTextImage.watermarkKey(text);
    if (fonts.images[key] case final image?) {
      // Pre-drawn (non-Latin) text: same size rule as the font path, by
      // the image's own aspect ratio.
      final info = fonts.imageInfo[key]!;
      final w = math.min(diagonal * 0.8, 72 * info.width / info.fontPx);
      return pw.Transform.rotate(
        angle: angle,
        child: pw.Opacity(
          opacity: 0.28,
          child: pw.Image(
            pw.ImageProxy(image),
            width: w,
            height: w * info.height / info.width,
          ),
        ),
      );
    }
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

/// Resources shared by every page: Helvetica for annotation text, the
/// glyph-less Unicode font for the OCR layer (null when there is no text),
/// and pre-drawn text images (each embedded once).
class _Fonts {
  const _Fonts(this.annotations, this.textLayer, this.images, this.imageInfo);
  final PdfFont annotations;
  final PdfTextLayerFont? textLayer;
  final Map<String, PdfImage> images;
  final Map<String, PdfTextImage> imageInfo;
}
