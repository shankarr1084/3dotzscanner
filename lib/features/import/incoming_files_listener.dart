import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/files/file_picker.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/ui/formatting.dart';
import '../../data/document_store.dart';
import '../lock/app_lock.dart';
import 'import_actions.dart';

final incomingFilesProvider = Provider<IncomingFiles>((ref) => IncomingFiles());

/// Picks up PDFs/images shared from other apps and offers to import them,
/// but only once the app is unlocked. Files are taken from the platform
/// straight away (so they leave the iOS Inbox quickly) and held until then.
class IncomingFilesListener extends ConsumerStatefulWidget {
  const IncomingFilesListener({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<IncomingFilesListener> createState() =>
      _IncomingFilesListenerState();
}

class _IncomingFilesListenerState extends ConsumerState<IncomingFilesListener> {
  final _queue = <PickedFile>[];
  bool _busy = false;
  // Kept here: ref can't be used in dispose().
  late final IncomingFiles _incoming = ref.read(incomingFilesProvider);

  @override
  void initState() {
    super.initState();
    _incoming.onAvailable = () => unawaited(_take());
    unawaited(_take());
  }

  @override
  void dispose() {
    _incoming.onAvailable = null;
    unawaited(FilePicker.deleteQuietly(_queue.map((p) => p.file)));
    super.dispose();
  }

  Future<void> _take() async {
    try {
      final files = await _incoming.take();
      if (files.isEmpty || !mounted) return;
      _queue.addAll(files);
      await _process();
    } on Exception catch (e) {
      SafeLogger.event('incoming_take_failed', errorType: e);
    }
  }

  bool get _locked => ref.read(appLockProvider).state.locked;

  Future<void> _process() async {
    if (_busy || _queue.isEmpty || _locked || !mounted) return;
    _busy = true;
    final files = [..._queue];
    _queue.clear();
    try {
      final choice = await showModalBottomSheet<_Target>(
        context: context,
        showDragHandle: true,
        builder: (_) => _IncomingSheet(files: files),
      );
      if (!mounted) return;
      switch (choice) {
        case null:
          await FilePicker.deleteQuietly(files.map((f) => f.file));
        case _NewDocument():
          await importPicked(context, ref, files);
        case _AddTo(:final id):
          await importPicked(
            context,
            ref,
            files,
            intoDocumentId: id,
            openDocument: true,
          );
      }
    } finally {
      _busy = false;
      // More may have arrived meanwhile.
      if (mounted && _queue.isNotEmpty) unawaited(_process());
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appLockStateProvider, (_, next) {
      if (next.value?.locked == false) unawaited(_process());
    });
    return widget.child;
  }
}

sealed class _Target {
  const _Target();
}

class _NewDocument extends _Target {
  const _NewDocument();
}

class _AddTo extends _Target {
  const _AddTo(this.id);
  final String id;
}

class _IncomingSheet extends ConsumerWidget {
  const _IncomingSheet({required this.files});
  final List<PickedFile> files;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final names = [for (final f in files) f.name ?? 'File'];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              files.length == 1
                  ? 'Import file?'
                  : 'Import ${files.length} files?',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              names.take(3).join(', ') +
                  (names.length > 3 ? ' and ${names.length - 3} more' : ''),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'They will be stored encrypted on this device.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.note_add_outlined),
              title: const Text('New document'),
              onTap: () => Navigator.pop(context, const _NewDocument()),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.playlist_add),
              title: const Text('Add to a document…'),
              onTap: () async {
                final navigator = Navigator.of(context);
                final docs = await ref
                    .read(documentStoreProvider)
                    .watchAll()
                    .first;
                if (!context.mounted) return;
                final picked = await showDialog<DocumentSummary>(
                  context: context,
                  builder: (context) => SimpleDialog(
                    title: const Text('Add pages to'),
                    children: [
                      if (docs.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('There are no documents yet.'),
                        ),
                      for (final d in docs)
                        SimpleDialogOption(
                          onPressed: () => Navigator.pop(context, d),
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(d.title),
                            subtitle: Text(pagesLabel(d.pageCount)),
                          ),
                        ),
                    ],
                  ),
                );
                if (picked != null) navigator.pop(_AddTo(picked.id));
              },
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
