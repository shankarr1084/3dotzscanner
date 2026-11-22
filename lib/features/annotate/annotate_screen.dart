import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/logging/safe_logger.dart';
import '../../data/annotations.dart';
import '../../data/document_store.dart';
import 'annotated_page.dart';
import 'annotation_painter.dart';
import 'signature_pad_sheet.dart';

enum _Tool { pen, highlighter, text, sign, erase }

enum _Thickness {
  thin(0.0025),
  medium(0.004),
  thick(0.007);

  const _Thickness(this.width);
  final double width;
}

/// Draw, highlight, type and sign on one page. Annotations are saved as
/// vectors next to the page; the page image itself is never modified.
class AnnotateScreen extends ConsumerStatefulWidget {
  const AnnotateScreen({
    super.key,
    required this.documentId,
    required this.pageIndex,
  });

  final String documentId;
  final int pageIndex;

  @override
  ConsumerState<AnnotateScreen> createState() => _AnnotateScreenState();
}

class _AnnotateScreenState extends ConsumerState<AnnotateScreen> {
  List<Annotation>? _items; // null until loaded from the page
  final List<List<Annotation>> _undo = [];
  bool _dirty = false;
  bool _saving = false;

  _Tool _tool = _Tool.pen;
  InkColor _penColor = InkColor.black;
  _Thickness _thickness = _Thickness.medium;
  static const _highlighterWidth = 0.025;
  static const _textSize = 0.028;

  // Gesture state.
  List<NPoint>? _stroke;
  Annotation? _selected;
  NPoint? _dragStart;
  Annotation? _dragOriginal;
  bool _resizing = false;

  PageInfo? _page(DocumentDetail? doc) =>
      doc != null && widget.pageIndex < doc.pages.length
      ? doc.pages[widget.pageIndex]
      : null;

  void _commit(List<Annotation> next) {
    _undo.add(_items!);
    setState(() {
      _items = next;
      _dirty = true;
    });
  }

  void _undoLast() {
    if (_undo.isEmpty) return;
    setState(() {
      _items = _undo.removeLast();
      _selected = null;
      _dirty = true;
    });
  }

  // ---- gestures -----------------------------------------------------------

  NPoint _norm(Offset o, Size s) => NPoint(
    (o.dx / s.width).clamp(0.0, 1.0),
    (o.dy / s.height).clamp(0.0, 1.0),
  );

  Annotation? _hit(Offset pos, Size size, {required bool movableOnly}) {
    final p = _norm(pos, size);
    final tolerance = 14 / size.width;
    for (final a in _items!.reversed) {
      if (movableOnly && a is InkStroke) continue;
      final hit = switch (a) {
        InkStroke() => a.hits(p, tolerance),
        _ => pixelBounds(a, size).inflate(10).contains(pos),
      };
      if (hit) return a;
    }
    return null;
  }

  bool _onResizeHandle(Offset pos, Size size) {
    final sel = _selected;
    if (sel is! SignatureStamp) return false;
    return (pixelBounds(sel, size).inflate(4).bottomRight - pos).distance < 28;
  }

  void _panStart(Offset pos, Size size) {
    switch (_tool) {
      case _Tool.pen:
      case _Tool.highlighter:
        setState(() => _stroke = [_norm(pos, size)]);
      case _Tool.erase:
        _eraseAt(pos, size);
      case _Tool.text:
      case _Tool.sign:
        if (_onResizeHandle(pos, size)) {
          _resizing = true;
        } else {
          final hit = _hit(pos, size, movableOnly: true);
          setState(() => _selected = hit);
          if (hit == null) return;
        }
        _dragStart = _norm(pos, size);
        _dragOriginal = _selected;
        _undo.add(_items!);
    }
  }

  void _panUpdate(Offset pos, Size size) {
    switch (_tool) {
      case _Tool.pen:
      case _Tool.highlighter:
        setState(() => _stroke?.add(_norm(pos, size)));
      case _Tool.erase:
        _eraseAt(pos, size);
      case _Tool.text:
      case _Tool.sign:
        final original = _dragOriginal, start = _dragStart;
        if (original == null || start == null) return;
        final d = _norm(pos, size) - start;
        final moved = switch (original) {
          SignatureStamp() when _resizing => _resized(original, d, size),
          SignatureStamp() => original.copyWith(rect: original.rect.shift(d)),
          TextNote() => original.movedBy(d),
          InkStroke() => original,
        };
        setState(() {
          final i = _items!.indexOf(_selected!);
          if (i < 0) return;
          _items = [..._items!]..[i] = moved;
          _selected = moved;
          _dirty = true;
        });
    }
  }

