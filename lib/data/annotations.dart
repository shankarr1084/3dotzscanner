import 'dart:convert';
import 'dart:math' as math;

/// A point normalised to the page image: x, y in 0..1, origin top-left.
class NPoint {
  const NPoint(this.x, this.y);
  final double x, y;

  NPoint operator +(NPoint o) => NPoint(x + o.x, y + o.y);
  NPoint operator -(NPoint o) => NPoint(x - o.x, y - o.y);
  double distanceTo(NPoint o) => math.sqrt(_sq(x - o.x) + _sq(y - o.y));

  static double _sq(double v) => v * v;
}

/// Rectangle normalised to the page image.
class NRect {
  const NRect(this.left, this.top, this.width, this.height);
  final double left, top, width, height;

  double get right => left + width;
  double get bottom => top + height;
  bool contains(NPoint p) =>
      p.x >= left && p.x <= right && p.y >= top && p.y <= bottom;
  NRect shift(NPoint d) => NRect(left + d.x, top + d.y, width, height);
}

/// Annotation colours (ARGB). A fixed palette keeps PDF output predictable.
enum InkColor {
  black(0xFF111111),
  blue(0xFF1A47B8),
  red(0xFFC62828),
  yellow(0xFFFFD600);

  const InkColor(this.argb);
  final int argb;
}

/// Something drawn on a page. Non-destructive: stored as vectors next to the
/// page image and only flattened into exported PDFs.
sealed class Annotation {
  const Annotation();

  Map<String, Object?> toJson();

  /// Bounds in page coordinates, for hit testing (eraser, moving).
  NRect get bounds;

  static Annotation fromJson(Map<String, Object?> j) => switch (j['type']) {
    'ink' => InkStroke.fromJson(j),
    'text' => TextNote.fromJson(j),
    'signature' => SignatureStamp.fromJson(j),
    final t => throw FormatException('Unknown annotation type $t'),
  };
}

/// Freehand pen or highlighter stroke.
class InkStroke extends Annotation {
  const InkStroke({
    required this.points,
    required this.color,
    required this.width,
    this.highlighter = false,
  });

  factory InkStroke.fromJson(Map<String, Object?> j) => InkStroke(
    points: _decodePoints(j['p']! as List<Object?>),
    color: InkColor.values.byName(j['c']! as String),
    width: (j['w']! as num).toDouble(),
    highlighter: j['h'] == true,
  );

  final List<NPoint> points;
  final InkColor color;

  /// Stroke width as a fraction of the page image width.
  final double width;

  /// Wide and translucent, drawn under the ink.
  final bool highlighter;

  @override
  Map<String, Object?> toJson() => {
    'type': 'ink',
    'p': _encodePoints(points),
    'c': color.name,
    'w': _round(width),
    if (highlighter) 'h': true,
  };

  @override
  NRect get bounds => _boundsOf(points, pad: width / 2);

  /// True if [p] lies within [tolerance] of the stroke.
  bool hits(NPoint p, double tolerance) {
    final t = tolerance + width / 2;
    if (points.length == 1) return points.first.distanceTo(p) <= t;
    for (var i = 1; i < points.length; i++) {
      if (_distToSegment(p, points[i - 1], points[i]) <= t) return true;
    }
    return false;
  }

  /// Drops points closer than [minStep] to the previous one, to keep stored
  /// strokes small without visibly changing them.
  InkStroke simplified({double minStep = 0.0015}) {
    if (points.length < 3) return this;
    final kept = <NPoint>[points.first];
    for (final p in points.skip(1)) {
      if (p.distanceTo(kept.last) >= minStep) kept.add(p);
    }
    if (kept.last != points.last) kept.add(points.last);
    return InkStroke(
      points: kept,
      color: color,
      width: width,
      highlighter: highlighter,
    );
  }
}

/// A line of typed text. [position] is the top-left of the text.
class TextNote extends Annotation {
  const TextNote({
    required this.position,
    required this.text,
    required this.color,
    required this.size,
  });

  factory TextNote.fromJson(Map<String, Object?> j) {
    final p = _decodePoints(j['p']! as List<Object?>).single;
    return TextNote(
      position: p,
      text: j['t']! as String,
      color: InkColor.values.byName(j['c']! as String),
      size: (j['s']! as num).toDouble(),
    );
  }

  final NPoint position;
  final String text;
  final InkColor color;

  /// Font size as a fraction of the page image height.
  final double size;

  static const maxLength = 200;

  /// One line, any script (non-Latin text is drawn into exported PDFs as
  /// an image, see PdfTextImage).
  static bool isSupportedText(String t) =>
      t.trim().isNotEmpty &&
      t.length <= maxLength &&
      !t.codeUnits.any((c) => c < 0x20 || c == 0x7F);

  TextNote movedBy(NPoint d) =>
      TextNote(position: position + d, text: text, color: color, size: size);

  @override
  Map<String, Object?> toJson() => {
    'type': 'text',
    'p': _encodePoints([position]),
    't': text,
    'c': color.name,
    's': _round(size),
  };

