import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/files/file_picker.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/security/key_store.dart';
import '../lock/app_lock.dart';
import 'import_service.dart';

const importMimeTypes = ['application/pdf', 'image/*'];

/// Pick PDFs/images -> render and encrypt their pages -> new document (or
/// pages appended to [intoDocumentId]). Opens the new document. The picked
/// copies are always deleted.
Future<void> importFromFiles(
  BuildContext context,
  WidgetRef ref, {
  String? intoDocumentId,
}) async {
  final picked = await ref
      .read(appLockProvider)
      .whileSuspended(
        () => const FilePicker().pickFiles(mimeTypes: importMimeTypes),
      );
  if (picked == null) return;
  if (!context.mounted) {
    await FilePicker.deleteQuietly(picked.map((p) => p.file));
    return;
  }
  await importPicked(context, ref, picked, intoDocumentId: intoDocumentId);
}

/// Imports files the user picked or another app shared, then deletes them.
/// With [intoDocumentId], pages are appended there, and that document is
/// opened only if [openDocument] (the caller isn't already showing it).
Future<void> importPicked(
  BuildContext context,
  WidgetRef ref,
  List<PickedFile> picked, {
  String? intoDocumentId,
  bool openDocument = false,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final router = GoRouter.of(context);
  try {
    final sources = [
      for (final p in picked) ImportSource(p.file, name: p.name),
    ];
    final service = ref.read(importServiceProvider);
    final outcome = await showDialog<_Outcome>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _ImportProgressDialog(
        run: (onProgress, isCancelled) => service.importPages(
          sources,
          askPassword: (name, {required retry}) =>
              _askPassword(dialogContext, name, retry: retry),
          onProgress: onProgress,
          isCancelled: isCancelled,
        ),
      ),
    );
    if (outcome?.error case final error?) throw error;
    final pages = outcome?.pages;
    if (pages == null || pages.isEmpty) return;
    final store = ref.read(documentStoreProvider);
    if (intoDocumentId != null) {
      await store.addPages(intoDocumentId, pages);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            pages.length == 1 ? '1 page added' : '${pages.length} pages added',
          ),
        ),
      );
      if (openDocument) unawaited(router.push('/doc/$intoDocumentId'));
    } else {
      final id = await store.create(pages, title: sources.first.title);
      unawaited(router.push('/doc/$id'));
    }
  } on ImportException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(_message(e))));
  } on KeyUnavailableException {
    messenger.showSnackBar(
      const SnackBar(content: Text('Encryption key unavailable. Try again.')),
    );
  } on Exception catch (e) {
    SafeLogger.event('import_failed', errorType: e);
    messenger.showSnackBar(
      const SnackBar(content: Text('Import failed. Please try again.')),
    );
  } finally {
    await FilePicker.deleteQuietly(picked.map((p) => p.file));
  }
}

String _message(ImportException e) => switch (e.failure) {
  ImportFailure.passwordUnsupported =>
    '"${e.fileName}" is password-protected. This Android version can only '
        'import it once the password is removed.',
  ImportFailure.unreadable =>
    '"${e.fileName}" could not be read. Import PDFs or images (JPEG, PNG, '
        'HEIC…).',
  ImportFailure.tooManyPages =>
    'Too many pages. Import at most ${ImportService.maxPages} pages at a '
        'time.',
};

Future<String?> _askPassword(
  BuildContext context,
  String fileName, {
  required bool retry,
}) => showDialog<String>(
  context: context,
  builder: (_) => _PdfPasswordDialog(fileName: fileName, retry: retry),
);

class _PdfPasswordDialog extends StatefulWidget {
  const _PdfPasswordDialog({required this.fileName, required this.retry});
  final String fileName;
  final bool retry;

  @override
  State<_PdfPasswordDialog> createState() => _PdfPasswordDialogState();
}

class _PdfPasswordDialogState extends State<_PdfPasswordDialog> {
  final _controller = TextEditingController();
  bool _show = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Password needed'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('"${widget.fileName}" is password-protected.'),
        const SizedBox(height: 12),
        TextField(
          controller: _controller,
          autofocus: true,
          obscureText: !_show,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'PDF password',
            errorText: widget.retry ? 'Wrong password. Try again.' : null,
            suffixIcon: IconButton(
              tooltip: _show ? 'Hide password' : 'Show password',
              icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
              onPressed: () => setState(() => _show = !_show),
            ),
          ),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        const SizedBox(height: 8),
        Text(
          'The imported pages are stored encrypted on this device without '
          'the PDF password.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: const Text('Open'),
      ),
    ],
  );
}

typedef _ImportRun =
    Future<List<String>> Function(
      void Function(String status) onProgress,
      bool Function() isCancelled,
    );

/// Page ids, or the error that stopped the import. Both null: cancelled.
typedef _Outcome = ({List<String>? pages, Exception? error});

/// Runs the import and pops with its [_Outcome].
class _ImportProgressDialog extends StatefulWidget {
  const _ImportProgressDialog({required this.run});
  final _ImportRun run;

  @override
  State<_ImportProgressDialog> createState() => _ImportProgressDialogState();
}

class _ImportProgressDialogState extends State<_ImportProgressDialog> {
  String _status = 'Opening…';
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    unawaited(_go());
  }

  Future<void> _go() async {
    final navigator = Navigator.of(context);
    try {
      final pages = await widget.run(
        (s) => mounted ? setState(() => _status = s) : null,
        () => _cancelled,
      );
      navigator.pop((pages: pages, error: null));
    } on ImportCancelled {
      navigator.pop((pages: null, error: null));
    } on Exception catch (e) {
      navigator.pop((pages: null, error: e));
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: AlertDialog(
      title: const Text('Importing'),
      content: Row(
        children: [
          const SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
          const SizedBox(width: 16),
          Expanded(child: Text(_cancelled ? 'Cancelling…' : _status)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _cancelled
              ? null
              : () => setState(() => _cancelled = true),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
}
