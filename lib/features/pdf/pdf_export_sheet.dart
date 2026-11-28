import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/logging/safe_logger.dart';
import '../../core/ui/share_origin.dart';
import '../../core/ui/formatting.dart';
import '../../data/document_store.dart';
import '../lock/app_lock.dart';
import '../print/print_service.dart';
import 'pdf_aes256_encryption.dart';
import 'pdf_builder.dart';
import 'pdf_text_images.dart';

final pdfBuilderProvider = Provider<PdfBuilder>((ref) => const PdfBuilder());

/// Options sheet -> build PDF in memory -> share sheet. The plaintext PDF only
/// touches disk as ShareService's short-lived temp file.
///
/// With [print], the same options lead to the system print dialog instead
/// (no password option: the PDF goes straight to the printer).
Future<void> showPdfExportSheet(
  BuildContext context,
  DocumentDetail doc, {
  bool print = false,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _PdfExportSheet(doc: doc, print: print),
);

class _PdfExportSheet extends ConsumerStatefulWidget {
  const _PdfExportSheet({required this.doc, required this.print});
  final DocumentDetail doc;
  final bool print;

  @override
  ConsumerState<_PdfExportSheet> createState() => _PdfExportSheetState();
}

class _PdfExportSheetState extends ConsumerState<_PdfExportSheet> {
  late PdfExportOptions _options = PdfExportOptions(
    // Printing wants full resolution.
    quality: widget.print ? PdfQuality.high : PdfQuality.balanced,
  );
  String? _status; // non-null while working
  final _watermark = TextEditingController();
  final _password = TextEditingController();
  bool _protect = false;
  bool _showPassword = false;

  @override
  void dispose() {
    _watermark.dispose();
    _password.dispose();
    super.dispose();
  }

  String? get _passwordError {
    if (!_protect) return null;
    final p = _password.text;
    if (p.isEmpty) return null; // shown via the disabled button instead
    if (p.length < PdfAes256Encryption.minPasswordLength) {
      return 'At least ${PdfAes256Encryption.minPasswordLength} characters';
    }
    if (!PdfAes256Encryption.isValidPassword(p)) {
      return 'Use English letters, digits and symbols only';
    }
    return null;
  }

  bool get _passwordReady =>
      !_protect || PdfAes256Encryption.isValidPassword(_password.text);

  String? get _watermarkError {
    final text = _watermark.text.trim();
    if (text.isEmpty || PdfExportOptions.isSupportedWatermark(text)) {
      return null;
    }
    return text.length > PdfExportOptions.maxWatermarkLength
        ? 'Too long'
        : 'Use a single line';
  }

  final _shareButtonKey = GlobalKey();

  Future<void> _share() async {
    final doc = widget.doc;
    final buttonContext = _shareButtonKey.currentContext;
    final origin = buttonContext == null ? null : shareOriginOf(buttonContext);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      setState(() => _status = 'Decrypting pages…');
      final store = ref.read(documentStoreProvider);
      final pages = <Uint8List>[
        for (final p in doc.pages) await store.readPage(p.id),
      ];
      final text = [for (final p in doc.pages) await store.readOcrLines(p.id)];
      if (!mounted) return;
      setState(() => _status = 'Building PDF…');
      final mark = _watermark.text.trim();
      final annotations = [for (final p in doc.pages) p.annotations];
      // Watermark/notes in non-Latin scripts are drawn by Flutter (proper
      // shaping with the device's fonts) and embedded as images.
      final textImages = await textImagesFor(
        watermark: mark.isEmpty ? null : mark,
        annotations: annotations,
      );
      final pdf = await ref
          .read(pdfBuilderProvider)
          .build(
            pages,
            text: text,
            annotations: annotations,
            textImages: textImages,
            _options.copyWith(
              watermark: () => mark.isEmpty ? null : mark,
              password: () => _protect && !widget.print ? _password.text : null,
            ),
          );
      for (final p in pages) {
        p.fillRange(0, p.length, 0);
      }
      if (!mounted) return;
      if (widget.print) {
        setState(() => _status = 'Opening print dialog…');
        // Android shows the print dialog as a separate activity.
        await ref
            .read(appLockProvider)
            .whileSuspended(
              () => ref
                  .read(printerProvider)
                  .printPdf(pdf, jobName: doc.title, origin: origin),
            );
      } else {
        setState(() => _status = 'Opening share sheet…');
        await ref
            .read(appLockProvider)
            .whileSuspended(
              () => ref
                  .read(shareServiceProvider)
                  .shareBytes(
                    pdf,
                    fileName: '${doc.title}.pdf',
                    origin: origin,
                  ),
            );
      }
      pdf.fillRange(0, pdf.length, 0);
      navigator.pop();
    } on PrintUnavailableException {
      if (mounted) setState(() => _status = null);
      messenger.showSnackBar(
        const SnackBar(content: Text('Printing is not available here.')),
      );
    } on Exception catch (e) {
      SafeLogger.event('pdf_export_failed', errorType: e);
      if (mounted) setState(() => _status = null);
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not create the PDF.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final busy = _status != null;
    return SafeArea(
      child: SingleChildScrollView(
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
            Text(
              widget.print ? 'Print' : 'Share as PDF',
              style: theme.textTheme.titleLarge,
            ),
            Text(
              '${widget.doc.title} · ${pagesLabel(widget.doc.pages.length)}',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 20),
            Text('Page size', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final size in PdfPageSize.values)
                  ChoiceChip(
                    label: Text(size.label),
                    selected: _options.pageSize == size,
                    onSelected: busy
                        ? null
                        : (_) => setState(
                            () => _options = _options.copyWith(pageSize: size),
                          ),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            Text('Quality', style: theme.textTheme.labelLarge),
            RadioGroup<PdfQuality>(
              groupValue: _options.quality,
              onChanged: (q) {
                if (q != null && !busy) {
                  setState(() => _options = _options.copyWith(quality: q));
                }
              },
              child: Column(
                children: [
                  for (final q in PdfQuality.values)
                    RadioListTile<PdfQuality>(
                      value: q,
                      contentPadding: EdgeInsets.zero,
                      title: Text(q.label),
                      subtitle: Text(q.description),
                    ),
                ],
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.format_list_numbered),
              title: const Text('Page numbers'),
              subtitle: const Text('"1 / 5" at the bottom of each page'),
              value: _options.pageNumbers,
              onChanged: busy
                  ? null
                  : (v) => setState(
                      () => _options = _options.copyWith(pageNumbers: v),
                    ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.badge_outlined),
              title: const Text('ID card layout'),
              subtitle: const Text(
                'Two pages per sheet (e.g. front and back) at real card size',
              ),
              value: _options.layout == PdfLayout.idCard,
              onChanged: busy
                  ? null
                  : (v) => setState(
                      () => _options = _options.copyWith(
                        layout: v ? PdfLayout.idCard : PdfLayout.page,
                      ),
                    ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _watermark,
              enabled: !busy,
              maxLength: PdfExportOptions.maxWatermarkLength,
              decoration: InputDecoration(
                labelText: 'Watermark (optional)',
                hintText: 'e.g. Copy for bank use only',
                helperText: 'Stamped across every page',
                errorText: _watermarkError,
                prefixIcon: const Icon(Icons.water_drop_outlined),
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (!widget.print)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.password),
                title: const Text('Password protect'),
                subtitle: const Text('AES-256; needed to open the PDF'),
                value: _protect,
                onChanged: busy ? null : (v) => setState(() => _protect = v),
              ),
            if (_protect && !widget.print)
              TextField(
                controller: _password,
                enabled: !busy,
                obscureText: !_showPassword,
                autocorrect: false,
                enableSuggestions: false,
                maxLength: PdfAes256Encryption.maxPasswordLength,
                decoration: InputDecoration(
                  labelText: 'PDF password',
                  helperText:
                      'Share it separately. It cannot be recovered if lost.',
                  errorText: _passwordError,
                  suffixIcon: IconButton(
                    tooltip: _showPassword ? 'Hide password' : 'Show password',
                    icon: Icon(
                      _showPassword ? Icons.visibility_off : Icons.visibility,
                    ),
                    onPressed: () =>
                        setState(() => _showPassword = !_showPassword),
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: _shareButtonKey,
                onPressed:
                    busy ||
                        _watermarkError != null ||
                        (!widget.print && !_passwordReady)
                    ? null
                    : _share,
                icon: busy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        widget.print
                            ? Icons.print_outlined
                            : Icons.picture_as_pdf_outlined,
                      ),
                label: Text(_status ?? (widget.print ? 'Print' : 'Share PDF')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