  /// Approximate (Helvetica averages ~0.5 em per character); the page aspect
  /// isn't known here, so width is estimated in height units.
  @override
  NRect get bounds =>
      NRect(position.x, position.y, size * 0.55 * text.length, size * 1.2);
}

/// A signature drawn on the signature pad, placed on the page.
class SignatureStamp extends Annotation {
  const SignatureStamp({
    required this.rect,
    required this.strokes,
    required this.color,
  });

  factory SignatureStamp.fromJson(Map<String, Object?> j) {
    final r = (j['r']! as List<Object?>).cast<num>();
    return SignatureStamp(
      rect: NRect(
        r[0].toDouble(),
        r[1].toDouble(),
        r[2].toDouble(),
        r[3].toDouble(),
      ),
      strokes: Signature.decodeStrokes(j['s']! as List<Object?>),
      color: InkColor.values.byName(j['c']! as String),
    );
  }

  final NRect rect;

  /// Strokes in the signature's own unit box (0..1 both ways).
  final List<List<NPoint>> strokes;
  final InkColor color;

  SignatureStamp copyWith({NRect? rect}) =>
      SignatureStamp(rect: rect ?? this.rect, strokes: strokes, color: color);

  @override
  Map<String, Object?> toJson() => {
    'type': 'signature',
    'r': [rect.left, rect.top, rect.width, rect.height].map(_round).toList(),
    's': Signature.encodeStrokes(strokes),
    'c': color.name,
  };

  @override
  NRect get bounds => rect;
}

/// A saved signature: strokes normalised to a unit box plus the box's aspect
/// ratio (width / height), so it can be placed without distortion.
class Signature {
  const Signature({required this.strokes, required this.aspect});

  /// Normalises raw pad strokes (any coordinates) into a tight unit box.
  /// Returns null if nothing was drawn.
  static Signature? fromRawStrokes(List<List<NPoint>> raw) {
    final pts = [for (final s in raw) ...s];
    if (pts.length < 2) return null;
    final b = _boundsOf(pts, pad: 0);
    final w = math.max(b.width, 1e-6), h = math.max(b.height, 1e-6);
    return Signature(
      strokes: [
        for (final s in raw)
          if (s.isNotEmpty)
            [for (final p in s) NPoint((p.x - b.left) / w, (p.y - b.top) / h)],
      ],
      aspect: (w / h).clamp(0.2, 12.0),
    );
  }

  factory Signature.fromJson(String json) {
    final j = jsonDecode(json) as Map<String, Object?>;
    return Signature(
      strokes: decodeStrokes(j['s']! as List<Object?>),
      aspect: (j['a']! as num).toDouble(),
    );
  }

  final List<List<NPoint>> strokes;
  final double aspect;

  String toJson() => jsonEncode({'s': encodeStrokes(strokes), 'a': aspect});

  static List<Object?> encodeStrokes(List<List<NPoint>> strokes) => [
    for (final s in strokes) _encodePoints(s),
  ];

  static List<List<NPoint>> decodeStrokes(List<Object?> raw) => [
    for (final s in raw) _decodePoints(s! as List<Object?>),
  ];
}

/// JSON for a page's annotation list.
String encodeAnnotations(List<Annotation> list) =>
    jsonEncode([for (final a in list) a.toJson()]);

List<Annotation> decodeAnnotations(String? json) {
  if (json == null || json.isEmpty) return const [];
  return [
    for (final m in jsonDecode(json) as List<Object?>)
      Annotation.fromJson(
        (m! as Map<Object?, Object?>).cast<String, Object?>(),
      ),
  ];
}

// ---- helpers ---------------------------------------------------------------

double _round(double v) => (v * 10000).roundToDouble() / 10000;

/// Flat [x0, y0, x1, y1, ...], rounded to 4 decimals (0.1 px on a 1000 px
/// page) to keep the JSON small.
List<double> _encodePoints(List<NPoint> pts) => [
  for (final p in pts) ...[_round(p.x), _round(p.y)],
];

List<NPoint> _decodePoints(List<Object?> flat) {
  if (flat.length.isOdd) throw const FormatException('Odd point list');
  return [
    for (var i = 0; i < flat.length; i += 2)
      NPoint((flat[i]! as num).toDouble(), (flat[i + 1]! as num).toDouble()),
  ];
}

NRect _boundsOf(List<NPoint> pts, {required double pad}) {
  var minX = double.infinity, minY = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity;
  for (final p in pts) {
    minX = math.min(minX, p.x);
    minY = math.min(minY, p.y);
    maxX = math.max(maxX, p.x);
    maxY = math.max(maxY, p.y);
  }
  return NRect(
    minX - pad,
    minY - pad,
    maxX - minX + 2 * pad,
    maxY - minY + 2 * pad,
  );
}

double _distToSegment(NPoint p, NPoint a, NPoint b) {
  final ab = b - a, ap = p - a;
  final len2 = ab.x * ab.x + ab.y * ab.y;
  if (len2 == 0) return p.distanceTo(a);
  final t = ((ap.x * ab.x + ap.y * ab.y) / len2).clamp(0.0, 1.0);
  return p.distanceTo(NPoint(a.x + ab.x * t, a.y + ab.y * t));
}
