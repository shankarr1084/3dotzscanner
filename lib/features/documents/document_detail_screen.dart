import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/ui/encrypted_image.dart';
import '../../core/ui/formatting.dart';
import '../../data/document_store.dart';
import '../import/import_actions.dart';
import '../pdf/pdf_export_sheet.dart';
import '../scan/scan_actions.dart';
import 'compress_sheet.dart';
import 'document_actions.dart';

enum _ShareAs { pdf, images, longImage, text, print }

enum _Menu {
  rename,
  tags,
  reorder,
  merge,
  addFromPhotos,
  addFromFiles,
  duplicate,
  compress,
  copyText,
  delete,
}

class DocumentDetailScreen extends ConsumerStatefulWidget {
  const DocumentDetailScreen({super.key, required this.documentId});

  final String documentId;

  @override
  ConsumerState<DocumentDetailScreen> createState() =>
      _DocumentDetailScreenState();
}

class _DocumentDetailScreenState extends ConsumerState<DocumentDetailScreen> {
  bool _busy = false;

  /// Selected page ids; non-empty means selection mode.
  final Set<String> _selected = {};

  DocumentStore get _store => ref.read(documentStoreProvider);

  void _toggle(String pageId) => setState(() {
    if (!_selected.remove(pageId)) _selected.add(pageId);
  });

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
      case _Menu.reorder:
        await context.push('/doc/${doc.id}/reorder');
      case _Menu.merge:
        await _merge(doc);
      case _Menu.addFromPhotos:
        await _addPages(ScanSource.gallery);
      case _Menu.addFromFiles:
        setState(() => _busy = true);
        try {
          await importFromFiles(context, ref, intoDocumentId: doc.id);
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      case _Menu.duplicate:
        setState(() => _busy = true);
        try {
          final copy = await _store.duplicate(doc.id);
          if (mounted) await context.push('/doc/$copy');
        } on Exception {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Could not copy the document.')),
            );
          }
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      case _Menu.compress:
        await showCompressSheet(context, doc);
      case _Menu.copyText:
        await copyDocumentText(context, ref, doc);
      case _Menu.delete:
        await _trash(doc);
    }
  }

  Future<void> _trash(DocumentDetail doc) async {
    await moveToTrashWithUndo(context, ref, [doc.id], label: '"${doc.title}"');
    if (mounted) context.pop();
  }

  Future<void> _showShareOptions(DocumentDetail doc) async {
    final choice = await showModalBottomSheet<_ShareAs>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: const Text('PDF'),
              subtitle: const Text(
                'Page size, quality, watermark, password, ID card layout',
              ),
              onTap: () => Navigator.pop(context, _ShareAs.pdf),
            ),
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: Text(
                doc.pages.length == 1 ? 'Image (JPG)' : 'Images (JPG)',
              ),
              subtitle: Text(
                doc.pages.length == 1
                    ? 'The page as a picture'
                    : 'Every page as a separate picture',
              ),
              onTap: () => Navigator.pop(context, _ShareAs.images),
            ),
            if (doc.pages.length > 1)
              ListTile(
                leading: const Icon(Icons.view_day_outlined),
                title: const Text('Long image (JPG)'),
                subtitle: const Text('All pages in one tall picture'),
                onTap: () => Navigator.pop(context, _ShareAs.longImage),
              ),
            ListTile(
              leading: const Icon(Icons.text_snippet_outlined),
              title: const Text('Text (TXT)'),
              subtitle: const Text('Recognised text of all pages'),
              onTap: () => Navigator.pop(context, _ShareAs.text),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.print_outlined),
              title: const Text('Print'),
              subtitle: const Text('AirPrint, Mopria or any installed printer'),
              onTap: () => Navigator.pop(context, _ShareAs.print),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case _ShareAs.pdf:
        await showPdfExportSheet(context, doc);
      case _ShareAs.print:
        await showPdfExportSheet(context, doc, print: true);
      case _ShareAs.images:
        await sharePagesAsImages(
          _shareAnchor.currentContext ?? context,
          ref,
          doc,
        );
      case _ShareAs.longImage:
        await shareLongImage(_shareAnchor.currentContext ?? context, ref, doc);
      case _ShareAs.text:
        await shareDocumentText(
          _shareAnchor.currentContext ?? context,
          ref,
          doc,
        );
    }
  }

  final _shareAnchor = GlobalKey();

  Future<void> _merge(DocumentDetail doc) async {
    final others = [
      for (final d in await _store.watchAll().first)
        if (d.id != doc.id) d,
    ];
    if (!mounted) return;
    if (others.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('There are no other documents.')),
      );
      return;
    }
    final source = await showDialog<DocumentSummary>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Add pages from'),
        children: [
          for (final d in others)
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
    if (source == null || !mounted) return;
    final ok = await confirm(
      context,
      title: 'Merge documents?',
      message:
          'The ${pagesLabel(source.pageCount)} of "${source.title}" will be '
          'added to the end of "${doc.title}", and "${source.title}" will be '
          'removed.',
      action: 'Merge',
      destructive: false,
    );
    if (ok) await _store.merge(targetId: doc.id, sourceId: source.id);
  }

  Future<void> _extractSelected(DocumentDetail doc) async {
    final ids = [
      for (final p in doc.pages)
        if (_selected.contains(p.id)) p.id,
    ];
    final title = await promptText(
      context,
      title: 'New document from ${pagesLabel(ids.length)}',
      initial: '${doc.title} (part)',
    );
    if (title == null) return;
    final newId = await _store.extractPages(doc.id, ids, title: title);
    if (!mounted) return;
    setState(_selected.clear);
    final router = GoRouter.of(context);
    if (ids.length == doc.pages.length) {
      // Everything moved; the original document is gone.
      unawaited(router.pushReplacement('/doc/$newId'));
    } else {
      await router.push('/doc/$newId');
    }
  }

  Future<void> _deleteSelected(DocumentDetail doc) async {
    final ids = [
      for (final p in doc.pages)
        if (_selected.contains(p.id)) p.id,
    ];
    final all = ids.length == doc.pages.length;
    final ok = await confirm(
      context,
      title: 'Delete ${pagesLabel(ids.length)}?',
      message: all
          ? 'These are all the pages, so the whole document will be moved '
                'to Recently deleted.'
          : 'The selected pages will be permanently deleted.',
      action: 'Delete',
    );
    if (!ok) return;
    if (all) {
      await _trash(doc);
      return;
    }
    for (final id in ids) {
      await _store.deletePage(doc.id, id);
    }
    if (mounted) setState(_selected.clear);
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
        // Drop selections of pages that no longer exist.
        _selected.retainAll(doc.pages.map((p) => p.id));
        final selecting = _selected.isNotEmpty;
        return PopScope(
          canPop: !selecting,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) setState(_selected.clear);
          },
          child: Scaffold(
            appBar: selecting ? _selectionBar(doc) : _normalBar(doc),
            body: CustomScrollView(
              slivers: [
                if (!selecting) SliverToBoxAdapter(child: _Header(doc: doc)),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
                  sliver: SliverGrid.builder(
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 180,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.72,
                        ),
                    itemCount: doc.pages.length,
                    itemBuilder: (context, i) {
                      final page = doc.pages[i];
                      return _PageTile(
                        doc: doc,
                        index: i,
                        selected: _selected.contains(page.id),
                        selecting: selecting,
                        onTap: selecting
                            ? () => _toggle(page.id)
                            : () => context.push('/doc/${doc.id}/page/$i'),
                        onLongPress: () => _toggle(page.id),
                      );
                    },
                  ),
                ),
              ],
            ),
            floatingActionButton: selecting
                ? null
                : FloatingActionButton.extended(
                    onPressed: _busy
                        ? null
                        : () => _addPages(ScanSource.camera),
                    icon: const Icon(Icons.add_a_photo_outlined),
                    label: const Text('Add pages'),
                  ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _normalBar(DocumentDetail doc) => AppBar(
    title: Text(doc.title),
    actions: [
      IconButton(
        key: _shareAnchor,
        tooltip: 'Share',
        icon: const Icon(Icons.ios_share),
        onPressed: _busy ? null : () => _showShareOptions(doc),
      ),
      PopupMenuButton<_Menu>(
        onSelected: (m) => _onMenu(m, doc),
        itemBuilder: (_) => [
          const PopupMenuItem(value: _Menu.rename, child: Text('Rename')),
          const PopupMenuItem(value: _Menu.tags, child: Text('Edit tags')),
          if (doc.pages.length > 1)
            const PopupMenuItem(
              value: _Menu.reorder,
              child: Text('Reorder pages'),
            ),
          const PopupMenuItem(
            value: _Menu.merge,
            child: Text('Merge another document'),
          ),
          const PopupMenuItem(
            value: _Menu.addFromPhotos,
            child: Text('Add pages from photos'),
          ),
          const PopupMenuItem(
            value: _Menu.addFromFiles,
            child: Text('Add pages from files (PDF, images)'),
          ),
          const PopupMenuItem(value: _Menu.duplicate, child: Text('Duplicate')),
          const PopupMenuItem(value: _Menu.compress, child: Text('Compress')),
          const PopupMenuItem(
            value: _Menu.copyText,
            child: Text('Copy all text'),
          ),
          const PopupMenuItem(value: _Menu.delete, child: Text('Delete')),
        ],
      ),
    ],
  );

  PreferredSizeWidget _selectionBar(DocumentDetail doc) => AppBar(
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
            setState(() => _selected.addAll(doc.pages.map((p) => p.id))),
      ),
      IconButton(
        tooltip: 'Move to new document',
        icon: const Icon(Icons.call_split),
        onPressed: () => _extractSelected(doc),
      ),
      IconButton(
        tooltip: 'Delete pages',
        icon: const Icon(Icons.delete_outline),
        onPressed: () => _deleteSelected(doc),
      ),
    ],
  );
}

