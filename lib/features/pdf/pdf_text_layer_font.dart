// The PDF object types this font needs (PdfDict, PdfArray, PdfNum...) are
// only reachable through package:pdf's src/ paths, as in
// pdf_aes256_encryption.dart. pubspec.lock pins the version.
// ignore_for_file: implementation_imports

import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/src/pdf/format/array.dart';
import 'package:pdf/src/pdf/format/dict.dart';
import 'package:pdf/src/pdf/format/num.dart';
import 'package:pdf/src/pdf/format/string.dart';
import 'package:pdf/src/pdf/obj/object.dart';
import 'package:pdf/src/pdf/obj/object_stream.dart';

/// A "glyph-less" font for the invisible OCR text layer, in any script.
///
/// Searchable PDFs only need the *text* of each line, not its glyphs: the
/// visible page is the scanned image. So, like Tesseract's searchable-PDF
/// output, this font has no glyph outlines at all. Each character gets a CID
/// (2-byte code), and the ToUnicode map turns CIDs back into Unicode, which
/// is what viewers use to search, select and copy. No complex-script
/// shaping is needed (nothing is drawn), so Tamil, Arabic, Thai or Chinese
/// text is searchable exactly as recognised, and no large Unicode font has
/// to be embedded: the embedded font program ([glyphlessTrueType]) is a few
/// hundred bytes with one empty glyph. Every character advances [advance]
/// em; callers scale lines horizontally to fit the recognised line width.
///
/// Must only be drawn with text rendering mode 3 (invisible).
class PdfTextLayerFont extends PdfFont {
  PdfTextLayerFont(PdfDocument pdfDocument)
    : super.create(pdfDocument, subtype: '/Type0') {
    _toUnicode = PdfObjectStream(pdfDocument);
    _cidToGid = PdfObjectStream(pdfDocument, isBinary: true);
    final program = glyphlessTrueType;
    final file = PdfObjectStream(pdfDocument, isBinary: true);
    file.buf.putBytes(program);
    file.params['/Length1'] = PdfNum(program.length);
    _descriptor = PdfObject<PdfDict>(
      pdfDocument,
      params: PdfDict.values({
        '/Type': const PdfName('/FontDescriptor'),
        '/FontName': const PdfName('/$_name'),
        '/Flags': const PdfNum(4), // symbolic
        '/FontBBox': PdfArray([
          const PdfNum(0),
          const PdfNum(0),
          const PdfNum(500),
          const PdfNum(1000),
        ]),
        '/ItalicAngle': const PdfNum(0),
        '/Ascent': const PdfNum(1000),
        // Not 0: CoreGraphics (PDFKit) treats a zero descent as unknown,
        // rejects the font and then extracts no text at all.
        '/Descent': const PdfNum(-1),
        '/CapHeight': const PdfNum(1000),
        '/StemV': const PdfNum(80),
        '/FontFile2': file.ref(),
      }),
    );
  }

  static const _name = 'GlyphLessFont';

  /// Advance width of every character, in em.
  static const advance = 0.5;

  /// cids[i] is the Unicode code point of CID i + 1 (CID 0 is .notdef).
  final _codePoints = <int>[];
  final _cidOf = <int, int>{};
  late final PdfObjectStream _toUnicode;
  late final PdfObjectStream _cidToGid;
  late final PdfObject<PdfDict> _descriptor;

  @override
  String get fontName => _name;

  @override
  double get ascent => 1;

  @override
  double get descent => 0;

  @override
  int get unitsPerEm => 1000;

  @override
  bool isRuneSupported(int charCode) => true;

  @override
  PdfFontMetrics glyphMetrics(int charCode) => const PdfFontMetrics(
    left: 0,
    top: 0,
    right: advance,
    bottom: 1,
    advanceWidth: advance,
  );

  @override
  PdfFontMetrics stringMetrics(String s, {double letterSpacing = 0}) =>
      s.isEmpty
      ? PdfFontMetrics.zero
      : PdfFontMetrics.append(
          s.runes.map(glyphMetrics),
          letterSpacing: letterSpacing,
        );

  int _cid(int rune) => _cidOf.putIfAbsent(rune, () {
    _codePoints.add(rune);
    return _codePoints.length;
  });

  @override
  void putText(PdfStream stream, String text) {
    final hex = StringBuffer('<');
    for (final rune in text.runes) {
      hex.write(_cid(rune).toRadixString(16).padLeft(4, '0'));
    }
    hex.write('>');
    stream.putString(hex.toString());
  }