  /// Resizes from the bottom-right corner, keeping the signature's shape.
  SignatureStamp _resized(SignatureStamp s, NPoint d, Size size) {
    final aspectPx =
        (s.rect.width * size.width) / (s.rect.height * size.height);
    final w = math.max(0.06, s.rect.width + d.x);
    final h = (w * size.width / aspectPx) / size.height;
    return s.copyWith(rect: NRect(s.rect.left, s.rect.top, w, h));
  }

  void _panEnd() {
    final stroke = _stroke;
    if (stroke != null) {
      final highlighter = _tool == _Tool.highlighter;
      _commit([
        ..._items!,
        InkStroke(
          points: stroke,
          color: highlighter ? InkColor.yellow : _penColor,
          width: highlighter ? _highlighterWidth : _thickness.width,
          highlighter: highlighter,
        ).simplified(),
      ]);
    }
    if (_dragOriginal != null && _dragOriginal == _selected) {
      _undo.removeLast(); // tapped without moving
    }
    _stroke = null;
    _dragStart = null;
    _dragOriginal = null;
    _resizing = false;
  }

  void _eraseAt(Offset pos, Size size) {
    final hit = _hit(pos, size, movableOnly: false);
    if (hit == null) return;
    if (_selected == hit) _selected = null;
    _commit([..._items!]..remove(hit));
  }

  Future<void> _tap(Offset pos, Size size) async {
    switch (_tool) {
      case _Tool.erase:
        _eraseAt(pos, size);
      case _Tool.text:
        final hit = _hit(pos, size, movableOnly: true);
        if (hit is TextNote) {
          final text = await _askText(hit.text);
          if (text == null) return;
          final i = _items!.indexOf(hit);
          _commit(
            [..._items!]
              ..[i] = TextNote(
                position: hit.position,
                text: text,
                color: hit.color,
                size: hit.size,
              ),
          );
        } else if (hit == null) {
          final text = await _askText('');
          if (text == null) return;
          final note = TextNote(
            position: _norm(pos, size),
            text: text,
            color: _penColor,
            size: _textSize,
          );
          _commit([..._items!, note]);
          setState(() => _selected = note);
        } else {
          setState(() => _selected = hit);
        }
      case _Tool.sign:
        final hit = _hit(pos, size, movableOnly: true);
        if (hit != null) {
          setState(() => _selected = hit);
          return;
        }
        await _placeSignature(_norm(pos, size), size);
      case _Tool.pen:
      case _Tool.highlighter:
        break; // drawing happens on pan
    }
  }

  Future<void> _placeSignature(NPoint at, Size size) async {
    final sig = await pickSignature(context);
    if (sig == null || !mounted) return;
    // Default: 40% of the page width, shape kept, centred on the tap.
    const w = 0.4;
    final h = (w * size.width / sig.aspect) / size.height;
    final stamp = SignatureStamp(
      rect: NRect(
        (at.x - w / 2).clamp(0.0, 1 - w),
        (at.y - h / 2).clamp(0.0, math.max(0.0, 1 - h)),
        w,
        h,
      ),
      strokes: sig.strokes,
      color: _penColor == InkColor.yellow ? InkColor.black : _penColor,
    );
    _commit([..._items!, stamp]);
    setState(() => _selected = stamp);
  }

  Future<String?> _askText(String initial) => showDialog<String>(
    context: context,
    builder: (context) => _TextDialog(initial: initial),
  );

  // ---- save / leave ---------------------------------------------------------

