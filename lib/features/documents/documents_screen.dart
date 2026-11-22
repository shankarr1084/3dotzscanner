import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/ui/encrypted_image.dart';
import '../../core/ui/formatting.dart';
import '../../data/document_store.dart';
import '../scan/scan_actions.dart';

class DocumentsScreen extends ConsumerStatefulWidget {
  const DocumentsScreen({super.key});

  @override
  ConsumerState<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends ConsumerState<DocumentsScreen> {
  bool _searching = false;
  bool _busy = false;
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _scan(ScanSource source) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final pages = await runScan(context, ref, source);
      if (pages.isEmpty || !mounted) return;
      final id = await ref.read(documentStoreProvider).create(pages);
      if (mounted) await context.push('/doc/$id');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _closeSearch() {
    _searchController.clear();
    ref.read(documentSearchProvider.notifier).set('');
    setState(() => _searching = false);
  }

  @override
  Widget build(BuildContext context) {
    final docs = ref.watch(documentListProvider);
    final query = ref.watch(documentSearchProvider);
    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _searchController,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search titles and text',
                  border: InputBorder.none,
                ),
                onChanged: ref.read(documentSearchProvider.notifier).set,
              )
            : const Text('Documents'),
        actions: [
          if (_searching)
            IconButton(
              tooltip: 'Close search',
              icon: const Icon(Icons.close),
              onPressed: _closeSearch,
            )
          else ...[
            IconButton(
              tooltip: 'Search',
              icon: const Icon(Icons.search),
              onPressed: () => setState(() => _searching = true),
            ),
            IconButton(
              tooltip: 'Settings',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => context.push('/settings'),
            ),
          ],
        ],
      ),
      body: docs.when(
        data: (list) => list.isEmpty
            ? _EmptyState(searching: query.isNotEmpty)
            : _DocumentGrid(documents: list),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) =>
            const Center(child: Text('Documents could not be loaded.')),
      ),
      floatingActionButton: _ScanButtons(busy: _busy, onScan: _scan),
    );
  }
}

class _ScanButtons extends StatelessWidget {
  const _ScanButtons({required this.busy, required this.onScan});

  final bool busy;
  final void Function(ScanSource) onScan;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      FloatingActionButton.small(
        heroTag: 'import',
        tooltip: 'Import from photos',
        onPressed: busy ? null : () => onScan(ScanSource.gallery),
        child: const Icon(Icons.photo_library_outlined),
      ),
      const SizedBox(height: 12),
      FloatingActionButton.extended(
        heroTag: 'scan',
        onPressed: busy ? null : () => onScan(ScanSource.camera),
        icon: busy
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.document_scanner_outlined),
        label: const Text('Scan'),
      ),
    ],
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.searching});
  final bool searching;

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
              searching ? Icons.search_off : Icons.lock_outline,
              size: 56,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              searching ? 'No matching documents' : 'No documents yet',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              searching
                  ? 'Try different words. Text is searchable once a page has '
                        'been recognised.'
                  : 'Tap Scan to capture a document. Everything stays '
                        'encrypted on this device.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}

class _DocumentGrid extends StatelessWidget {
  const _DocumentGrid({required this.documents});
  final List<DocumentSummary> documents;

  @override
  Widget build(BuildContext context) => GridView.builder(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 160),
    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 220,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 0.7,
    ),
    itemCount: documents.length,
    itemBuilder: (context, i) => _DocumentCard(doc: documents[i]),
  );
}

class _DocumentCard extends StatelessWidget {
  const _DocumentCard({required this.doc});
  final DocumentSummary doc;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cover = doc.coverThumbnailId;
    return Card.filled(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push('/doc/${doc.id}'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: cover == null
                  ? const Icon(Icons.description_outlined, size: 48)
                  : EncryptedImage(provider: thumbnailProvider(cover)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    doc.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(
                    '${formatDate(doc.updatedAt)} · ${pagesLabel(doc.pageCount)}',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (doc.matchSnippet case final snippet?)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        snippet.replaceAll(RegExp(r'\s+'), ' '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