class _Header extends ConsumerWidget {
  const _Header({required this.doc});
  final DocumentDetail doc;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
          if (doc.pages.length > 1)
            Text(
              'Long-press a page to select pages.',
              style: theme.textTheme.bodySmall,
            ),
          if (doc.pages.where((p) => p.ocrStatus == OcrStatus.pending).length
              case final pending when pending > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  const SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Recognising text on ${pagesLabel(pending)}…',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          if (doc.tags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final t in doc.tags)
                  ActionChip(
                    avatar: const Icon(Icons.label_outline, size: 18),
                    label: Text(t),
                    tooltip: 'Show documents tagged $t',
                    onPressed: () {
                      ref.read(documentTagFilterProvider.notifier).set(t);
                      context.go('/');
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _PageTile extends StatelessWidget {
  const _PageTile({
    required this.doc,
    required this.index,
    required this.selected,
    required this.selecting,
    required this.onTap,
    required this.onLongPress,
  });

  final DocumentDetail doc;
  final int index;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final page = doc.pages[index];
    final thumb = page.thumbnailId;
    return Card.outlined(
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
                backgroundColor: colors.secondary,
              ),
            ),
            if (selecting)
              Positioned(
                right: 6,
                top: 6,
                child: Icon(
                  selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                  semanticLabel: selected ? 'Selected' : 'Not selected',
                ),
              ),
          ],
        ),
      ),
    );
  }
}
