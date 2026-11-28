import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/security/sensitive_clipboard.dart';
import '../lock/app_lock.dart';
import 'qr_content.dart';
import 'qr_scanner.dart';

/// Scan a QR code or barcode -> show what it contains, with actions.
/// Results are not saved anywhere.
Future<void> scanQrCode(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  final QrScan? scan;
  try {
    // The Android scanner runs as a separate activity; don't auto-lock.
    scan = await ref
        .read(appLockProvider)
        .whileSuspended(ref.read(qrScannerProvider).scan);
  } on QrScanException catch (e) {
    SafeLogger.event('qr_scan_failed_${e.failure.name}');
    messenger.showSnackBar(
      SnackBar(
        content: Text(switch (e.failure) {
          QrScanFailure.unsupported =>
            'QR scanning needs iOS 16 or later on this device.',
          QrScanFailure.unavailable =>
            Platform.isIOS
                ? 'Camera access is needed. Allow it in Settings.'
                : 'The scanner is being installed by Google Play services. '
                      'Try again in a moment.',
          QrScanFailure.failed => 'Scanning failed. Please try again.',
        }),
      ),
    );
    return;
  }
  if (scan == null || !context.mounted) return;
  await showQrResultSheet(context, scan);
}

Future<void> showQrResultSheet(BuildContext context, QrScan scan) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => QrResultSheet(scan: scan),
    );

class QrResultSheet extends ConsumerWidget {
  const QrResultSheet({super.key, required this.scan});
  final QrScan scan;

  static String formatLabel(String format) {
    final f = format.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');
    return switch (f) {
      'QR' || 'QRCODE' => 'QR code',
      'MICROQR' => 'Micro QR code',
      '' => 'Code',
      _ => format,
    };
  }

  /// Where a location opens: Apple Maps on iOS, any maps app on Android.
  static Uri mapsUri(QrGeo g) => Platform.isIOS
      ? Uri.https('maps.apple.com', '/', {'ll': '${g.latitude},${g.longitude}'})
      : Uri.parse('geo:${g.latitude},${g.longitude}');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final content = QrContent.parse(scan.value);
    final messenger = ScaffoldMessenger.of(context);

