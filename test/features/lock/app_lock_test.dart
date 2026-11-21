import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/data/db/app_database.dart';
import 'package:scanner/data/db/open_database.dart';
import 'package:scanner/data/settings_repository.dart';
import 'package:scanner/features/lock/app_lock.dart';
import 'package:scanner/features/lock/authenticator.dart';

class FakeAuth implements Authenticator {
  FakeAuth({this.supported = true});
  bool supported;
  AuthOutcome next = AuthOutcome.success;
  int prompts = 0;
  void Function()? onPrompt;

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<AuthOutcome> authenticate(String reason) async {
    prompts++;
    onPrompt?.call();
    return next;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  late SettingsRepository settings;
  late FakeAuth auth;
  var now = DateTime(2026);

  setUp(() {
    db = openInMemoryDatabase(List.filled(32, 1));
    settings = SettingsRepository(db);
    auth = FakeAuth();
    now = DateTime(2026);
  });
  tearDown(() => db.close());

  Future<AppLockController> load() => AppLockController.load(
    authenticator: auth,
    settings: settings,
    clock: () => now,
  );

  test('starts locked by default when supported', () async {
    final lock = await load();
    expect(lock.state.enabled, isTrue);
    expect(lock.state.locked, isTrue);
    expect(lock.state.timeout, AppLockController.defaultTimeout);
  });

  test('no lock when the device has no passcode', () async {
    auth.supported = false;
    final lock = await load();
    expect(lock.state.enabled, isFalse);
    expect(lock.state.locked, isFalse);
  });

  test('unlock only on successful authentication', () async {
    final lock = await load();
    auth.next = AuthOutcome.failed;
    expect(await lock.unlock(), AuthOutcome.failed);
    expect(lock.state.locked, isTrue);
    auth.next = AuthOutcome.success;
    expect(await lock.unlock(), AuthOutcome.success);
    expect(lock.state.locked, isFalse);
  });

  test('relocks after the timeout in the background, not before', () async {
    final lock = await load();
    await lock.unlock();

    lock.onBackground();
    now = now.add(const Duration(seconds: 10));
    lock.onResume();
    expect(lock.state.locked, isFalse);

    lock.onBackground();
    now = now.add(const Duration(seconds: 30));
    lock.onResume();
    expect(lock.state.locked, isTrue);
  });

  test('does not lock while suspended (native scanner, share sheet)', () async {
    final lock = await load();
    await lock.unlock();
    await lock.whileSuspended(() async {
      lock.onBackground();
      now = now.add(const Duration(minutes: 10));
      lock.onResume();
    });
    expect(lock.state.locked, isFalse);
  });

  test('changing the setting requires authentication and persists', () async {
    final lock = await load();
    await lock.unlock();
    auth.next = AuthOutcome.failed;
    expect(await lock.setEnabled(false), isFalse);
    expect(lock.state.enabled, isTrue);

    auth.next = AuthOutcome.success;
    expect(await lock.setEnabled(false), isTrue);
    await lock.setTimeout(const Duration(minutes: 5));

    final reloaded = await load();
    expect(reloaded.state.enabled, isFalse);
    expect(reloaded.state.locked, isFalse);
    expect(reloaded.state.timeout, const Duration(minutes: 5));
  });

  test('the auth prompt itself does not relock with "immediately"', () async {
    final lock = await load();
    await lock.unlock();
    await lock.setTimeout(Duration.zero);
    expect(await lock.setEnabled(false), isTrue);

    auth.onPrompt = lock.onBackground; // system prompt: app goes inactive
    expect(await lock.setEnabled(true), isTrue);
    lock.onResume();
    expect(lock.state.locked, isFalse);
  });
}