  Future<void> _save(PageInfo page) async {
    setState(() => _saving = true);
    try {
      final store = ref.read(documentStoreProvider);
      final bytes = await ref.read(pageImageProvider(page.id).future);
      final items = _items!;
      final thumb = await renderAnnotatedThumbnail(bytes, items);
      await store.saveAnnotations(page.id, items, thumbnail: thumb);
      if (mounted) context.pop();
    } on Exception catch (e) {
      SafeLogger.event('annotations_save_failed', errorType: e);
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the annotations.')),
      );
    }
  }

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('Your annotations on this page will not be saved.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) context.pop();
  }

  // ---- UI -------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final doc = ref.watch(documentProvider(widget.documentId)).value;
    final page = _page(doc);
    if (page == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final items = _items ??= [...page.annotations];
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) unawaited(_confirmLeave());
      },
      child: Scaffold(
        backgroundColor: colors.surfaceContainerHighest,
        appBar: AppBar(
          title: Text('Annotate page ${widget.pageIndex + 1}'),
          actions: [
            IconButton(
              tooltip: 'Undo',
              icon: const Icon(Icons.undo),
              onPressed: _undo.isEmpty || _saving ? null : _undoLast,
            ),
            if (_selected != null)
              IconButton(
                tooltip: 'Delete selected',
                icon: const Icon(Icons.delete_outline),
                onPressed: () {
                  final sel = _selected!;
                  _selected = null;
                  _commit([...items]..remove(sel));
                },
              ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: _dirty && !_saving ? () => _save(page) : null,
                child: _saving
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Save'),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: AnnotatedPage(
                    pageId: page.id,
                    annotations: [
                      ...items,
                      if (_stroke case final s?)
                        InkStroke(
                          points: s,
                          color: _tool == _Tool.highlighter
                              ? InkColor.yellow
                              : _penColor,
                          width: _tool == _Tool.highlighter
                              ? _highlighterWidth
                              : _thickness.width,
                          highlighter: _tool == _Tool.highlighter,
                        ),
                    ],
                    selected: _selected,
                    overlay: LayoutBuilder(
                      builder: (context, c) {
                        final size = c.biggest;
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onPanStart: (d) => _panStart(d.localPosition, size),
                          onPanUpdate: (d) => _panUpdate(d.localPosition, size),
                          onPanEnd: (_) => _panEnd(),
                          onTapUp: (d) => _tap(d.localPosition, size),
                        );
                      },
                    ),
                  ),
                ),
              ),
              _ToolOptions(
                tool: _tool,
                color: _penColor,
                thickness: _thickness,
                onColor: (c) => setState(() => _penColor = c),
                onThickness: (t) => setState(() => _thickness = t),
              ),
              _ToolBar(
                tool: _tool,
                onTool: (t) => setState(() {
                  _tool = t;
                  _selected = null;
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolBar extends StatelessWidget {
  const _ToolBar({required this.tool, required this.onTool});
  final _Tool tool;
  final ValueChanged<_Tool> onTool;

  static const _items = {
    _Tool.pen: (Icons.edit, 'Pen'),
    _Tool.highlighter: (Icons.border_color, 'Highlight'),
    _Tool.text: (Icons.text_fields, 'Text'),
    _Tool.sign: (Icons.draw, 'Sign'),
    _Tool.erase: (Icons.auto_fix_normal, 'Erase'),
  };

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainer,
      child: Row(
        children: [
          for (final MapEntry(key: t, value: (icon, label)) in _items.entries)
            Expanded(
              child: InkWell(
                onTap: () => onTool(t),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, color: t == tool ? colors.primary : null),
                      const SizedBox(height: 4),
                      Text(
                        label,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(
                              color: t == tool ? colors.primary : null,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ToolOptions extends StatelessWidget {
  const _ToolOptions({
    required this.tool,
    required this.color,
    required this.thickness,
    required this.onColor,
    required this.onThickness,
  });

  final _Tool tool;
  final InkColor color;
  final _Thickness thickness;
  final ValueChanged<InkColor> onColor;
  final ValueChanged<_Thickness> onThickness;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = switch (tool) {
      _Tool.pen => null,
      _Tool.highlighter => 'Drag over text to highlight it.',
      _Tool.text => 'Tap to add text. Tap text to edit, drag to move.',
      _Tool.sign =>
        'Tap to place your signature. Drag to move, '
            'drag the round handle to resize.',
      _Tool.erase => 'Tap or swipe over an annotation to remove it.',
    };
    final showColors =
        tool == _Tool.pen || tool == _Tool.text || tool == _Tool.sign;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        children: [
          if (showColors)
            for (final c in [InkColor.black, InkColor.blue, InkColor.red])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: InkResponse(
                  onTap: () => onColor(c),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: Color(c.argb),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: c == color
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outlineVariant,
                        width: c == color ? 3 : 1,
                      ),
                    ),
                    child: Semantics(
                      label: '${c.name} ink${c == color ? ', selected' : ''}',
                    ),
                  ),
                ),
              ),
          if (tool == _Tool.pen) ...[
            const SizedBox(width: 8),
            SegmentedButton<_Thickness>(
              showSelectedIcon: false,
              segments: [
                for (final t in _Thickness.values)
                  ButtonSegment(
                    value: t,
                    tooltip: t.name,
                    label: Container(
                      width: 18,
                      height: 2.0 + t.index * 2.5,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
              ],
              selected: {thickness},
              onSelectionChanged: (s) => onThickness(s.single),
            ),
          ],
          if (hint != null)
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(left: showColors ? 8 : 0),
                child: Text(hint, style: theme.textTheme.bodySmall),
              ),
            ),
        ],
      ),
    );
  }
}

class _TextDialog extends StatefulWidget {
  const _TextDialog({required this.initial});
  final String initial;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? get _error {
    final t = _controller.text;
    if (t.isEmpty || TextNote.isSupportedText(t)) return null;
    return 'Only Latin letters, digits and punctuation can be exported';
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.initial.isEmpty ? 'Add text' : 'Edit text'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: TextNote.maxLength,
      decoration: InputDecoration(errorText: _error),
      onChanged: (_) => setState(() {}),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: TextNote.isSupportedText(_controller.text)
            ? () => Navigator.pop(context, _controller.text.trim())
            : null,
        child: const Text('OK'),
      ),
    ],
  );
}
