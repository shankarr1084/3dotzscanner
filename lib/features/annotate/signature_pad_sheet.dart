import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../data/annotations.dart';
import '../../data/settings_repository.dart';
import 'annotation_painter.dart';

/// The saved signature (in the encrypted database), or null.
final savedSignatureProvider = FutureProvider.autoDispose<Signature?>((
  ref,
) async {
  final json = await ref
      .watch(settingsRepositoryProvider)
      .read(SettingKeys.signature);
  if (json == null) return null;
  try {
    return Signature.fromJson(json);
  } on FormatException {
    return null;
  }
});

/// Returns a signature to place: the saved one, or a newly drawn one
/// (optionally saved for next time). Null if cancelled.
Future<Signature?> pickSignature(BuildContext context) =>
    showModalBottomSheet<Signature>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const _SignatureSheet(),
    );

Future<void> deleteSavedSignature(WidgetRef ref) async {
  await ref.read(settingsRepositoryProvider).delete(SettingKeys.signature);
  ref.invalidate(savedSignatureProvider);
}

class _SignatureSheet extends ConsumerStatefulWidget {
  const _SignatureSheet();

  @override
  ConsumerState<_SignatureSheet> createState() => _SignatureSheetState();
}

class _SignatureSheetState extends ConsumerState<_SignatureSheet> {
  bool _drawNew = false;
  bool _save = true;
  final List<List<NPoint>> _strokes = [];

  Future<void> _done() async {
    final sig = Signature.fromRawStrokes(_strokes);
    if (sig == null) return;
    if (_save) {
      await ref
          .read(settingsRepositoryProvider)
          .write(SettingKeys.signature, sig.toJson());
      ref.invalidate(savedSignatureProvider);
    }
    if (mounted) Navigator.pop(context, sig);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final saved = ref.watch(savedSignatureProvider).value;
    final showSaved = saved != null && !_drawNew;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              showSaved ? 'Your signature' : 'Draw your signature',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            AspectRatio(
              aspectRatio: 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: theme.colorScheme.outline),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: showSaved
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Center(
                          child: AspectRatio(
                            aspectRatio: saved.aspect,
                            child: CustomPaint(
                              painter: AnnotationPainter([
                                SignatureStamp(
                                  rect: const NRect(0, 0, 1, 1),
                                  strokes: saved.strokes,
                                  color: InkColor.black,
                                ),
                              ]),
                            ),
                          ),
                        ),
                      )
                    : _Pad(strokes: _strokes, onChanged: () => setState(() {})),
              ),
            ),
            const SizedBox(height: 12),
            if (showSaved) ...[
              FilledButton(
                onPressed: () => Navigator.pop(context, saved),
                child: const Text('Use this signature'),
              ),
              TextButton(
                onPressed: () => setState(() => _drawNew = true),
                child: const Text('Draw a new one'),
              ),
            ] else ...[
              Text(
                'Sign inside the box with your finger.',
                style: theme.textTheme.bodySmall,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Save for next time'),
                subtitle: const Text('Stored encrypted on this device'),
                value: _save,
                onChanged: (v) => setState(() => _save = v),
              ),
              Row(
                children: [
                  TextButton(
                    onPressed: _strokes.isEmpty
                        ? null
                        : () => setState(_strokes.clear),
                    child: const Text('Clear'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: _strokes.isEmpty ? null : _done,
                    child: const Text('Done'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Pad extends StatelessWidget {
  const _Pad({required this.strokes, required this.onChanged});
  final List<List<NPoint>> strokes;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      NPoint norm(Offset o) => NPoint(o.dx / c.maxWidth, o.dy / c.maxHeight);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (d) {
          strokes.add([norm(d.localPosition)]);
          onChanged();
        },
        onPanUpdate: (d) {
          strokes.last.add(norm(d.localPosition));
          onChanged();
        },
        child: CustomPaint(
          size: Size.infinite,
          painter: AnnotationPainter([
            for (final s in strokes)
              InkStroke(points: s, color: InkColor.black, width: 0.008),
          ]),
        ),
      );
    },
  );
}
