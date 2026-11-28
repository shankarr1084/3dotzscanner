/// One recognised line. The box is normalised to 0..1 of the page image,
/// origin top-left.
class OcrLine {
  const OcrLine({
    required this.text,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  factory OcrLine.fromJson(Map<String, Object?> json) => OcrLine(
    text: json['text']! as String,
    left: (json['left']! as num).toDouble(),
    top: (json['top']! as num).toDouble(),
    width: (json['width']! as num).toDouble(),
    height: (json['height']! as num).toDouble(),
  );

  final String text;
  final double left, top, width, height;

  Map<String, Object?> toJson() => {
    'text': text,
    'left': left,
    'top': top,
    'width': width,
    'height': height,
  };
}

class OcrResult {
  const OcrResult(this.lines);

  final List<OcrLine> lines;

  /// Lines in reading order (top to bottom, then left to right).
  List<OcrLine> get readingOrder => [...lines]
    ..sort((a, b) {
      // Same visual row if vertical centres are within half a line height.
      final dy = (a.top + a.height / 2) - (b.top + b.height / 2);
      if (dy.abs() < (a.height + b.height) / 4) {
        return a.left.compareTo(b.left);
      }
      return dy.sign.toInt();
    });

  String get text => readingOrder.map((l) => l.text).join('\n');

  /// The user's corrected [edited] text, positioned for the PDF text layer.
  /// Same number of lines as [original] (typical typo fixes): each line
  /// keeps its recognised box. Otherwise the lines are spread evenly over
  /// the area the original text covered (or most of the page if there was
  /// none), so the PDF stays searchable even if boxes are approximate.
  static OcrResult edited(List<OcrLine> original, String edited) {
    final texts = [
      for (final l in edited.split(RegExp(r'\r?\n')))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    final ordered = OcrResult(original).readingOrder;
    if (texts.length == ordered.length) {
      return OcrResult([
        for (final (i, l) in ordered.indexed)
          OcrLine(
            text: texts[i],
            left: l.left,
            top: l.top,
            width: l.width,
            height: l.height,
          ),
      ]);
    }
    if (texts.isEmpty) return const OcrResult([]);
    var left = 0.05, top = 0.05, right = 0.95, bottom = 0.95;
    if (ordered.isNotEmpty) {
      left = ordered.map((l) => l.left).reduce((a, b) => a < b ? a : b);
      top = ordered.map((l) => l.top).reduce((a, b) => a < b ? a : b);
      right = ordered
          .map((l) => l.left + l.width)
          .reduce((a, b) => a > b ? a : b);
      bottom = ordered
          .map((l) => l.top + l.height)
          .reduce((a, b) => a > b ? a : b);
    }
    final step = (bottom - top) / texts.length;
    return OcrResult([
      for (final (i, t) in texts.indexed)
        OcrLine(
          text: t,
          left: left,
          top: top + i * step,
          width: right - left,
          height: step * 0.8,
        ),
    ]);
  }
}