  @override
  void prepare() {
    super.prepare();
    _writeToUnicode();
    // Every CID uses glyph 1 (empty, [advance] wide); CID 0 is .notdef.
    final map = Uint8List((_codePoints.length + 1) * 2);
    for (var i = 2; i < map.length; i += 2) {
      map[i + 1] = 1;
    }
    _cidToGid.buf.putBytes(map);
    params['/BaseFont'] = const PdfName('/$_name');
    params['/Encoding'] = const PdfName('/Identity-H');
    params['/ToUnicode'] = _toUnicode.ref();
    params['/DescendantFonts'] = PdfArray([
      PdfDict.values({
        '/Type': const PdfName('/Font'),
        '/Subtype': const PdfName('/CIDFontType2'),
        '/BaseFont': const PdfName('/$_name'),
        '/CIDSystemInfo': PdfDict.values({
          '/Registry': PdfString.fromString('Adobe'),
          '/Ordering': PdfString.fromString('Identity'),
          '/Supplement': const PdfNum(0),
        }),
        '/FontDescriptor': _descriptor.ref(),
        '/DW': PdfNum((advance * 1000).round()),
        '/CIDToGIDMap': _cidToGid.ref(),
      }),
    ]);
  }

  /// CID -> Unicode (UTF-16BE, surrogate pairs above the BMP), in blocks of
  /// at most 100 entries as the CMap format requires.
  void _writeToUnicode() {
    final buf = _toUnicode.buf
      ..putString(
        '/CIDInit /ProcSet findresource begin\n'
        '12 dict begin\n'
        'begincmap\n'
        '/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) '
        '/Supplement 0 >> def\n'
        '/CMapName /Adobe-Identity-UCS def\n'
        '/CMapType 2 def\n'
        '1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n',
      );
    for (var start = 0; start < _codePoints.length; start += 100) {
      final end = (start + 100).clamp(0, _codePoints.length);
      buf.putString('${end - start} beginbfchar\n');
      for (var i = start; i < end; i++) {
        buf.putString('<${_hex4(i + 1)}> <${_utf16Hex(_codePoints[i])}>\n');
      }
      buf.putString('endbfchar\n');
    }
    buf.putString(
      'endcmap\n'
      'CMapName currentdict /CMap defineresource pop\n'
      'end\nend',
    );
  }

  static String _hex4(int v) => v.toRadixString(16).padLeft(4, '0');

  static String _utf16Hex(int rune) {
    if (rune < 0x10000) return _hex4(rune);
    final v = rune - 0x10000;
    return _hex4(0xD800 + (v >> 10)) + _hex4(0xDC00 + (v & 0x3FF));
  }
}

/// A minimal valid TrueType font: glyph 0 (.notdef) and glyph 1, both
/// without outlines, 500/1000 em wide. Enough for viewers that insist on an
/// embedded font program; nothing is ever drawn with it.
final Uint8List glyphlessTrueType = _buildGlyphlessTrueType();

