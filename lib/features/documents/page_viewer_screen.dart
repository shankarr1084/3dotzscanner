import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../data/document_store.dart';
import '../annotate/annotated_page.dart';
import '../ocr/page_text_sheet.dart';
import 'document_actions.dart';

/// Full-screen, zoomable pages of one document.
class PageViewerScreen extends ConsumerStatefulWidget {
  const PageViewerScreen({
    super.key,
    required this.documentId,
    required this.initialIndex,
  });

  final String documentId;
  final int initialIndex;

  @override
  ConsumerState<PageViewerScreen> createState() => _PageViewerScreenState();
}

class _PageViewerScreenState extends ConsumerState<PageViewerScreen> {
  late final _controller = PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _delete(DocumentDetail doc, PageInfo page) async {
    final ok = await confirm(
      context,
      title: 'Delete page?',
      message: doc.pages.length == 1
          ? 'This is the only page, so the whole document will be deleted.'
          : 'Page ${page.position + 1} will be permanently deleted.',
      action: 'Delete',
    );
    if (!ok) return;
    await ref.read(documentStoreProvider).deletePage(doc.id, page.id);
    if (!mounted) return;
    if (doc.pages.length == 1) {
      context.go('/');
    } else if (_index >= doc.pages.length - 1) {
      setState(() => _index = doc.pages.length - 2);
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = ref.watch(documentProvider(widget.documentId)).value;
    if (doc == null || doc.pages.isEmpty) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final index = _index.clamp(0, doc.pages.length - 1);
    final page = doc.pages[index];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('${index + 1} / ${doc.pages.length}'),
        actions: [
          IconButton(
            tooltip: 'Annotate and sign',
            icon: const Icon(Icons.draw_outlined),
            onPressed: () =>
                context.push('/doc/${doc.id}/page/$index/annotate'),
          ),
          IconButton(
            tooltip: 'Recognised text',
            icon: const Icon(Icons.text_snippet_outlined),
            onPressed: () =>
                showPageTextSheet(context, documentId: doc.id, page: page),
          ),
          Builder(
            // The button's own context, so iPad anchors the share popover
            // to it.
            builder: (buttonContext) => IconButton(
              tooltip: 'Share page as image',
              icon: const Icon(Icons.image_outlined),
              onPressed: () =>
                  sharePage(buttonContext, ref, doc: doc, page: page),
            ),
          ),
          IconButton(
            tooltip: 'Delete page',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _delete(doc, page),
          ),
        ],
      ),
      body: PageView.builder(
        controller: _controller,
        itemCount: doc.pages.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (context, i) => InteractiveViewer(
          maxScale: 5,
          child: AnnotatedPage(
            pageId: doc.pages[i].id,
            annotations: doc.pages[i].annotations,
          ),
        ),
      ),
    );
  }
}
