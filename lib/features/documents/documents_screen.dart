import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/ui/encrypted_image.dart';
import '../../core/ui/formatting.dart';
import '../../data/document_store.dart';
import '../import/import_actions.dart';
import '../import/incoming_files_listener.dart';
import '../qr/qr_actions.dart';
import '../scan/scan_actions.dart';
import 'document_actions.dart';

enum _HomeMenu { trash, settings }

class DocumentsScreen extends ConsumerStatefulWidget {
  const DocumentsScreen({super.key});

  @override
  ConsumerState<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends ConsumerState<DocumentsScreen> {
  bool _searching = false;
  bool _busy = false;
  final _searchController = TextEditingController();

  /// Selected document ids; non-empty means selection mode.
  final Set<String> _selected = {};

  void _toggle(String id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  Future<void> _deleteSelected(List<DocumentSummary> list) async {
    final ids = [..._selected];
    setState(_selected.clear);
    final title = ids.length == 1
        ? list.where((d) => d.id == ids.single).firstOrNull?.title
        : null;
    await moveToTrashWithUndo(
      context,
      ref,
      ids,
      label: title != null
          ? '"$title"'
          : ids.length == 1
          ? '1 document'
          : '${ids.length} documents',
    );
  }

  /// Merges the selected documents, in list order, into the first one.
  Future<void> _mergeSelected(List<DocumentSummary> list) async {
    final ordered = [
      for (final d in list)
        if (_selected.contains(d.id)) d,
    ];
    if (ordered.length < 2) return;
    final target = ordered.first;
    final ok = await confirm(
      context,
      title: 'Merge ${ordered.length} documents?',
      message:
          'All pages will be combined into "${target.title}", in the order '
          'shown. The other documents will be removed.',
      action: 'Merge',
      destructive: false,
    );
    if (!ok || !mounted) return;
    final store = ref.read(documentStoreProvider);
    for (final d in ordered.skip(1)) {
      await store.merge(targetId: target.id, sourceId: d.id);
    }
    if (!mounted) return;
    setState(_selected.clear);
    await context.push('/doc/${target.id}');
  }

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

  Future<void> _importFiles() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await importFromFiles(context, ref);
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
    final tag = ref.watch(documentTagFilterProvider);
    final tags = ref.watch(allTagsProvider).value ?? const <String>[];
    final list = docs.value ?? const <DocumentSummary>[];
    _selected.retainAll(list.map((d) => d.id));
    final selecting = _selected.isNotEmpty;
    return IncomingFilesListener(
      child: PopScope(
        canPop: !selecting,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(_selected.clear);
        },
        child: Scaffold(
          appBar: selecting ? _selectionBar(list) : _normalBar(),
          body: Column(
            children: [
              if (!selecting && (tags.isNotEmpty || tag != null))
                _TagFilterBar(tags: tags, selected: tag),
              Expanded(
                child: docs.when(
                  data: (list) => list.isEmpty
                      ? _EmptyState(searching: query.isNotEmpty, tag: tag)
                      : _DocumentGrid(
                          documents: list,
                          selected: _selected,
                          onTap: (d) => selecting
                              ? _toggle(d.id)
                              : context.push('/doc/${d.id}'),
                          onLongPress: (d) => _toggle(d.id),
                        ),
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (_, _) => const Center(
                    child: Text('Documents could not be loaded.'),
                  ),
                ),
              ),
            ],
          ),
          floatingActionButton: selecting
              ? null
              : _ScanButtons(
                  busy: _busy,
                  onScan: _scan,
                  onImportFiles: _importFiles,
                ),
        ),
      ),
    );
  }

