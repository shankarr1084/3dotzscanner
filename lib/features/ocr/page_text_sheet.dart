import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/security/sensitive_clipboard.dart';
import '../../data/document_store.dart';

/// Recognised text of one page. Copying goes through [SensitiveClipboard]
/// (auto-cleared, kept off clipboard previews and other devices), including
/// copying a selection.
Future<void> showPageTextSheet(
  BuildContext context, {
  required String documentId,
  required PageInfo page,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _PageTextSheet(documentId: documentId, initial: page),
);

class _PageTextSheet extends ConsumerWidget {
  const _PageTextSheet({required this.documentId, required this.initial});
  final String documentId;
  final PageInfo initial;

  Future<void> _copy(BuildContext context, String text) async {
    final messenger = ScaffoldMessenger.of(context);
    await const SensitiveClipboard().copy(text);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Copied. The clipboard clears in '
          '${SensitiveClipboard.clearAfter.inSeconds} seconds.',
        ),
      ),
    );
  }

  /// Fix recognition mistakes; search and exported PDFs use the result.
  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    String pageId,
    String current,
  ) async {
    final edited = await showDialog<String>(
      context: context,
      builder: (_) => _EditTextDialog(initial: current),
    );
    if (edited == null || edited == current) return;
    await ref.read(documentStoreProvider).saveEditedText(pageId, edited);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // Follow the page's live OCR status while the sheet is open.
    final page =
        ref
            .watch(documentProvider(documentId))
            .value
            ?.pages
            .where((p) => p.id == initial.id)
            .firstOrNull ??
        initial;
    final text = ref.watch(pageTextProvider((page.id, page.ocrStatus)));
    final body = switch ((page.ocrStatus, text)) {
      (_, AsyncData(value: final t?)) when t.trim().isNotEmpty => t,
      (OcrStatus.pending, _) => null,
      _ => '',
    };
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Text on page ${page.position + 1}',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  if (body != null)
                    IconButton(
                      tooltip: body.isEmpty ? 'Add text' : 'Correct text',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => _edit(context, ref, page.id, body),
                    ),
                  if (body != null && body.isNotEmpty)
                    FilledButton.tonalIcon(
                      onPressed: () => _copy(context, body),
                      icon: const Icon(Icons.copy),
                      label: const Text('Copy all'),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (body == null)
                const Row(
                  children: [
                    SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: 12),
                    Text('Recognising text…'),
                  ],
                )
              else if (body.isEmpty)
                Text(
                  page.ocrStatus == OcrStatus.failed
                      ? 'Text could not be recognised on this page.'
                      : 'No text found on this page.',
                )
              else
                Flexible(
                  child: SingleChildScrollView(
                    child: SelectableText(
                      body,
                      style: theme.textTheme.bodyLarge,
                      contextMenuBuilder: (context, state) {
                        final selection = state.textEditingValue.selection;
                        final selected = selection.textInside(body);
                        return AdaptiveTextSelectionToolbar.buttonItems(
                          anchors: state.contextMenuAnchors,
                          buttonItems: [
                            if (selected.isNotEmpty)
                              ContextMenuButtonItem(
                                label: 'Copy',
                                onPressed: () {
                                  state.hideToolbar();
                                  _copy(context, selected);
                                },
                              ),
                            ContextMenuButtonItem(
                              type: ContextMenuButtonType.selectAll,
                              onPressed: () => state.selectAll(
                                SelectionChangedCause.toolbar,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Recognised on this device. It may contain mistakes.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  if (page.ocrStatus != OcrStatus.pending)
                    TextButton.icon(
                      onPressed: () =>
                          ref.read(documentStoreProvider).retryOcr(page.id),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Recognise again'),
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

class _EditTextDialog extends StatefulWidget {
  const _EditTextDialog({required this.initial});
  final String initial;

  @override
  State<_EditTextDialog> createState() => _EditTextDialogState();
}

class _EditTextDialogState extends State<_EditTextDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Correct text'),
    content: SizedBox(
      width: double.maxFinite,
      child: TextField(
        controller: _controller,
        autofocus: true,
        minLines: 6,
        maxLines: 14,
        keyboardType: TextInputType.multiline,
        decoration: const InputDecoration(
          border: OutlineInputBorder(),
          helperText: 'Keep one line per line on the page where you can.',
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: const Text('Save'),
      ),
    ],
  );
}
