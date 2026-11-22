import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'app/providers.dart';
import 'core/config/flavor.dart';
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
import 'features/lock/app_lock.dart';
import 'features/lock/authenticator.dart';
import 'features/ocr/ocr_engine.dart';
import 'features/ocr/ocr_indexer.dart';
import 'features/scan/cunning_page_capture.dart';
import 'features/share/share_service.dart';

/// Composition root: builds the services and hands them to Riverpod.
Future<void> bootstrap(Flavor flavor) async {
  WidgetsFlutterBinding.ensureInitialized();
  AppConfig.init(flavor);
  await const SecureWindow().enable();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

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

  final Uint8List dbKey;
  try {
    dbKey = await DbKeyDerivation(keyStore).deriveKey();
  } on KeyUnavailableException {
    SafeLogger.event('startup_key_unavailable');
    runApp(const _StartupErrorApp());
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
  await store.sweepOrphans(); // pages from an interrupted scan

  // Recognises text for new pages (and pages from before OCR existed) in
  // the background, on the device.
  OcrIndexer(store: store, engine: const PlatformOcrEngine()).start();

  final settings = SettingsRepository(db);
  final lock = await AppLockController.load(
    authenticator: LocalAuthAuthenticator(),
    settings: settings,
  );

  LifecycleGuard()
    ..onBackground(keyStore.clearMemory)
    ..onBackground(lock.onBackground)
    // Decoded page images stay in Flutter's image cache otherwise.
    ..onBackground(PaintingBinding.instance.imageCache.clear)
    ..onResume(lock.onResume)
    ..onResume(() => unawaited(share.onAppResumed()))
    ..attach();

  runApp(
    ProviderScope(
      // Decryption failures don't fix themselves; don't retry them.
      retry: (_, _) => null,
      overrides: [
        documentRepositoryProvider.overrideWithValue(documents),
        documentStoreProvider.overrideWithValue(store),
        shareServiceProvider.overrideWithValue(share),
        settingsRepositoryProvider.overrideWithValue(settings),
        cameraCaptureProvider.overrideWithValue(CunningPageCapture.camera()),
        galleryCaptureProvider.overrideWithValue(CunningPageCapture.gallery()),
        appLockProvider.overrideWithValue(lock),
      ],
      child: const ScannerApp(),
    ),
  );
}

/// Shown when the master key exists but can't be read (e.g. the device was
/// restored from a backup, or the keychain is locked before first unlock).
class _StartupErrorApp extends StatelessWidget {
  const _StartupErrorApp();

  @override
  Widget build(BuildContext context) => const MaterialApp(
    home: Scaffold(
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Center(
            child: Text(
              'Your encryption key is not available. If you just restarted '
              'the device, unlock it and reopen the app.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    ),
  );
}