  PreferredSizeWidget _normalBar() => AppBar(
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
          tooltip: 'Scan QR code',
          icon: const Icon(Icons.qr_code_scanner),
          onPressed: () => scanQrCode(context, ref),
        ),
        PopupMenuButton<DocumentSort>(
          tooltip: 'Sort',
          icon: const Icon(Icons.sort),
          initialValue: ref.watch(documentSortProvider),
          onSelected: ref.read(documentSortProvider.notifier).set,
          itemBuilder: (_) => [
            for (final s in DocumentSort.values)
              CheckedPopupMenuItem(
                value: s,
                checked: s == ref.read(documentSortProvider),
                child: Text(s.label),
              ),
          ],
        ),
        PopupMenuButton<_HomeMenu>(
          tooltip: 'More',
          onSelected: (m) => switch (m) {
            _HomeMenu.trash => context.push('/trash'),
            _HomeMenu.settings => context.push('/settings'),
          },
          itemBuilder: (_) => const [
            PopupMenuItem(
              value: _HomeMenu.trash,
              child: ListTile(
                leading: Icon(Icons.delete_outline),
                title: Text('Recently deleted'),
              ),
            ),
            PopupMenuItem(
              value: _HomeMenu.settings,
              child: ListTile(
                leading: Icon(Icons.settings_outlined),
                title: Text('Settings'),
              ),
            ),
          ],
        ),
      ],
    ],
  );

  PreferredSizeWidget _selectionBar(List<DocumentSummary> list) => AppBar(
    leading: IconButton(
      tooltip: 'Cancel selection',
      icon: const Icon(Icons.close),
      onPressed: () => setState(_selected.clear),
    ),
    title: Text('${_selected.length} selected'),
    actions: [
      IconButton(
        tooltip: 'Select all',
        icon: const Icon(Icons.select_all),
        onPressed: () =>
            setState(() => _selected.addAll(list.map((d) => d.id))),
      ),
      if (_selected.length > 1)
        IconButton(
          tooltip: 'Merge into one document',
          icon: const Icon(Icons.merge_type),
          onPressed: () => _mergeSelected(list),
        ),
      IconButton(
        tooltip: 'Delete',
        icon: const Icon(Icons.delete_outline),
        onPressed: () => _deleteSelected(list),
      ),
    ],
  );
}

class _TagFilterBar extends ConsumerWidget {
  const _TagFilterBar({required this.tags, required this.selected});
  final List<String> tags;
  final String? selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.read(documentTagFilterProvider.notifier);
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          FilterChip(
            label: const Text('All'),
            selected: selected == null,
            onSelected: (_) => filter.set(null),
          ),
          for (final t in {...tags, ?selected})
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: FilterChip(
                avatar: const Icon(Icons.label_outline, size: 18),
                label: Text(t),
                selected: selected == t,
                onSelected: (on) => filter.set(on ? t : null),
              ),
            ),
        ],
      ),
    );
  }
}

class _ScanButtons extends StatelessWidget {
  const _ScanButtons({
    required this.busy,
    required this.onScan,
    required this.onImportFiles,
  });

  final bool busy;
  final void Function(ScanSource) onScan;
  final VoidCallback onImportFiles;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      FloatingActionButton.small(
        heroTag: 'importFiles',
        tooltip: 'Import PDF or image files',
        onPressed: busy ? null : onImportFiles,
        child: const Icon(Icons.upload_file_outlined),
      ),
      const SizedBox(height: 12),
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
  const _EmptyState({required this.searching, this.tag});
  final bool searching;
  final String? tag;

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
              searching || tag != null ? Icons.search_off : Icons.lock_outline,
              size: 56,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              searching
                  ? 'No matching documents'
                  : tag != null
                  ? 'No documents tagged "$tag"'
                  : 'No documents yet',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              searching
                  ? 'Try different words. Text is searchable once a page has '
                        'been recognised.'
                  : tag != null
                  ? 'Choose All to see every document.'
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
  const _DocumentGrid({
    required this.documents,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });
  final List<DocumentSummary> documents;
  final Set<String> selected;
  final ValueChanged<DocumentSummary> onTap, onLongPress;

  @override
  Widget build(BuildContext context) => GridView.builder(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 220),
    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 220,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 0.7,
    ),
    itemCount: documents.length,
    itemBuilder: (context, i) => _DocumentCard(
      doc: documents[i],
      selected: selected.contains(documents[i].id),
      selecting: selected.isNotEmpty,
      onTap: () => onTap(documents[i]),
      onLongPress: () => onLongPress(documents[i]),
    ),
  );
}

class _DocumentCard extends StatelessWidget {
  const _DocumentCard({
    required this.doc,
    required this.selected,
    required this.selecting,
    required this.onTap,
    required this.onLongPress,
  });
  final DocumentSummary doc;
  final bool selected, selecting;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cover = doc.coverThumbnailId;
    final colors = theme.colorScheme;
    return Card.filled(
      clipBehavior: Clip.antiAlias,
      shape: selected
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colors.primary, width: 3),
            )
          : null,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (cover == null)
                    const Icon(Icons.description_outlined, size: 48)
                  else
                    EncryptedImage(provider: thumbnailProvider(cover)),
                  if (selecting)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Icon(
                        selected
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                        color: selected
                            ? colors.primary
                            : colors.onSurfaceVariant,
                        semanticLabel: selected ? 'Selected' : 'Not selected',
                      ),
                    ),
                ],
              ),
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
