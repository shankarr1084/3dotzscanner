import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../data/annotations.dart';
import 'annotation_painter.dart';

/// Pixel size of a decrypted page image (annotations are normalised to it).
final pageImageSizeProvider = FutureProvider.autoDispose.family<Size, String>((
  ref,
  pageId,
) async {
  final bytes = await ref.watch(pageImageProvider(pageId).future);
  final image = await decodeImageFromList(bytes);
  final size = Size(image.width.toDouble(), image.height.toDouble());
  image.dispose();
  return size;
});

/// A page image at its own aspect ratio with its annotations painted on top.
/// [overlay] (the editor's gesture layer) gets exactly the image's box.
class AnnotatedPage extends ConsumerWidget {
  const AnnotatedPage({
    super.key,
    required this.pageId,
    required this.annotations,
    this.selected,
    this.overlay,
  });

  final String pageId;
  final List<Annotation> annotations;
  final Annotation? selected;
  final Widget? overlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bytes = ref.watch(pageImageProvider(pageId));
    final size = ref.watch(pageImageSizeProvider(pageId));
    return switch ((bytes, size)) {
      (AsyncData(value: final Uint8List b), AsyncData(value: final Size s)) =>
        Center(
          child: AspectRatio(
            aspectRatio: s.width / s.height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.memory(b, fit: BoxFit.fill, gaplessPlayback: true),
                RepaintBoundary(
                  child: CustomPaint(
                    painter: AnnotationPainter(annotations, selected: selected),
                  ),
                ),
                ?overlay,
              ],
            ),
          ),
        ),
      (AsyncError(), _) || (_, AsyncError()) => const Center(
        child: Icon(Icons.broken_image, color: Colors.white54, size: 48),
      ),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }
}
