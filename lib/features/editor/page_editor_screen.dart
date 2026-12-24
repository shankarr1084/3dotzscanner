import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/imaging/image_ops.dart';
import '../../core/logging/safe_logger.dart';
import 'crop_overlay.dart';

class EditorArgs {
  const EditorArgs({
    required this.image,
    required this.pageNumber,
    required this.pageCount,
    this.replacing = false,
  });

  final Uint8List image;
  final int pageNumber;
  final int pageCount;

  /// Editing a page that is already saved (not a fresh scan).
  final bool replacing;
}

enum _Tool { crop, filter, adjust, redact }

/// Edits one page. Pops with the processed JPEG, or null if the user discards
/// the scan.
class PageEditorScreen extends ConsumerStatefulWidget {
  const PageEditorScreen({super.key, required this.args});

  final EditorArgs args;

  @override
  ConsumerState<PageEditorScreen> createState() => _PageEditorScreenState();
}

class _PageEditorScreenState extends ConsumerState<PageEditorScreen> {
  EditParams _params = const EditParams();
  Uint8List? _base; // downscaled working copy
  Uint8List? _rendered; // _base with rotation/filter/adjustments, uncropped
  Size? _renderedSize;
  _Tool? _tool;
  bool _saving = false;
  int _renderGeneration = 0;

  // Live slider values; committed to _params when a drag ends.
  double _brightness = 0, _contrast = 0;

  ImageOps get _ops => ref.read(imageOpsProvider);

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    try {
      _base = await _ops.preview(widget.args.image);
      await _render();
    } on ImageDecodeException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This page could not be read.')),
      );
    }
  }

  Future<void> _render() async {
    final base = _base;
    if (base == null) return;
    final generation = ++_renderGeneration;
    final uncropped = _params.copyWith(crop: NormalizedRect.full);
    // Nothing to apply (e.g. right after capture): show the preview as is.
    final out = uncropped.isIdentity ? base : await _ops.apply(base, uncropped);
    final decoded = await decodeImageFromList(out);
    final size = Size(decoded.width.toDouble(), decoded.height.toDouble());
    decoded.dispose();
    if (!mounted || generation != _renderGeneration) return;
    setState(() {
      _rendered = out;
      _renderedSize = size;
    });
  }

  void _update(EditParams p) {
    setState(() => _params = p);
    unawaited(_render());
  }

  void _rotate() => _update(
    // The crop rectangle is relative to the rotated image, so reset it;
    // redaction boxes turn with the page.
    _params.copyWith(
      quarterTurns: (_params.quarterTurns + 1) % 4,
      crop: NormalizedRect.full,
      redactions: [for (final r in _params.redactions) r.rotatedClockwise()],
    ),
  );

  void _setRedactions(List<NormalizedRect> r) =>
      _update(_params.copyWith(redactions: r));

  Future<void> _done() async {
    setState(() => _saving = true);
    try {
      // Always re-encode, even without edits: this strips EXIF metadata.
      final out = await _ops.apply(widget.args.image, _params);
      if (mounted) context.pop(out);
    } on Exception catch (e) {
      SafeLogger.event('page_edit_failed', errorType: e);
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not process this page.')),
      );
    }
  }

  Future<void> _confirmDiscard() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          widget.args.replacing ? 'Discard changes?' : 'Discard this scan?',
        ),
        content: Text(
          widget.args.replacing
              ? 'The page stays as it was.'
              : 'Pages from this scan will not be saved.',
        ),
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
    if (discard == true && mounted) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    final args = widget.args;
    final isLast = args.pageNumber >= args.pageCount;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving) unawaited(_confirmDiscard());
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: args.replacing ? 'Discard changes' : 'Discard scan',
            icon: const Icon(Icons.close),
            onPressed: _saving ? null : _confirmDiscard,
          ),
          title: Text(
            args.pageCount > 1
                ? 'Page ${args.pageNumber} of ${args.pageCount}'
                : 'Edit page',
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: _saving || _rendered == null ? null : _done,
                child: _saving
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(isLast ? 'Save' : 'Next'),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: _rendered == null
                      ? const Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CircularProgressIndicator(),
                              SizedBox(height: 16),
                              Text('Preparing the page…'),
                            ],
                          ),
                        )
                      : CropOverlay(
                          image: MemoryImage(_rendered!),
                          imageSize: _renderedSize!,
                          rect: _params.crop,
                          editable: _tool == _Tool.crop,
                          onChanged: (r) => setState(
                            () => _params = _params.copyWith(crop: r),
                          ),
                          onRedact: _tool == _Tool.redact
                              ? (r) =>
                                    _setRedactions([..._params.redactions, r])
                              : null,
                        ),
                ),
              ),
              _ToolPanel(
                tool: _tool,
                params: _params,
                brightness: _brightness,
                contrast: _contrast,
                onFilter: (f) => _update(_params.copyWith(filter: f)),
                onResetCrop: () => setState(
                  () => _params = _params.copyWith(crop: NormalizedRect.full),
                ),
                onBrightness: (v) => setState(() => _brightness = v),
                onContrast: (v) => setState(() => _contrast = v),
                onAdjustEnd: () => _update(
                  _params.copyWith(
                    brightness: _brightness,
                    contrast: _contrast,
                  ),
                ),
                onUndoRedaction: () => _setRedactions(
                  _params.redactions.sublist(0, _params.redactions.length - 1),
                ),
              ),
              _ToolBar(
                selected: _tool,
                onSelect: (t) => setState(() => _tool = _tool == t ? null : t),
                onRotate: _rotate,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolBar extends StatelessWidget {
  const _ToolBar({
    required this.selected,
    required this.onSelect,
    required this.onRotate,
  });

  final _Tool? selected;
  final ValueChanged<_Tool> onSelect;
  final VoidCallback onRotate;

  @override
  Widget build(BuildContext context) {
    Widget tool(IconData icon, String label, VoidCallback onTap, bool active) =>
        Expanded(
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    color: active
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                  const SizedBox(height: 4),
                  Text(label, style: Theme.of(context).textTheme.labelMedium),
                ],
              ),
            ),
          ),
        );

    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Row(
        children: [
          tool(
            Icons.crop,
            'Crop',
            () => onSelect(_Tool.crop),
            selected == _Tool.crop,
          ),
          tool(Icons.rotate_right, 'Rotate', onRotate, false),
          tool(
            Icons.filter_b_and_w,
            'Filter',
            () => onSelect(_Tool.filter),
            selected == _Tool.filter,
          ),
          tool(
            Icons.tune,
            'Adjust',
            () => onSelect(_Tool.adjust),
            selected == _Tool.adjust,
          ),
          tool(
            Icons.format_strikethrough,
            'Redact',
            () => onSelect(_Tool.redact),
            selected == _Tool.redact,
          ),
        ],
      ),
    );
  }
}