Uint8List _buildGlyphlessTrueType() {
  Uint8List be(List<(int, int)> fields) {
    final out = BytesBuilder();
    for (final (bytes, v) in fields) {
      for (var i = bytes - 1; i >= 0; i--) {
        out.addByte((v >> (8 * i)) & 0xFF);
      }
    }
    return out.toBytes();
  }

  const upem = 1000, width = 500, numGlyphs = 2;
  final tables = <String, Uint8List>{
    // Format 4 with only the required final segment: maps no characters
    // (the PDF maps CIDs to glyphs itself).
    'cmap': be([
      (2, 0), (2, 1), // version, one subtable
      (2, 3), (2, 1), (4, 12), // Windows, Unicode BMP, offset
      (2, 4), (2, 24), (2, 0), // format 4, length, language
      (2, 2), (2, 2), (2, 0), (2, 0), // segCountX2, searchRange...
      (2, 0xFFFF), (2, 0), (2, 0xFFFF), // endCode, pad, startCode
      (2, 1), (2, 0), // idDelta, idRangeOffset
    ]),
    'glyf': Uint8List(0), // no outlines at all
    'head': be([
      (4, 0x00010000),
      (4, 0x00010000),
      (4, 0),
      (4, 0x5F0F3CF5),
      (2, 0),
      (2, upem),
      (8, 0),
      (8, 0),
      (2, 0),
      (2, 0),
      (2, width),
      (2, upem),
      (2, 0),
      (2, 3),
      (2, 2),
      (2, 0),
      (2, 0),
    ]),
    'hhea': be([
      (4, 0x00010000),
      (2, upem),
      (2, 0),
      (2, 0),
      (2, width),
      (2, 0),
      (2, 0),
      (2, width),
      (2, 1),
      (2, 0),
      (2, 0),
      (2, 0),
      (2, 0),
      (2, 0),
      (2, 0),
      (2, 0),
      (2, numGlyphs),
    ]),
    'hmtx': be([(2, width), (2, 0), (2, width), (2, 0)]),
    // Short offsets: both glyphs empty.
    'loca': be([(2, 0), (2, 0), (2, 0)]),
    'maxp': be([
      (4, 0x00010000), (2, numGlyphs),
      for (var i = 0; i < 13; i++) (2, i == 4 ? 2 : 0), // maxZones = 2
    ]),
    // Typographic metrics; Apple's CoreText won't load a font without it.
    'OS/2': be([
      (2, 4), (2, width), (2, 400), (2, 5), (2, 0), // version..fsType
      for (var i = 0; i < 10; i++) (2, 0), // sub/superscript, strikeout
      (2, 0), // sFamilyClass
      for (var i = 0; i < 10; i++) (1, 0), // PANOSE
      (4, 0), (4, 0), (4, 0), (4, 0), // Unicode ranges
      (4, 0x3344545A), // vendor "3DTZ"
      (2, 0x40), (2, 0x20), (2, 0x20), // fsSelection REGULAR, first/last
      (2, upem), (2, 0), (2, 0), (2, upem), (2, 0), // typo + win metrics
      (4, 0), (4, 0), // code page ranges
      (2, 0), (2, upem), (2, 0), (2, 0x20), (2, 1), // xHeight..maxContext
    ]),
    'name': _nameTable(be),
    'post': be([
      (4, 0x00030000),
      (4, 0),
      (2, 0),
      (2, 50),
      (4, 1),
      (4, 0),
      (4, 0),
      (4, 0),
      (4, 0),
    ]),
  };

  int checksum(Uint8List data) {
    var sum = 0;
    for (var i = 0; i < data.length; i += 4) {
      var word = 0;
      for (var j = 0; j < 4; j++) {
        word = (word << 8) | (i + j < data.length ? data[i + j] : 0);
      }
      sum = (sum + word) & 0xFFFFFFFF;
    }
    return sum;
  }

  // Table records must be sorted by tag as unsigned bytes ('OS/2' first).
  final tags = tables.keys.toList()..sort();
  final n = tags.length;
  var searchRange = 1, entrySelector = 0;
  while (searchRange * 2 <= n) {
    searchRange *= 2;
    entrySelector++;
  }
  final out = BytesBuilder()
    ..add(
      be([
        (4, 0x00010000),
        (2, n),
        (2, searchRange * 16),
        (2, entrySelector),
        (2, n * 16 - searchRange * 16),
      ]),
    );
  var offset = 12 + 16 * n;
  final body = BytesBuilder();
  var headOffset = 0;
  for (final tag in tags) {
    final data = tables[tag]!;
    if (tag == 'head') headOffset = offset;
    out
      ..add(tag.codeUnits)
      ..add(be([(4, checksum(data)), (4, offset), (4, data.length)]));
    body.add(data);
    final pad = (4 - data.length % 4) % 4;
    body.add(Uint8List(pad));
    offset += data.length + pad;
  }
  final font = (out..add(body.toBytes())).toBytes();
  // head.checkSumAdjustment makes the whole file sum to 0xB1B0AFBA.
  final adjust = (0xB1B0AFBA - checksum(font)) & 0xFFFFFFFF;
  font.buffer.asByteData().setUint32(headOffset + 8, adjust);
  return font;
}

/// Family and PostScript names, for Mac (Roman) and Windows (UTF-16BE).
Uint8List _nameTable(Uint8List Function(List<(int, int)>) be) {
  const name = 'GlyphLessFont';
  final mac = name.codeUnits;
  final win = [
    for (final c in name.codeUnits) ...[0, c],
  ];
  // (platform, encoding, language, nameID, bytes); sorted as required.
  final records = [
    for (final id in [1, 2, 4, 6])
      (1, 0, 0, id, id == 2 ? 'Regular'.codeUnits : mac),
    for (final id in [1, 2, 4, 6])
      (
        3,
        1,
        0x409,
        id,
        id == 2
            ? [
                for (final c in 'Regular'.codeUnits) ...[0, c],
              ]
            : win,
      ),
  ];
  final header = BytesBuilder()
    ..add(be([(2, 0), (2, records.length), (2, 6 + 12 * records.length)]));
  final strings = BytesBuilder();
  for (final (platform, encoding, language, id, bytes) in records) {
    header.add(
      be([
        (2, platform),
        (2, encoding),
        (2, language),
        (2, id),
        (2, bytes.length),
        (2, strings.length),
      ]),
    );
    strings.add(bytes);
  }
  return (header..add(strings.toBytes())).toBytes();
}
