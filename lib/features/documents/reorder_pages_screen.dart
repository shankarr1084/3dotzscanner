import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/ui/encrypted_image.dart';
import '../../data/document_store.dart';

class ReorderPagesScreen extends ConsumerStatefulWidget {
  const ReorderPagesScreen({super.key, required this.documentId});
  final String documentId;

  @override
  ConsumerState<ReorderPagesScreen> createState() => _ReorderPagesScreenState();
}

class _ReorderPagesScreenState extends ConsumerState<ReorderPagesScreen> {
  List<PageInfo>? _order;
  bool _saving = false;

  Future<void> _save() async {
    final order = _order;
    if (order == null) return;
    setState(() => _saving = true);
    await ref.read(documentStoreProvider).reorderPages(widget.documentId, [
      for (final p in order) p.id,
    ]);
    if (mounted) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    final doc = ref.watch(documentProvider(widget.documentId)).value;
    if (doc == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final order = _order ??= [...doc.pages];
    final changed = [
      for (var i = 0; i < order.length; i++) order[i].id != doc.pages[i].id,
    ].any((c) => c);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reorder pages'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: changed && !_saving ? _save : null,
              child: const Text('Save'),
            ),
          ),
        ],
      ),
      body: ReorderableListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: order.length,
        // onReorderItem already adjusts `to` for the removed item.
        onReorderItem: (from, to) =>
            setState(() => order.insert(to, order.removeAt(from))),
        itemBuilder: (context, i) {
          final page = order[i];
          final thumb = page.thumbnailId;
          return ListTile(
            key: ValueKey(page.id),
            leading: SizedBox(
              width: 48,
              height: 64,
              child: thumb == null
                  ? const Icon(Icons.image_not_supported_outlined)
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: EncryptedImage(provider: thumbnailProvider(thumb)),
                    ),
            ),
            title: Text('Page ${i + 1}'),
            subtitle: page.position != i
                ? Text('was page ${page.position + 1}')
                : null,
            trailing: ReorderableDragStartListener(
              index: i,
              child: const Icon(Icons.drag_handle),
            ),
          );
        },
      ),
    );
  }
}