class _ToolPanel extends StatelessWidget {
  const _ToolPanel({
    required this.tool,
    required this.params,
    required this.brightness,
    required this.contrast,
    required this.onFilter,
    required this.onResetCrop,
    required this.onBrightness,
    required this.onContrast,
    required this.onAdjustEnd,
    required this.onUndoRedaction,
  });

  final _Tool? tool;
  final EditParams params;
  final double brightness, contrast;
  final ValueChanged<PageFilter> onFilter;
  final VoidCallback onResetCrop;
  final ValueChanged<double> onBrightness, onContrast;
  final VoidCallback onAdjustEnd;
  final VoidCallback onUndoRedaction;

  static const _filterLabels = {
    PageFilter.original: 'Original',
    PageFilter.magicColour: 'Magic colour',
    PageFilter.removeShadows: 'No shadow',
    PageFilter.greyscale: 'Greyscale',
    PageFilter.blackWhite: 'B&W',
  };

  @override
  Widget build(BuildContext context) {
    final child = switch (tool) {
      null => null,
      _Tool.crop => Row(
        children: [
          const Expanded(child: Text('Drag the corners to crop.')),
          TextButton(
            onPressed: params.crop.isFull ? null : onResetCrop,
            child: const Text('Reset'),
          ),
        ],
      ),
      _Tool.filter => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final f in _filterLabels.keys)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(_filterLabels[f]!),
                  selected: params.filter == f,
                  onSelected: (_) => onFilter(f),
                ),
              ),
          ],
        ),
      ),
      _Tool.redact => Row(
        children: [
          const Expanded(
            child: Text(
              'Drag over anything to black it out. The covered pixels are '
              'removed from the saved page.',
            ),
          ),
          TextButton(
            onPressed: params.redactions.isEmpty ? null : onUndoRedaction,
            child: const Text('Undo'),
          ),
        ],
      ),
      _Tool.adjust => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _LabeledSlider(
            icon: Icons.brightness_6,
            label: 'Brightness',
            value: brightness,
            onChanged: onBrightness,
            onChangeEnd: onAdjustEnd,
          ),
          _LabeledSlider(
            icon: Icons.contrast,
            label: 'Contrast',
            value: contrast,
            onChanged: onContrast,
            onChangeEnd: onAdjustEnd,
          ),
        ],
      ),
    };
    return AnimatedSize(
      duration: const Duration(milliseconds: 150),
      child: child == null
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: child,
            ),
    );
  }
}

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    required this.icon,
    required this.label,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final IconData icon;
  final String label;
  final double value;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 20, semanticLabel: label),
      Expanded(
        child: Slider(
          value: value,
          min: -1,
          max: 1,
          label: label,
          onChanged: onChanged,
          onChangeEnd: (_) => onChangeEnd(),
        ),
      ),
    ],
  );
}
