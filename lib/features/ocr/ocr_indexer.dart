import 'dart:async';

import '../../core/logging/safe_logger.dart';
import '../../data/document_store.dart';
import 'ocr_engine.dart';

/// Recognises text for every page that doesn't have it yet, one page at a
/// time, whenever the number of pending pages changes (new scans, pages from
/// before OCR existed). Runs entirely on the device.
class OcrIndexer {
  OcrIndexer({required DocumentStore store, required OcrEngine engine})
    : _store = store,
      _engine = engine;

  final DocumentStore _store;
  final OcrEngine _engine;
  StreamSubscription<int>? _sub;
  Future<void>? _running;
  bool _again = false;
  bool _engineUnavailable = false;

  /// The chosen language's model is still being installed (Android Play
  /// services). Pages stay pending until [resume].
  bool _waitingForModel = false;

  /// Completes when the current batch (if any) is done. For tests.
  Future<void> get idle async {
    while (_running != null) {
      await _running;
    }
  }

  void start() {
    _sub ??= _store.watchPendingOcrCount().listen((pending) {
      if (pending > 0) _kick();
    });
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    await idle;
  }

  /// Try again after a model download or a language change, or if the
  /// engine was unavailable earlier (pages would otherwise stay "being
  /// recognised" until the app restarts). Cheap when there's nothing to do;
  /// call on app resume.
  void resume() {
    if (!_waitingForModel && !_engineUnavailable) return;
    _waitingForModel = false;
    _engineUnavailable = false;
    _kick();
  }

  void _kick() {
    if (_engineUnavailable || _waitingForModel) return;
    if (_running != null) {
      _again = true;
      return;
    }
    _running = _drain().whenComplete(() {
      _running = null;
      if (_again) {
        _again = false;
        _kick();
      }
    });
  }

  Future<void> _drain() async {
    while (_sub != null) {
      final batch = await _store.pendingOcrPages();
      if (batch.isEmpty) return;
      for (final pageId in batch) {
        if (_sub == null) return;
        try {
          final image = await _store.readPage(pageId);
          final result = await _engine.recognize(image);
          image.fillRange(0, image.length, 0);
          await _store.saveOcr(pageId, result);
        } on OcrException catch (e) {
          if (e.code == 'model_unavailable') {
            _waitingForModel = true;
            return;
          }
          if (e.code == 'unavailable') {
            // No native engine (e.g. tests, unsupported platform): leave
            // pages pending instead of marking them all failed.
            _engineUnavailable = true;
            return;
          }
          SafeLogger.event('ocr_failed_${e.code}');
          await _store.markOcrFailed(pageId);
        } on Exception catch (e) {
          SafeLogger.event('ocr_failed', errorType: e);
          await _store.markOcrFailed(pageId);
        }
      }
    }
  }
}
