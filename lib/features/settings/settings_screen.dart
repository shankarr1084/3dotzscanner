import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/logging/error_log.dart';
import '../../core/logging/error_report.dart';
import '../../core/ui/share_origin.dart';
import '../../data/settings_repository.dart';
import '../annotate/signature_pad_sheet.dart';
import '../documents/document_actions.dart';
import '../ocr/ocr_engine.dart';
import '../backup/backup_sheets.dart';
import '../wipe/wipe_screens.dart';
import '../lock/app_lock.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  static String _timeoutLabel(Duration d) => switch (d.inSeconds) {
    0 => 'Immediately',
    < 60 => 'After ${d.inSeconds} seconds',
    60 => 'After 1 minute',
    _ => 'After ${d.inMinutes} minutes',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appLockProvider);
    final lock = ref.watch(appLockStateProvider).value ?? controller.state;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          const _SectionHeader('Security'),
          SwitchListTile(
            secondary: const Icon(Icons.lock_outline),
            title: const Text('App lock'),
            subtitle: Text(
              lock.supported
                  ? 'Require Face ID, fingerprint or device passcode'
                  : 'Set a screen lock on this device to use app lock',
            ),
            value: lock.enabled,
            onChanged: lock.supported ? controller.setEnabled : null,
          ),
          ListTile(
            enabled: lock.enabled,
            leading: const Icon(Icons.timer_outlined),
            title: const Text('Lock after leaving the app'),
            subtitle: Text(_timeoutLabel(lock.timeout)),
            onTap: () async {
              final picked = await showDialog<Duration>(
                context: context,
                builder: (context) => SimpleDialog(
                  title: const Text('Lock after'),
                  children: [
                    RadioGroup<Duration>(
                      groupValue: lock.timeout,
                      onChanged: (v) => Navigator.pop(context, v),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final d in lockTimeouts)
                            RadioListTile<Duration>(
                              value: d,
                              title: Text(_timeoutLabel(d)),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
              if (picked != null) await controller.setTimeout(picked);
            },
          ),
          if (ref.watch(savedSignatureProvider).value != null)
            ListTile(
              leading: const Icon(Icons.draw_outlined),
              title: const Text('Delete saved signature'),
              subtitle: const Text('You can draw a new one when signing'),
              onTap: () => deleteSavedSignature(ref),
            ),
          const _SectionHeader('Documents'),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('Recently deleted'),
            subtitle: const Text(
              'Restore documents deleted in the last 30 days',
            ),
            onTap: () => context.push('/trash'),
          ),
          ValueListenableBuilder(
            valueListenable: ref.watch(ocrLanguageProvider),
            builder: (context, lang, _) => ListTile(
              leading: const Icon(Icons.translate),
              title: const Text('Text recognition language'),
              subtitle: Text('${lang.label} · ${lang.description}'),
              onTap: () => _chooseOcrLanguage(context, ref, lang),
            ),
          ),
          const _SectionHeader('Backup'),
          ListTile(
            leading: const Icon(Icons.backup_outlined),
            title: const Text('Create encrypted backup'),
            subtitle: const Text(
              'One password-protected file with all documents',
            ),
            onTap: () => showCreateBackupSheet(context),
          ),
          ListTile(
            leading: const Icon(Icons.settings_backup_restore),
            title: const Text('Restore from backup'),
            subtitle: const Text('Adds documents from a 3dotz backup file'),
            onTap: () => restoreFromBackup(context, ref),
          ),
          ListTile(
            leading: Icon(
              Icons.delete_forever_outlined,
              color: Theme.of(context).colorScheme.error,
            ),
            title: Text(
              'Erase all data',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            subtitle: const Text(
              'Destroys the encryption key and every document',
            ),
            onTap: () =>
                showEraseAllDialog(context, ref.read(eraseAllDataProvider)),
          ),
          const _SectionHeader('Help'),
          _ErrorReportTiles(log: ref.watch(errorLogProvider)),
          const _SectionHeader('Privacy'),
          const ListTile(
            leading: Icon(Icons.shield_outlined),
            title: Text('Everything stays on this device'),
            subtitle: Text(
              'Pages and the document index are encrypted with AES-256. '
              'The app has no network access, analytics or accounts.',
            ),
          ),
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: const Text('Open-source licences'),
            onTap: () => showLicensePage(
              context: context,
              applicationName: '3dotz Scanner',
            ),
          ),
          const ListTile(
            leading: Icon(Icons.warning_amber_outlined),
            title: Text('Device-bound encryption'),
            subtitle: Text(
              'Documents can only be decrypted on this device. Uninstalling '
              'the app or resetting the device deletes them permanently, '
              'unless you keep an encrypted backup.',
            ),
          ),
        ],
      ),
    );
  }
}

/// Pick the script text recognition expects; fetch its model (Android,
/// through Google Play services) and offer to re-read existing pages.
Future<void> _chooseOcrLanguage(
  BuildContext context,
  WidgetRef ref,
  OcrLanguage current,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final picked = await showDialog<OcrLanguage>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Text recognition language'),
      children: [
        RadioGroup<OcrLanguage>(
          groupValue: current,
          onChanged: (v) => Navigator.pop(context, v),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final l in OcrLanguage.forPlatform(ios: Platform.isIOS))
                RadioListTile<OcrLanguage>(
                  value: l,
                  title: Text(l.label),
                  subtitle: Text(l.description),
                ),
            ],
          ),
        ),
      ],
    ),
  );
  if (picked == null || picked == current || !context.mounted) return;
  ref.read(ocrLanguageProvider).value = picked;
  await ref
      .read(settingsRepositoryProvider)
      .write(SettingKeys.ocrLanguage, picked.name);
  try {
    final ready = await PlatformOcrEngine.prepare(picked);
    if (!ready) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Google Play services is installing ${picked.label} text '
            'recognition. Pages are read once it\'s ready.',
          ),
        ),
      );
    }
  } on OcrException catch (e) {
    if (e.code != 'unavailable') {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'The language could not be installed. Check that Google Play '
            'services is up to date.',
          ),
        ),
      );
    }
  }
  if (!context.mounted) return;
  final again = await confirm(
    context,
    title: 'Read existing pages again?',
    message:
        'New scans use ${picked.label} from now on. Existing pages can be '
        'recognised again in the background; this takes a while for many '
        'pages.',
    action: 'Read again',
    destructive: false,
  );
  if (again) await ref.read(documentStoreProvider).retryAllOcr();
  ref.read(ocrIndexerProvider)?.resume();
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );
}

/// "Share error report" and "Clear error log" (see ErrorLog).
class _ErrorReportTiles extends StatelessWidget {
  const _ErrorReportTiles({required this.log});
  final ErrorLog log;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: log.count,
    builder: (context, n, _) => Column(
      children: [
        Builder(
          builder: (tileContext) => ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('Share error report'),
            subtitle: Text(
              n == 0
                  ? 'No errors recorded'
                  : '$n ${n == 1 ? 'error' : 'errors'} recorded. Send the '
                        'report to the developer; it contains no document '
                        'content.',
            ),
            enabled: n > 0,
            onTap: () async {
              try {
                await shareErrorReport(log, origin: shareOriginOf(tileContext));
              } on Exception catch (e, s) {
                log.record(e, s, context: 'share_report');
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Sharing failed. Please try again.'),
                    ),
                  );
                }
              }
            },
          ),
        ),
        if (n > 0)
          ListTile(
            leading: const Icon(Icons.clear_all),
            title: const Text('Clear error log'),
            onTap: log.clear,
          ),
      ],
    ),
  );
}
