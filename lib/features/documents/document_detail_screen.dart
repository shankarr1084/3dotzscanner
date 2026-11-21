import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/ui/encrypted_image.dart';
import '../../core/ui/formatting.dart';
import '../../data/document_store.dart';
import '../scan/scan_actions.dart';
import 'document_actions.dart';

enum _Menu { rename, tags, addFromPhotos, delete }

class DocumentDetailScreen extends ConsumerStatefulWidget {
  const DocumentDetailScreen({super.key, required this.documentId});

  final String documentId;

  @override
  ConsumerState<DocumentDetailScreen> createState() =>
      _DocumentDetailScreenState();
}

class _DocumentDetailScreenState extends ConsumerState<DocumentDetailScreen> {
  bool _busy = false;

  DocumentStore get _store => ref.read(documentStoreProvider);

  Future<void> _addPages(ScanSource source) async {
    setState(() => _busy = true);
    try {
      final pages = await runScan(context, ref, source);
      if (pages.isNotEmpty) await _store.addPages(widget.documentId, pages);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onMenu(_Menu item, DocumentDetail doc) async {
    switch (item) {
      case _Menu.rename:
        final title = await promptText(
          context,
          title: 'Rename',
          initial: doc.title,
        );
        if (title != null) await _store.rename(doc.id, title);
      case _Menu.tags:
        final tags = await promptText(
          context,
          title: 'Tags',
          initial: doc.tags.join(', '),
          hint: 'e.g. tax, id, receipt',
          maxLength: 300,
        );
        if (tags != null) await _store.setTags(doc.id, tags.split(','));
      case _Menu.addFromPhotos:
        await _addPages(ScanSource.gallery);
      case _Menu.delete:
        final ok = await confirm(
          context,
          title: 'Delete document?',
          message:
              '"${doc.title}" and its ${pagesLabel(doc.pages.length)} will be '
              'permanently deleted.',
          action: 'Delete',
        );
        if (!ok) return;
        await _store.delete(doc.id);
        if (mounted) context.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(documentProvider(widget.documentId));
    return async.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (_, _) => Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('This document could not be opened.')),
      ),
      data: (doc) {
        if (doc == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('This document no longer exists.')),
          );
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(doc.title),
            actions: [
              PopupMenuButton<_Menu>(
                onSelected: (m) => _onMenu(m, doc),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: _Menu.rename, child: Text('Rename')),
                  PopupMenuItem(value: _Menu.tags, child: Text('Edit tags')),
                  PopupMenuItem(
                    value: _Menu.addFromPhotos,
                    child: Text('Add pages from photos'),
                  ),
                  PopupMenuItem(value: _Menu.delete, child: Text('Delete')),
                ],
              ),
            ],
          ),
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: _Header(doc: doc)),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 180,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 0.72,
                  ),
                  itemCount: doc.pages.length,
                  itemBuilder: (context, i) => _PageTile(doc: doc, index: i),
                ),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _busy ? null : () => _addPages(ScanSource.camera),
            icon: const Icon(Icons.add_a_photo_outlined),
            label: const Text('Add pages'),
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.doc});
  final DocumentDetail doc;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Created ${formatDate(doc.createdAt)} · ${pagesLabel(doc.pages.length)}',
            style: theme.textTheme.bodyMedium,
          ),
          if (doc.tags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [for (final t in doc.tags) Chip(label: Text(t))],
            ),
          ],
        ],
      ),
    );
  }
}

class _PageTile extends ConsumerWidget {
  const _PageTile({required this.doc, required this.index});
  final DocumentDetail doc;
  final int index;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = doc.pages[index];
    final thumb = page.thumbnailId;
    return Card.outlined(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/doc/${doc.id}/page/$index'),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (thumb == null)
              const Icon(Icons.image_not_supported_outlined)
            else
              EncryptedImage(
                provider: thumbnailProvider(thumb),
                semanticLabel: 'Page ${index + 1}',
              ),
            Positioned(
              left: 6,
              bottom: 6,
              child: Badge(
                label: Text('${index + 1}'),
                backgroundColor: Theme.of(context).colorScheme.secondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
