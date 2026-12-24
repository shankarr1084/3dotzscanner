import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/security/sensitive_clipboard.dart';
import '../../core/ui/formatting.dart';
import '../../core/ui/share_origin.dart';
import '../../data/document_store.dart';
import '../editor/page_editor_screen.dart';
import '../lock/app_lock.dart';

/// Opens a saved page in the editor (crop, rotate, filter, redact) and
/// replaces it with the result. Returns true if the page was replaced.
Future<bool> editSavedPage(
  BuildContext context,
  WidgetRef ref, {
  required DocumentDetail doc,
  required PageInfo page,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final router = GoRouter.of(context);
  if (page.annotations.isNotEmpty) {
    final ok = await confirm(
      context,
      title: 'Remove annotations?',
      message:
          'Editing the page image removes its annotations and signatures, '
          'because they would no longer line up. You can add them again '
          'afterwards.',
      action: 'Edit page',
    );
    if (!ok) return false;
  }
  final store = ref.read(documentStoreProvider);
  final repo = ref.read(documentRepositoryProvider);
  Uint8List? original;
  Uint8List? edited;
  String? newId;
  try {
    original = await store.readPage(page.id);
    edited = await router.push<Uint8List>(
      '/edit',
      extra: EditorArgs(
        image: original,
        pageNumber: page.position + 1,
        pageCount: 1,
        replacing: true,
      ),
    );
    if (edited == null) return false;
    newId = await repo.save(edited);
    await store.replacePage(doc.id, page.id, newId);
    return true;
  } on Exception catch (e) {
    SafeLogger.event('page_replace_failed', errorType: e);
    if (newId != null) await repo.delete(newId);
    messenger.showSnackBar(
      const SnackBar(content: Text('The page could not be saved.')),
    );
    return false;
  } finally {
    original?.fillRange(0, original.length, 0);
    edited?.fillRange(0, edited.length, 0);
  }
}

/// Shares every page of [doc] as separate JPEG images.
Future<void> sharePagesAsImages(
  BuildContext context,
  WidgetRef ref,
  DocumentDetail doc,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final origin = shareOriginOf(context);
  final multi = doc.pages.length > 1;
  try {
    await ref
        .read(appLockProvider)
        .whileSuspended(
          () => ref
              .read(shareServiceProvider)
              .shareMany(
                [
                  for (final p in doc.pages)
                    (
                      id: p.id,
                      fileName: multi
                          ? '${doc.title} - page ${p.position + 1}.jpg'
                          : '${doc.title}.jpg',
                    ),
                ],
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

/// Shares all pages stacked into one tall JPEG (for chat apps and
/// websites that take a single image).
Future<void> shareLongImage(
  BuildContext context,
  WidgetRef ref,
  DocumentDetail doc,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final origin = shareOriginOf(context);
  final store = ref.read(documentStoreProvider);
  messenger.showSnackBar(
    const SnackBar(
      content: Text('Making the long image…'),
      duration: Duration(seconds: 2),
    ),
  );
  final pages = <Uint8List>[];
  Uint8List? jpeg;
  try {
    for (final p in doc.pages) {
      pages.add(await store.readPage(p.id));
    }
    jpeg = await ref.read(imageOpsProvider).longImage(pages);
    final bytes = jpeg;
    await ref
        .read(appLockProvider)
        .whileSuspended(
          () => ref
              .read(shareServiceProvider)
              .shareBytes(
                bytes,
                fileName: '${doc.title}.jpg',
                mimeType: 'image/jpeg',
                origin: origin,
              ),
        );
  } on Exception catch (e) {
    SafeLogger.event('long_image_failed', errorType: e);
    messenger.showSnackBar(
      const SnackBar(content: Text('Could not make the long image.')),
    );
  } finally {
    for (final p in pages) {
      p.fillRange(0, p.length, 0);
    }
    jpeg?.fillRange(0, jpeg.length, 0);
  }
}

/// Shares the recognised text of the whole document as a .txt file.
Future<void> shareDocumentText(
  BuildContext context,
  WidgetRef ref,
  DocumentDetail doc,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final origin = shareOriginOf(context);
  try {
    final text = await ref.read(documentStoreProvider).readDocumentText(doc.id);
    final bytes = Uint8List.fromList(utf8.encode(text));
    await ref
        .read(appLockProvider)
        .whileSuspended(
          () => ref
              .read(shareServiceProvider)
              .shareBytes(
                bytes,
                fileName: '${doc.title}.txt',
                mimeType: 'text/plain',
                origin: origin,
              ),
        );
    bytes.fillRange(0, bytes.length, 0);
  } on Exception catch (e) {
    SafeLogger.event('share_failed', errorType: e);
    messenger.showSnackBar(
      const SnackBar(content: Text('Sharing failed. Please try again.')),
    );
  }
}

/// Copies the recognised text of the whole document (auto-cleared).
Future<void> copyDocumentText(
  BuildContext context,
  WidgetRef ref,
  DocumentDetail doc,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final store = ref.read(documentStoreProvider);
  // Don't put only "(no recognised text)" placeholders on the clipboard:
  // say why there is nothing to copy instead.
  var anyText = false;
  for (final p in doc.pages) {
    if ((await store.readPageText(p.id))?.trim().isNotEmpty ?? false) {
      anyText = true;
      break;
    }
  }
  if (!anyText) {
    final pending = doc.pages.any((p) => p.ocrStatus == OcrStatus.pending);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          pending
              ? 'Text is still being recognised. Try again in a moment.'
              : 'No text was recognised in this document.',
        ),
      ),
    );
    return;
  }
  final text = await store.readDocumentText(doc.id);
  await const SensitiveClipboard().copy(text);
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        'Text of ${pagesLabel(doc.pages.length)} copied. The clipboard '
        'clears in ${SensitiveClipboard.clearAfter.inSeconds} seconds.',
      ),
    ),
  );
}

/// Moves documents to the recycle bin with an Undo snackbar.
Future<void> moveToTrashWithUndo(
  BuildContext context,
  WidgetRef ref,
  List<String> ids, {
  required String label,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final store = ref.read(documentStoreProvider);
  await store.moveToTrash(ids);
  // Replace the previous delete's message rather than queueing behind it,
  // so the latest deletion is the one shown (and can be undone).
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text('$label moved to Recently deleted'),
        // A SnackBar with an action stays until dismissed by default; this
        // one should go away by itself like the others.
        persist: false,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => store.restoreFromTrash(ids),
        ),
      ),
    );
}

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
