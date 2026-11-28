import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/app.dart';
import 'package:scanner/app/providers.dart';
import 'package:scanner/core/files/file_picker.dart';
import 'package:scanner/data/document_store.dart';
import 'package:scanner/features/import/incoming_files_listener.dart';
import 'package:scanner/features/lock/app_lock.dart';
import 'package:scanner/features/lock/authenticator.dart';

import '../../app_test.dart' show MemorySettings;
import '../lock/app_lock_test.dart' show FakeAuth;

class FakeIncoming implements IncomingFiles {
  FakeIncoming(this.files);
  List<PickedFile> files;
  int takes = 0;

  @override
  void Function()? onAvailable;

  @override
  Future<List<PickedFile>> take() async {
    takes++;
    final out = files;
    files = [];
    return out;
  }
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('incoming_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  PickedFile file(String name) =>
      PickedFile(File('${dir.path}/$name')..writeAsStringSync('x'), name);

  testWidgets('shared files wait for unlock, then offer to import', (
    tester,
  ) async {
    final auth = FakeAuth()..next = AuthOutcome.failed; // first auto-prompt
    final lock = await AppLockController.load(
      authenticator: auth,
      settings: MemorySettings(),
    );
    final a = file('Statement.pdf'), b = file('Receipt.jpg');
    final incoming = FakeIncoming([a, b]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appLockProvider.overrideWithValue(lock),
          settingsRepositoryProvider.overrideWithValue(MemorySettings()),
          documentListProvider.overrideWith(
            (ref) => Stream.value(const <DocumentSummary>[]),
          ),
          allTagsProvider.overrideWith((ref) => Stream.value(const [])),
          incomingFilesProvider.overrideWithValue(incoming),
        ],
        child: const ScannerApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Taken from the platform at once, but nothing shown while locked.
    expect(incoming.takes, 1);
    expect(find.text('3dotz Scanner is locked'), findsOneWidget);
    expect(find.text('Import 2 files?'), findsNothing);

    auth.next = AuthOutcome.success;
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.text('Import 2 files?'), findsOneWidget);
    expect(find.text('Statement.pdf, Receipt.jpg'), findsOneWidget);

    // Cancel: the private copies are deleted.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    // Real file I/O: let it finish, pumping so its callbacks run.
    for (
      var i = 0;
      i < 50 && (a.file.existsSync() || b.file.existsSync());
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(a.file.existsSync(), isFalse);
    expect(b.file.existsSync(), isFalse);

    // More files arriving later are picked up via the notification.
    incoming.files = [file('Later.pdf')];
    incoming.onAvailable!();
    for (
      var i = 0;
      i < 10 && find.text('Import file?').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
    }
    expect(find.text('Import file?'), findsOneWidget);
  });
}
