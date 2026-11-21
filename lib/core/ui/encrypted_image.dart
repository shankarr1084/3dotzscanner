import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:material_ui/material_ui.dart';

/// Shows an image decrypted through [provider]. Plaintext bytes exist only in
/// memory while the widget is on screen.
class EncryptedImage extends ConsumerWidget {
  const EncryptedImage({
    super.key,
    required this.provider,
    this.fit = BoxFit.cover,
    this.semanticLabel,
  });

  final ProviderListenable<AsyncValue<Uint8List>> provider;
  final BoxFit fit;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = Theme.of(context).colorScheme;
    return ref
        .watch(provider)
        .when(
          data: (bytes) => Image.memory(
            bytes,
            fit: fit,
            gaplessPlayback: true,
            semanticLabel: semanticLabel,
          ),
          loading: () => ColoredBox(color: colors.surfaceContainerHighest),
          error: (_, _) => ColoredBox(
            color: colors.errorContainer,
            child: Icon(Icons.broken_image, color: colors.onErrorContainer),
          ),
        );
  }
}
