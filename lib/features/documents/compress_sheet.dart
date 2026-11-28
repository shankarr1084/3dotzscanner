import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/imaging/image_ops.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/ui/formatting.dart';
import '../../data/document_store.dart';

/// Shrinks the stored pages of [doc] in place (see DocumentStore.compress).
Future<void> showCompressSheet(BuildContext context, DocumentDetail doc) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      isDismissible: false,
      builder: (_) => _CompressSheet(doc: doc),
    );

final _documentSizeProvider = FutureProvider.autoDispose.family<int, String>(
  (ref, id) => ref.watch(documentStoreProvider).documentSize(id),
);

class _CompressSheet extends ConsumerStatefulWidget {
  const _CompressSheet({required this.doc});
  final DocumentDetail doc;

  @override
  ConsumerState<_CompressSheet> createState() => _CompressSheetState();
}

class _CompressSheetState extends ConsumerState<_CompressSheet> {
  PageCompression _level = PageCompression.medium;
  (int, int)? _progress; // non-null while working

  Future<void> _run() async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _progress = (0, widget.doc.pages.length));
    try {
      final r = await ref
          .read(documentStoreProvider)
          .compress(
            widget.doc.id,
            _level,
            onProgress: (done, total) {
              if (mounted) setState(() => _progress = (done, total));
            },
          );
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            r.pagesChanged == 0
                ? 'The pages are already this small.'
                : 'Compressed ${pagesLabel(r.pagesChanged)}: '
                      '${formatBytes(r.before)} → ${formatBytes(r.after)}',
          ),
        ),
      );
    } on Exception catch (e) {
      SafeLogger.event('compress_failed', errorType: e);
      if (mounted) setState(() => _progress = null);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Compression stopped. Pages done so far are kept.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = ref.watch(_documentSizeProvider(widget.doc.id)).value;
    final progress = _progress;
    final busy = progress != null;
    return PopScope(
      canPop: !busy,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Compress document', style: theme.textTheme.titleLarge),
              Text(
                '${widget.doc.title} · ${pagesLabel(widget.doc.pages.length)}'
                '${size == null ? '' : ' · ${formatBytes(size)}'}',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              RadioGroup<PageCompression>(
                groupValue: _level,
                onChanged: (v) {
                  if (v != null && !busy) setState(() => _level = v);
                },
                child: Column(
                  children: [
                    for (final l in PageCompression.values)
                      RadioListTile<PageCompression>(
                        value: l,
                        contentPadding: EdgeInsets.zero,
                        title: Text(l.label),
                        subtitle: Text(l.description),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Pages are replaced by smaller versions; the original '
                      'resolution can\'t be restored. Annotations and '
                      'recognised text are kept. Use Duplicate first to keep '
                      'a full-quality copy.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (progress != null) ...[
                LinearProgressIndicator(
                  value: progress.$2 == 0 ? null : progress.$1 / progress.$2,
                ),
                const SizedBox(height: 8),
                Text(
                  'Compressing page ${(progress.$1 + 1).clamp(1, progress.$2)} '
                  'of ${progress.$2}…',
                ),
                const SizedBox(height: 8),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: busy ? null : () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: busy ? null : _run,
                    icon: const Icon(Icons.compress),
                    label: const Text('Compress'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
