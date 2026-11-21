import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'core/config/flavor.dart';
import 'core/security/aes_gcm_encryption_service.dart';
import 'core/security/key_wrapper.dart';
import 'core/security/lifecycle_guard.dart';
import 'core/security/secure_key_store.dart';
import 'core/security/secure_window.dart';
import 'data/document_repository.dart';
import 'features/share/share_service.dart';

/// Composition root. Moves to Riverpod providers in the UI iteration.
class AppServices {
  AppServices({required this.documents, required this.share});
  final DocumentRepository documents;
  final ShareService share;
}

Future<void> bootstrap(Flavor flavor) async {
  WidgetsFlutterBinding.ensureInitialized();
  AppConfig.init(flavor);

  final support = await getApplicationSupportDirectory();
  final cache = await getTemporaryDirectory();
  final docsDir = Directory('${support.path}/documents');

  late final DocumentRepository documents;
  final keyStore = SecureKeyStore(hasEncryptedData: () => documents.hasAny());
  documents = DocumentRepository(
    root: docsDir,
    encryption: AesGcmEncryptionService(SoftwareKeyWrapper(keyStore)),
  );
  final share = ShareService(
    repository: documents,
    tempDir: Directory('${cache.path}/share_tmp'),
    platformShareDirs: [
      if (Platform.isAndroid) Directory('${cache.path}/share_plus'),
    ],
  );
  await share.purge(); // leftovers from a crash or kill mid-share

  await const SecureWindow().enable();
  LifecycleGuard()
    ..onBackground(keyStore.clearMemory)
    ..onResume(() => unawaited(share.onAppResumed()))
    ..attach();

  runApp(
    ScannerApp(
      services: AppServices(documents: documents, share: share),
    ),
  );
}
