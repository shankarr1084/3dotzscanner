import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'app/providers.dart';
import 'core/config/flavor.dart';
import 'core/licenses.dart';
import 'core/logging/safe_logger.dart';
import 'core/security/aes_gcm_encryption_service.dart';
import 'core/security/db_key.dart';
import 'core/security/key_store.dart';
import 'core/security/key_wrapper.dart';
import 'core/security/lifecycle_guard.dart';
import 'core/security/secure_key_store.dart';
import 'core/security/secure_window.dart';
import 'data/db/open_database.dart';
import 'data/document_repository.dart';
import 'data/document_store.dart';
import 'data/settings_repository.dart';
import 'features/backup/backup_service.dart';
import 'features/lock/app_lock.dart';
import 'features/lock/authenticator.dart';
import 'features/ocr/ocr_engine.dart';
import 'features/ocr/ocr_indexer.dart';
import 'features/scan/cunning_page_capture.dart';
import 'features/share/share_service.dart';
import 'features/wipe/panic_wipe.dart';
import 'features/wipe/wipe_screens.dart';

/// One-time platform setup, then the first session.
Future<void> bootstrap(Flavor flavor) async {
  WidgetsFlutterBinding.ensureInitialized();
  AppConfig.init(flavor);
  registerNativeLicenses();
  await const SecureWindow().enable();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  await _startSession();
}

/// Composition root: builds the services and hands them to Riverpod. Runs
/// again after "Erase all data", with fresh keys and an empty database.
Future<void> _startSession() async {
  final support = await getApplicationSupportDirectory();
  final cache = await getTemporaryDirectory();
  final docsDir = Directory('${support.path}/documents');
  final dbFile = File('${support.path}/index.db');

  late final DocumentRepository documents;
  final keyStore = SecureKeyStore(
    // Either one existing means a key was created before; never silently
    // replace it (see SecureKeyStore).
    hasEncryptedData: () async =>
        await dbFile.exists() || await documents.hasAny(),
  );
  documents = DocumentRepository(
    root: docsDir,
    encryption: AesGcmEncryptionService(SoftwareKeyWrapper(keyStore)),
  );

  PanicWipe wiper({Future<void> Function()? closeSession}) => PanicWipe(
    keyStore: keyStore,
    marker: const SecureMarkerStore(),
    dataDirs: [support, cache],
    closeSession: closeSession,
  );
  Future<void> afterWipe() async {
    PaintingBinding.instance.imageCache.clear();
    runApp(const WipedApp(onStartAgain: _startSession));
  }

  // An "Erase all data" that was interrupted (app killed) finishes first.
  await wiper().finishPending();

  final Uint8List dbKey;
  try {
    dbKey = await DbKeyDerivation(keyStore).deriveKey();
  } on KeyUnavailableException {
    SafeLogger.event('startup_key_unavailable');
    runApp(
      KeyUnavailableApp(
        onErase: () async {
          await wiper().wipe();
          await afterWipe();
        },
      ),
    );
    return;
  }
  final db = openEncryptedDatabase(dbFile, dbKey);
  dbKey.fillRange(0, dbKey.length, 0);

  final store = DocumentStore(db: db, blobs: documents);
  final share = ShareService(
    repository: documents,
    tempDir: Directory('${cache.path}/share_tmp'),
    platformShareDirs: [
      if (Platform.isAndroid) Directory('${cache.path}/share_plus'),
    ],
  );
  await share.purge(); // leftovers from a crash or kill mid-share
  await _purgePickedCopies(cache); // files picked for import/restore
  await store.sweepOrphans(); // pages from an interrupted scan
  await store.purgeExpiredTrash(); // recycle bin entries older than 30 days

  // Recognises text for new pages (and pages from before OCR existed) in
  // the background, on the device.
  final settings = SettingsRepository(db);
  final ocrLanguage = ValueNotifier(
    OcrLanguage.byName(await settings.read(SettingKeys.ocrLanguage)),
  );
  final indexer = OcrIndexer(
    store: store,
    engine: PlatformOcrEngine(language: () => ocrLanguage.value),
  )..start();

  final lock = await AppLockController.load(
    authenticator: LocalAuthAuthenticator(),
    settings: settings,
  );

  final guard = LifecycleGuard()
    ..onBackground(keyStore.clearMemory)
    ..onBackground(lock.onBackground)
    // Decoded page images stay in Flutter's image cache otherwise.
    ..onBackground(PaintingBinding.instance.imageCache.clear)
    ..onResume(lock.onResume)
    // A language model may have finished downloading meanwhile.
    ..onResume(indexer.resume)
    ..onResume(() => unawaited(share.onAppResumed()))
    ..attach();

  final eraseAll = wiper(
    closeSession: () async {
      guard.detach();
      await indexer.stop();
      share.dispose();
      lock.dispose();
      await db.close();
    },
  );

  runApp(
    ProviderScope(
      // Decryption failures don't fix themselves; don't retry them.
      retry: (_, _) => null,
      overrides: [
        documentRepositoryProvider.overrideWithValue(documents),
        documentStoreProvider.overrideWithValue(store),
        shareServiceProvider.overrideWithValue(share),
        settingsRepositoryProvider.overrideWithValue(settings),
        backupServiceProvider.overrideWithValue(
          BackupService(store: store, blobs: documents, settings: settings),
        ),
        eraseAllDataProvider.overrideWithValue(() async {
          await eraseAll.wipe();
          await afterWipe();
        }),
        cameraCaptureProvider.overrideWithValue(CunningPageCapture.camera()),
        galleryCaptureProvider.overrideWithValue(CunningPageCapture.gallery()),
        appLockProvider.overrideWithValue(lock),
        ocrLanguageProvider.overrideWithValue(ocrLanguage),
        ocrIndexerProvider.overrideWithValue(indexer),
      ],
      child: const ScannerApp(),
    ),
  );
}

/// The system picker hands the app private copies of picked files (PDFs and
/// images to import, backups to restore). They are deleted after use; this
/// catches copies left by a crash or kill: Android `<cache>/picked`, iOS
/// `tmp/<bundle id>-Inbox` and `tmp/incoming`. (Android's shared-file copies
/// in `<cache>/incoming` are cleared natively at process start.)
Future<void> _purgePickedCopies(Directory cache) async {
  try {
    final dirs = [
      Directory('${cache.path}/picked'),
      if (Platform.isIOS) ...[
        ...Directory.systemTemp.listSync().whereType<Directory>().where(
          (d) => d.path.endsWith('-Inbox'),
        ),
        // Shared files moved out of Documents/Inbox but not imported (the
        // Inbox itself is drained by IncomingFiles after startup).
        Directory('${Directory.systemTemp.path}/incoming'),
      ],
    ];
    for (final d in dirs) {
      if (await d.exists()) await d.delete(recursive: true);
    }
  } on FileSystemException catch (e) {
    SafeLogger.event('picked_cleanup_failed', errorType: e);
  }
}
