import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/ui/encrypted_image.dart';
import '../../core/ui/formatting.dart';
import '../../data/document_store.dart';
import 'document_actions.dart';

/// The recycle bin: documents deleted in the last
/// [DocumentStore.trashRetention]. They stay encrypted, can be restored, and
/// are erased for good when they expire or the bin is emptied.
class TrashScreen extends ConsumerWidget {
  const TrashScreen({super.key});

  static int daysLeft(DateTime deletedAt, DateTime now) {
    final expires = deletedAt.add(DocumentStore.trashRetention);
    return (expires.difference(now).inHours / 24).ceil().clamp(0, 9999);
  }

  Future<void> _empty(
    BuildContext context,
    WidgetRef ref,
    List<DocumentSummary> docs,
  ) async {
    final ok = await confirm(
      context,
      title: 'Empty Recently deleted?',
      message:
          '${docs.length == 1 ? '1 document' : '${docs.length} documents'} '
          'will be permanently erased. This cannot be undone.',
      action: 'Erase',
    );
    if (ok) await ref.read(documentStoreProvider).emptyTrash();
  }

  Future<void> _deleteForever(
    BuildContext context,
    WidgetRef ref,
    DocumentSummary doc,
  ) async {
    final ok = await confirm(
      context,
      title: 'Erase "${doc.title}"?',
      message: 'It will be permanently erased. This cannot be undone.',
      action: 'Erase',
    );
    if (ok) await ref.read(documentStoreProvider).delete(doc.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trash = ref.watch(trashProvider);
    final docs = trash.value ?? const <DocumentSummary>[];
    final now = DateTime.now();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Recently deleted'),
        actions: [
          if (docs.isNotEmpty)
            TextButton(
              onPressed: () => _empty(context, ref, docs),
              child: const Text('Empty'),
            ),
        ],
      ),
      body: trash.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) =>
            const Center(child: Text('Deleted documents could not be loaded.')),
        data: (docs) => docs.isEmpty
            ? const _Empty()
            : ListView.separated(
                padding: const EdgeInsets.only(bottom: 24),
                itemCount: docs.length + 1,
                separatorBuilder: (_, i) =>
                    i == 0 ? const SizedBox.shrink() : const Divider(height: 1),
                itemBuilder: (context, i) {
                  if (i == 0) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Text(
                        'Documents are erased permanently '
                        '${DocumentStore.trashRetention.inDays} days after '
                        'deletion. They stay encrypted until then.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    );
                  }
                  final d = docs[i - 1];
                  final left = daysLeft(d.deletedAt ?? now, now);
                  return ListTile(
                    leading: SizedBox(
                      width: 44,
                      height: 56,
                      child: d.coverThumbnailId == null
                          ? const Icon(Icons.description_outlined)
                          : ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: EncryptedImage(
                                provider: thumbnailProvider(
                                  d.coverThumbnailId!,
                                ),
                              ),
                            ),
                    ),
                    title: Text(
                      d.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${pagesLabel(d.pageCount)} · '
                      '${left <= 1 ? 'erased within a day' : '$left days left'}',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Restore',
                          icon: const Icon(Icons.restore),
                          onPressed: () => ref
                              .read(documentStoreProvider)
                              .restoreFromTrash([d.id]),
                        ),
                        IconButton(
                          tooltip: 'Erase now',
                          icon: const Icon(Icons.delete_forever_outlined),
                          onPressed: () => _deleteForever(context, ref, d),
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.delete_outline,
              size: 56,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text('Nothing here', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              'Deleted documents stay here for '
              '${DocumentStore.trashRetention.inDays} days, so you can '
              'restore them.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
