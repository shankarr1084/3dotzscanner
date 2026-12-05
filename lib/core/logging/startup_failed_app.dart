import 'package:material_ui/material_ui.dart';

import '../ui/share_origin.dart';
import 'error_log.dart';
import 'error_report.dart';

/// Shown instead of a frozen start screen when startup fails. The error is
/// already in [log]; the user can send the report and try again.
class StartupFailedApp extends StatelessWidget {
  const StartupFailedApp({super.key, required this.log, required this.onRetry});

  final ErrorLog log;
  final Future<void> Function() onRetry;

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
                const Icon(Icons.error_outline, size: 56),
                const SizedBox(height: 16),
                const Text(
                  '3dotz Scanner could not start',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Your documents have not been changed. Please send the '
                  'error report to the developer so this can be fixed. It '
                  'contains no document content.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                Builder(
                  builder: (context) => FilledButton.icon(
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('Share error report'),
                    onPressed: () async {
                      try {
                        await shareErrorReport(
                          log,
                          origin: shareOriginOf(context),
                        );
                      } on Exception catch (e, s) {
                        log.record(e, s, context: 'share_report');
                      }
                    },
                  ),
                ),
                const SizedBox(height: 8),
                TextButton(onPressed: onRetry, child: const Text('Try again')),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
