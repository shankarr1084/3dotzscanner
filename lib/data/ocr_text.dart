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
  String get text {
    final sorted = [...lines]
      ..sort((a, b) {
        // Same visual row if vertical centres are within half a line height.
        final dy = (a.top + a.height / 2) - (b.top + b.height / 2);
        if (dy.abs() < (a.height + b.height) / 4) {
          return a.left.compareTo(b.left);
        }
        return dy.sign.toInt();
      });
    return sorted.map((l) => l.text).join('\n');
  }
}
