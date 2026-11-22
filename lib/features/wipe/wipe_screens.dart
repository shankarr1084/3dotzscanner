import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// A button that fires only after being held for [duration]: quick to use
/// on purpose, hard to trigger by accident.
class HoldToConfirmButton extends StatefulWidget {
  const HoldToConfirmButton({
    super.key,
    required this.label,
    required this.onConfirmed,
    this.duration = const Duration(seconds: 2),
  });

  final String label;
  final Future<void> Function() onConfirmed;
  final Duration duration;

  @override
  State<HoldToConfirmButton> createState() => _HoldToConfirmButtonState();
}

class _HoldToConfirmButtonState extends State<HoldToConfirmButton>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  )..addStatusListener(_onStatus);
  bool _running = false;

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_running) {
      _running = true;
      unawaited(widget.onConfirmed());
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label:
          '${widget.label}. Press and hold for '
          '${widget.duration.inSeconds} seconds.',
      child: GestureDetector(
        onTapDown: (_) => _running ? null : _controller.forward(),
        onTapUp: (_) => _running ? null : _controller.reverse(),
        onTapCancel: () => _running ? null : _controller.reverse(),
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: Stack(
              children: [
                Container(height: 48, color: colors.errorContainer),
                FractionallySizedBox(
                  widthFactor: _controller.value,
                  child: Container(height: 48, color: colors.error),
                ),
                SizedBox(
                  height: 48,
                  child: Center(
                    child: _running
                        ? SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.onError,
                            ),
                          )
                        : Text(
                            _controller.value > 0
                                ? 'Keep holding…'
                                : 'Press and hold to ${widget.label.toLowerCase()}',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: _controller.value > 0.5
                                  ? colors.onError
                                  : colors.onErrorContainer,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Explains what erasing does, then a hold-to-confirm button.
Future<void> showEraseAllDialog(
  BuildContext context,
  Future<void> Function() erase,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    icon: Icon(
      Icons.warning_amber_rounded,
      color: Theme.of(context).colorScheme.error,
    ),
    title: const Text('Erase all data?'),
    content: const Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Every document, page, signature and setting is destroyed: the '
          'encryption key is deleted first, so the data becomes unreadable '
          'immediately. This cannot be undone. Backups you saved elsewhere '
          'are not affected.',
        ),
      ],
    ),
    actionsAlignment: MainAxisAlignment.center,
    actions: [
      HoldToConfirmButton(label: 'Erase everything', onConfirmed: erase),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
    ],
  ),
);

/// Shown after an erase. Starting again creates a new key and empty storage.
class WipedApp extends StatelessWidget {
  const WipedApp({super.key, required this.onStartAgain});
  final Future<void> Function() onStartAgain;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.check_circle_outline, size: 64),
                const SizedBox(height: 16),
                const Text(
                  'All data has been erased',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: onStartAgain,
                  child: const Text('Start again'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// The master key exists but can't be read, or is gone while encrypted data
/// remains (e.g. the phone was restored from a backup: files came back, the
/// device-bound key did not). The data can't be recovered on this device.
class KeyUnavailableApp extends StatelessWidget {
  const KeyUnavailableApp({super.key, required this.onErase});
  final Future<void> Function() onErase;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Builder(
      builder: (context) => Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.key_off_outlined, size: 56),
                  const SizedBox(height: 16),
                  const Text(
                    'Your encryption key is not available',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'If you just restarted the device, unlock it and reopen '
                    'the app. If this phone was restored or set up from '
                    'another one, the documents can only be recovered from a '
                    '3dotz backup file.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 32),
                  OutlinedButton(
                    onPressed: () => showEraseAllDialog(context, onErase),
                    child: const Text('Erase all data and start over'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
