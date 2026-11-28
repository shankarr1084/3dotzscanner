import 'package:flutter/services.dart';

/// Why a PDF could not be opened.
enum PdfOpenFailure {
  /// Password-protected; ask the user.
  passwordRequired,

  /// The password given was wrong.
  wrongPassword,

  /// Password-protected, and this OS version can't open such PDFs
  /// (Android before 15).
  passwordUnsupported,

  /// Not a readable PDF.
  unreadable,
}

class PdfOpenException implements Exception {
  const PdfOpenException(this.failure);
  final PdfOpenFailure failure;
  @override
  String toString() => 'PdfOpenException(${failure.name})';
}

class ImportRenderException implements Exception {
  const ImportRenderException(this.code);
  final String code;
  @override
  String toString() => 'ImportRenderException($code)';
}

/// An open PDF, rendered one page at a time.
abstract interface class OpenPdf {
  int get pageCount;

  /// Page [index] as a JPEG whose longer side is [maxSide] pixels, on a
  /// white background.
  Future<Uint8List> renderPage(int index, {required int maxSide});

  Future<void> close();
}

/// The platform's own PDF renderer and image decoder (android.graphics.pdf
/// and ImageDecoder on Android, PDFKit and UIImage on iOS). No third-party
/// rendering engine is bundled.
abstract interface class ImportBackend {
  /// Throws [PdfOpenException].
  Future<OpenPdf> openPdf(String path, {String? password});

  /// Decodes an image file Dart can't read itself (e.g. HEIC) to an upright
  /// JPEG without metadata. Throws [ImportRenderException].
  Future<Uint8List> decodeImage(String path, {required int maxSide});
}

class PlatformImportBackend implements ImportBackend {
  const PlatformImportBackend();

  static const _channel = MethodChannel('com.threedotz.scanner/pdf');

  @override
  Future<OpenPdf> openPdf(String path, {String? password}) async {
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('open', {
        'path': path,
        'password': ?password,
      });
      return _PlatformPdf(r!['handle']! as int, r['pageCount']! as int);
    } on PlatformException catch (e) {
      throw PdfOpenException(switch (e.code) {
        'password_required' => PdfOpenFailure.passwordRequired,
        'wrong_password' => PdfOpenFailure.wrongPassword,
        'password_unsupported' => PdfOpenFailure.passwordUnsupported,
        _ => PdfOpenFailure.unreadable,
      });
    } on MissingPluginException {
      throw const PdfOpenException(PdfOpenFailure.unreadable);
    }
  }

  @override
  Future<Uint8List> decodeImage(String path, {required int maxSide}) async {
    try {
      final bytes = await _channel.invokeMethod<Uint8List>('decodeImage', {
        'path': path,
        'maxSide': maxSide,
      });
      if (bytes == null) throw const ImportRenderException('decode_failed');
      return bytes;
    } on PlatformException catch (e) {
      throw ImportRenderException(e.code);
    } on MissingPluginException {
      throw const ImportRenderException('unavailable');
    }
  }
}

class _PlatformPdf implements OpenPdf {
  _PlatformPdf(this._handle, this.pageCount);
  final int _handle;

  @override
  final int pageCount;

  @override
  Future<Uint8List> renderPage(int index, {required int maxSide}) async {
    try {
      final bytes = await PlatformImportBackend._channel
          .invokeMethod<Uint8List>('render', {
            'handle': _handle,
            'index': index,
            'maxSide': maxSide,
          });
      if (bytes == null) throw const ImportRenderException('render_failed');
      return bytes;
    } on PlatformException catch (e) {
      throw ImportRenderException(e.code);
    }
  }

  @override
  Future<void> close() => PlatformImportBackend._channel.invokeMethod<void>(
    'close',
    {'handle': _handle},
  );
}