    Future<void> copy(String text, String what) async {
      await const SensitiveClipboard().copy(text);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '$what copied. The clipboard clears in '
            '${SensitiveClipboard.clearAfter.inSeconds} seconds.',
          ),
        ),
      );
    }

    Future<void> open(Uri uri) async {
      try {
        await ref.read(qrScannerProvider).open(uri);
      } on OpenLinkException {
        messenger.showSnackBar(
          const SnackBar(content: Text('No app on this device can open it.')),
        );
      }
    }

    final (icon, title) = switch (content) {
      QrUrl() => (Icons.link, 'Link'),
      QrWifi() => (Icons.wifi, 'Wi-Fi network'),
      QrEmail() => (Icons.email_outlined, 'Email'),
      QrPhone() => (Icons.phone_outlined, 'Phone number'),
      QrSms() => (Icons.sms_outlined, 'Text message'),
      QrGeo() => (Icons.place_outlined, 'Location'),
      QrContact() => (Icons.contact_page_outlined, 'Contact'),
      QrText() => (Icons.notes, 'Text'),
    };

    final fields = <(String, String)>[];
    final actions = <Widget>[];
    switch (content) {
      case QrUrl(:final uri):
        actions.add(
          FilledButton.icon(
            onPressed: () => open(uri),
            icon: const Icon(Icons.open_in_new),
            label: const Text('Open link'),
          ),
        );
      case QrWifi(:final ssid, :final password, :final security):
        fields.addAll([
          ('Network', ssid),
          (
            'Security',
            switch (security) {
              WifiSecurity.open => 'None (open network)',
              WifiSecurity.wep => 'WEP',
              WifiSecurity.wpa => 'WPA/WPA2/WPA3',
            },
          ),
          if (password != null) ('Password', password),
        ]);
        if (password != null) {
          actions.add(
            FilledButton.icon(
              onPressed: () => copy(password, 'Password'),
              icon: const Icon(Icons.key),
              label: const Text('Copy password'),
            ),
          );
        }
      case QrEmail(:final to, :final subject, :final body):
        fields.addAll([
          ('To', to),
          if (subject != null) ('Subject', subject),
          if (body != null) ('Message', body),
        ]);
        actions.add(
          FilledButton.icon(
            onPressed: () => open(
              Uri(
                scheme: 'mailto',
                path: to,
                query: _query({'subject': subject, 'body': body}),
              ),
            ),
            icon: const Icon(Icons.send_outlined),
            label: const Text('Write email'),
          ),
        );
      case QrPhone(:final number):
        fields.add(('Number', number));
        actions.add(
          FilledButton.icon(
            onPressed: () => open(Uri(scheme: 'tel', path: number)),
            icon: const Icon(Icons.call_outlined),
            label: const Text('Call'),
          ),
        );
      case QrSms(:final number, :final body):
        fields.addAll([('To', number), if (body != null) ('Message', body)]);
        actions.add(
          FilledButton.icon(
            onPressed: () => open(
              Uri(scheme: 'sms', path: number, query: _query({'body': body})),
            ),
            icon: const Icon(Icons.sms_outlined),
            label: const Text('Write message'),
          ),
        );
      case QrGeo():
        fields.add((
          'Coordinates',
          '${content.latitude}, ${content.longitude}',
        ));
        actions.add(
          FilledButton.icon(
            onPressed: () => open(mapsUri(content)),
            icon: const Icon(Icons.map_outlined),
            label: const Text('Open in maps'),
          ),
        );
      case QrContact():
        fields.addAll([
          if (content.name.isNotEmpty) ('Name', content.name),
          if (content.organisation case final o?) ('Organisation', o),
          for (final p in content.phones) ('Phone', p),
          for (final e in content.emails) ('Email', e),
          for (final u in content.urls) ('Website', u),
          if (content.address case final a?) ('Address', a),
        ]);
      case QrText():
        break;
    }
    actions.add(
      OutlinedButton.icon(
        onPressed: () => copy(scan.value, 'Text'),
        icon: const Icon(Icons.copy),
        label: const Text('Copy text'),
      ),
    );

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, color: theme.colorScheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.textTheme.titleLarge),
                        Text(
                          formatLabel(scan.format),
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (content case QrUrl(:final uri)) ...[
                Text(
                  uri.host,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(scan.value.trim()),
                const SizedBox(height: 12),
                _Warning(
                  uri.scheme == 'http'
                      ? 'Not a secure (https) link. Check the address before '
                            'opening: QR codes can lead to fake sites.'
                      : 'Check the address before opening: QR codes can '
                            'lead to fake sites.',
                ),
              ] else if (fields.isEmpty)
                SelectableText(scan.value, style: theme.textTheme.bodyLarge)
              else
                for (final (label, value) in fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label, style: theme.textTheme.labelMedium),
                        SelectableText(value, style: theme.textTheme.bodyLarge),
                      ],
                    ),
                  ),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: actions),
              const SizedBox(height: 8),
              Text(
                'Read on this device. Scanned codes are not saved.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// `a=1&b=2` with proper %20 encoding (mail apps don't all accept "+").
  static String? _query(Map<String, String?> params) {
    final parts = [
      for (final e in params.entries)
        if (e.value case final v? when v.isNotEmpty)
          '${e.key}=${Uri.encodeComponent(v)}',
    ];
    return parts.isEmpty ? null : parts.join('&');
  }
}

class _Warning extends StatelessWidget {
  const _Warning(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.shield_outlined, size: 18, color: theme.colorScheme.error),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: theme.textTheme.bodySmall)),
      ],
    );
  }
}
