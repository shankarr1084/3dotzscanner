import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/imaging/image_ops.dart';

enum _Drag { topLeft, topRight, bottomLeft, bottomRight, move }

/// Shows [image] fitted into the available space with a crop rectangle on
/// top. When [editable], the corners and the inside of the rectangle can be
/// dragged. When [onRedact] is set instead, dragging draws a new redaction
/// box. Coordinates are normalised to the displayed image.
class CropOverlay extends StatefulWidget {
  const CropOverlay({
    super.key,
    required this.image,
    required this.imageSize,
    required this.rect,
    required this.editable,
    required this.onChanged,
    this.onRedact,
  });

  final ImageProvider image;
  final Size imageSize;
  final NormalizedRect rect;
  final bool editable;
  final ValueChanged<NormalizedRect> onChanged;
  final ValueChanged<NormalizedRect>? onRedact;

  @override
  State<CropOverlay> createState() => _CropOverlayState();
}

class _CropOverlayState extends State<CropOverlay> {
  static const _minSize = 0.08;
  static const _handleHitRadius = 36.0;
  _Drag? _drag;
  Offset? _redactStart, _redactEnd; // normalised, while drawing a box

  NormalizedRect? get _pendingRedaction {
    final a = _redactStart, b = _redactEnd;
    if (a == null || b == null) return null;
    final l = math.min(a.dx, b.dx), r = math.max(a.dx, b.dx);
    final t = math.min(a.dy, b.dy), btm = math.max(a.dy, b.dy);
    return r - l < 0.005 || btm - t < 0.005
        ? null
        : NormalizedRect(l, t, r, btm);
  }

  Offset _normalise(Offset p, Rect dest) => Offset(
    ((p.dx - dest.left) / dest.width).clamp(0.0, 1.0),
    ((p.dy - dest.top) / dest.height).clamp(0.0, 1.0),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final fitted = applyBoxFit(
        BoxFit.contain,
        widget.imageSize,
        constraints.biggest,
      ).destination;
      final dest = Alignment.center.inscribe(
        fitted,
        Offset.zero & constraints.biggest,
      );
      final colors = Theme.of(context).colorScheme;
      final onRedact = widget.onRedact;
      if (onRedact != null) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => setState(
            () => _redactStart = _redactEnd = _normalise(d.localPosition, dest),
          ),
          onPanUpdate: (d) =>
              setState(() => _redactEnd = _normalise(d.localPosition, dest)),
          onPanEnd: (_) {
            final r = _pendingRedaction;
            setState(() => _redactStart = _redactEnd = null);
            if (r != null) onRedact(r);
          },
          child: Stack(
            children: [
              Positioned.fromRect(
                rect: dest,
                child: Image(image: widget.image, fit: BoxFit.fill),
              ),
              if (_pendingRedaction case final r?)
                Positioned(
                  left: dest.left + r.left * dest.width,
                  top: dest.top + r.top * dest.height,
                  width: r.width * dest.width,
                  height: r.height * dest.height,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xCC000000),
                      border: Border.all(color: colors.primary, width: 2),
                    ),
                  ),
                ),
            ],
          ),
        );
      }
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: widget.editable
            ? (d) => _drag = _hit(d.localPosition, dest)
            : null,
        onPanUpdate: widget.editable ? (d) => _update(d.delta, dest) : null,
        onPanEnd: widget.editable ? (_) => _drag = null : null,
        child: Stack(
          children: [
            Positioned.fromRect(
              rect: dest,
              child: Image(image: widget.image, fit: BoxFit.fill),
            ),
            Positioned.fill(
              child: CustomPaint(
                painter: _CropPainter(
                  imageRect: dest,
                  crop: widget.rect,
                  showHandles: widget.editable,
                  accent: colors.primary,
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  Rect _toScreen(Rect dest) => Rect.fromLTRB(
    dest.left + widget.rect.left * dest.width,
    dest.top + widget.rect.top * dest.height,
    dest.left + widget.rect.right * dest.width,
    dest.top + widget.rect.bottom * dest.height,
  );

  _Drag? _hit(Offset p, Rect dest) {
    final r = _toScreen(dest);
    final corners = {
      _Drag.topLeft: r.topLeft,
      _Drag.topRight: r.topRight,
      _Drag.bottomLeft: r.bottomLeft,
      _Drag.bottomRight: r.bottomRight,
    };
    for (final e in corners.entries) {
      if ((e.value - p).distance <= _handleHitRadius) return e.key;
    }
    return r.contains(p) ? _Drag.move : null;
  }

  void _update(Offset delta, Rect dest) {
    final drag = _drag;
    if (drag == null || dest.isEmpty) return;
    final dx = delta.dx / dest.width, dy = delta.dy / dest.height;
    var l = widget.rect.left, t = widget.rect.top;
    var r = widget.rect.right, b = widget.rect.bottom;
    switch (drag) {
      case _Drag.move:
        final mx = dx.clamp(-l, 1 - r), my = dy.clamp(-t, 1 - b);
        l += mx;
        r += mx;
        t += my;
        b += my;
      case _Drag.topLeft:
        l = (l + dx).clamp(0.0, r - _minSize);
        t = (t + dy).clamp(0.0, b - _minSize);
      case _Drag.topRight:
        r = (r + dx).clamp(l + _minSize, 1.0);
        t = (t + dy).clamp(0.0, b - _minSize);
      case _Drag.bottomLeft:
        l = (l + dx).clamp(0.0, r - _minSize);
        b = (b + dy).clamp(t + _minSize, 1.0);
      case _Drag.bottomRight:
        r = (r + dx).clamp(l + _minSize, 1.0);
        b = (b + dy).clamp(t + _minSize, 1.0);
    }
    widget.onChanged(NormalizedRect(l, t, r, b));
  }
}

class _CropPainter extends CustomPainter {
  _CropPainter({
    required this.imageRect,
    required this.crop,
    required this.showHandles,
    required this.accent,
  });

  final Rect imageRect;
  final NormalizedRect crop;
  final bool showHandles;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTRB(
      imageRect.left + crop.left * imageRect.width,
      imageRect.top + crop.top * imageRect.height,
      imageRect.left + crop.right * imageRect.width,
      imageRect.top + crop.bottom * imageRect.height,
    );
    final shade = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(imageRect)
      ..addRect(r);
    canvas.drawPath(shade, Paint()..color = const Color(0x99000000));
    if (!showHandles) return;
    canvas.drawRect(
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = accent,
    );
    final handle = Paint()..color = accent;
    final len = math.min(24.0, math.min(r.width, r.height) / 3);
    for (final (c, sx, sy) in [
      (r.topLeft, 1.0, 1.0),
      (r.topRight, -1.0, 1.0),
      (r.bottomLeft, 1.0, -1.0),
      (r.bottomRight, -1.0, -1.0),
    ]) {
      canvas
        ..drawRect(Rect.fromPoints(c, c + Offset(len * sx, 5 * sy)), handle)
        ..drawRect(Rect.fromPoints(c, c + Offset(5 * sx, len * sy)), handle);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) =>
      old.imageRect != imageRect ||
      old.crop != crop ||
      old.showHandles != showHandles ||
      old.accent != accent;
}
