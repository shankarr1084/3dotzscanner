import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/files/file_picker.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/ui/share_origin.dart';
import '../lock/app_lock.dart';
import 'backup_format.dart';
import 'backup_service.dart';

/// Password -> encrypted backup file -> share sheet (save to Files, Drive,
/// a computer...).
Future<void> showCreateBackupSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      isDismissible: false,
      builder: (_) => const _CreateBackupSheet(),
    );

class _CreateBackupSheet extends ConsumerStatefulWidget {
  const _CreateBackupSheet();

  @override
  ConsumerState<_CreateBackupSheet> createState() => _CreateBackupSheetState();
}

class _CreateBackupSheetState extends ConsumerState<_CreateBackupSheet> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _buttonKey = GlobalKey();
  bool _show = false;
  String? _status;
  double? _progress;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool get _valid =>
      _password.text.length >= BackupFormat.minPasswordLength &&
      _password.text == _confirm.text;

  Future<void> _create() async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final origin = _buttonKey.currentContext == null
        ? null
        : shareOriginOf(_buttonKey.currentContext!);
    final password = _password.text;
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final name =
        '3dotz-backup-${now.year}-${two(now.month)}-${two(now.day)}.'
        '${BackupFormat.fileExtension}';
    setState(() => _status = 'Securing with your password…');
    try {
      await ref
          .read(appLockProvider)
          .whileSuspended(
            () => ref
                .read(shareServiceProvider)
                .shareWritten(
                  fileName: name,
                  mimeType: 'application/octet-stream',
                  origin: origin,
                  write: (file) async {
                    final sink = file.openWrite();
                    try {
                      await ref
                          .read(backupServiceProvider)
                          .export(
                            sink,
                            password,
                            onProgress: (p) {
                              if (mounted && p > 0) {
                                setState(() {
                                  _status = 'Encrypting documents…';
                                  _progress = p;
                                });
                              }
                            },
                          );
                    } finally {
                      await sink.close();
                    }
                    if (mounted) {
                      setState(() => _status = 'Choose where to save it…');
                    }
                  },
                ),
          );
      navigator.pop();
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Backup created. Keep the password safe.'),
        ),
      );
    } on Exception catch (e) {
      SafeLogger.event('backup_failed', errorType: e);
      if (mounted) setState(() => _status = null);
      messenger.showSnackBar(
        const SnackBar(content: Text('The backup could not be created.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final busy = _status != null;
    final mismatch =
        _confirm.text.isNotEmpty && _confirm.text != _password.text;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          0,
          24,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Create encrypted backup', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              'All documents go into one file protected by this password '
              '(Argon2id + AES-256). Save it anywhere: if this phone is lost '
              'or reset, it is the only way to get your documents back.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _password,
              enabled: !busy,
              obscureText: !_show,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Backup password',
                helperText:
                    'At least ${BackupFormat.minPasswordLength} characters. A '
                    'few random words work well.',
                suffixIcon: IconButton(
                  tooltip: _show ? 'Hide password' : 'Show password',
                  icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _show = !_show),
                ),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _confirm,
              enabled: !busy,
              obscureText: !_show,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Repeat password',
                errorText: mismatch ? 'Passwords do not match' : null,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  Icons.info_outline,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'If you forget this password, the backup cannot be opened '
                    'by anyone, including us.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (busy) ...[
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: 8),
              Text(_status!, style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                TextButton(
                  onPressed: busy ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const Spacer(),
                FilledButton(
                  key: _buttonKey,
                  onPressed: _valid && !busy ? _create : null,
                  child: const Text('Create backup'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Pick a backup file -> password -> restore.
Future<void> restoreFromBackup(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  final lock = ref.read(appLockProvider);
  final file = await lock.whileSuspended(const FilePicker().pickFile);
  if (file == null || !context.mounted) return;
  try {
    final password = await showDialog<String>(
      context: context,
      builder: (_) => const _PasswordDialog(),
    );
    if (password == null || !context.mounted) return;
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _RestoreProgressDialog(
        run: (onProgress) => ref
            .read(backupServiceProvider)
            .restore(file, password, onProgress: onProgress),
      ),
    );
    if (result != null) messenger.showSnackBar(SnackBar(content: Text(result)));
  } finally {
    // The picker handed us a private copy; don't leave it behind.
    try {
      if (await file.exists()) await file.delete();
    } on Exception catch (e) {
      SafeLogger.event('picked_file_cleanup_failed', errorType: e);
    }
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog();

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _controller = TextEditingController();
  bool _show = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Backup password'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      obscureText: !_show,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        suffixIcon: IconButton(
          tooltip: _show ? 'Hide password' : 'Show password',
          icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
          onPressed: () => setState(() => _show = !_show),
        ),
      ),
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: const Text('Restore'),
      ),
    ],
  );
}

class _RestoreProgressDialog extends StatefulWidget {
  const _RestoreProgressDialog({required this.run});
  final Future<RestoreResult> Function(void Function(double) onProgress) run;

  @override
  State<_RestoreProgressDialog> createState() => _RestoreProgressDialogState();
}

class _RestoreProgressDialogState extends State<_RestoreProgressDialog> {
  double? _progress;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_go());
  }

  Future<void> _go() async {
    try {
      final result = await widget.run((p) {
        if (mounted) setState(() => _progress = p);
      });
      if (!mounted) return;
      final added = result.added, skipped = result.skipped;
      Navigator.pop(
        context,
        [
          'Restored $added document${added == 1 ? '' : 's'}.',
          if (skipped > 0) '$skipped already on this phone.',
        ].join(' '),
      );
    } on BackupAuthException {
      if (mounted) {
        setState(() => _error = 'Wrong password, or the file is damaged.');
      }
    } on BackupFormatException {
      if (mounted) {
        setState(
          () => _error =
              'This is not a 3dotz backup, or it was made by a newer version '
              'of the app.',
        );
      }
    } on Exception catch (e) {
      SafeLogger.event('restore_failed', errorType: e);
      if (mounted) setState(() => _error = 'The backup could not be restored.');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_error == null ? 'Restoring…' : 'Restore failed'),
    content: _error != null
        ? Text(_error!)
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: 12),
              Text(
                _progress == null
                    ? 'Checking the password…'
                    : 'Decrypting and re-encrypting documents…',
              ),
            ],
          ),
    actions: [
      if (_error != null)
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
    ],
  );
}
