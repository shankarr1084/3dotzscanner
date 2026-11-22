import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/ui/share_origin.dart';
import '../../data/document_store.dart';
import '../lock/app_lock.dart';

/// Decrypts one page to a temporary file and opens the share sheet. The
/// plaintext copy is deleted afterwards (see ShareService).
Future<void> sharePage(
  BuildContext context,
  WidgetRef ref, {
  required DocumentDetail doc,
  required PageInfo page,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final origin = shareOriginOf(context);
  final name = doc.pages.length > 1
      ? '${doc.title} - page ${page.position + 1}.jpg'
      : '${doc.title}.jpg';
  try {
    await ref
        .read(appLockProvider)
        .whileSuspended(
          () => ref
              .read(shareServiceProvider)
              .share(
                page.id,
                fileName: name,
                mimeType: 'image/jpeg',
                origin: origin,
              ),
        );
  } on Exception catch (e) {
    SafeLogger.event('share_failed', errorType: e);
    messenger.showSnackBar(
      const SnackBar(content: Text('Sharing failed. Please try again.')),
    );
  }
}

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  bool destructive = true,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                    foregroundColor: Theme.of(context).colorScheme.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<String?> promptText(
  BuildContext context, {
  required String title,
  required String initial,
  String? hint,
  int maxLength = DocumentStore.maxTitleLength,
}) => showDialog<String>(
  context: context,
  builder: (context) => _TextPrompt(
    title: title,
    initial: initial,
    hint: hint,
    maxLength: maxLength,
  ),
);

class _TextPrompt extends StatefulWidget {
  const _TextPrompt({
    required this.title,
    required this.initial,
    required this.hint,
    required this.maxLength,
  });

  final String title;
  final String initial;
  final String? hint;
  final int maxLength;

  @override
  State<_TextPrompt> createState() => _TextPromptState();
}

class _TextPromptState extends State<_TextPrompt> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: widget.maxLength,
      decoration: InputDecoration(hintText: widget.hint),
      onSubmitted: (v) => Navigator.pop(context, v),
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
