import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/core/logging/error_log.dart';
import 'package:scanner/core/logging/startup_failed_app.dart';

const _device = DeviceInfo(
  appVersion: '1.0.0 (1)',
  model: 'Google Pixel 8',
  os: 'Android 16 (API 36)',
);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('error_log_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<ErrorLog> open() => ErrorLog.open(dir, appVersion: '1.0.0 (1)');

  test('records errors and keeps them across restarts', () async {
    final log = await open();
    log.record(StateError('boom'), StackTrace.current, context: 'startup');
    await log.flush();
    expect(log.count.value, 1);

    final again = await open();
    expect(again.entries.single.type, 'StateError');
    expect(again.entries.single.context, 'startup');
    expect(again.entries.single.message, contains('boom'));
    expect(again.entries.single.stack, contains('error_log_test.dart'));
  });

  test('folds repeats and keeps only the newest entries', () async {
    final log = await open();
    final stack = StackTrace.current;
    for (var i = 0; i < 3; i++) {
      log.record(StateError('same'), stack, context: 'flutter');
    }
    expect(log.entries.single.count, 3);

    for (var i = 0; i < ErrorLog.maxEntries + 10; i++) {
      log.record(
        StateError('e$i'),
        StackTrace.fromString('#0 f$i'),
        context: 'x',
      );
    }
    expect(log.entries, hasLength(ErrorLog.maxEntries));
    expect(log.entries.last.message, contains('e${ErrorLog.maxEntries + 9}'));
    await log.flush();
  });

  test('bursts are written once and the file stays small', () async {
    final log = await open();
    final file = File('${dir.path}/${ErrorLog.fileName}');
    final hugeStack = StackTrace.fromString(
      List.generate(200, (i) => '#$i ${'x' * 300}').join('\n'),
    );
    for (var i = 0; i < 500; i++) {
      log.record(StateError('e$i ${'y' * 2000}'), hugeStack, context: 'x$i');
    }
    // Nothing written yet: the burst is stored together.
    expect(file.existsSync(), isFalse);
    await log.flush();
    expect(log.entries, hasLength(ErrorLog.maxEntries));
    expect(file.lengthSync(), lessThan(300 * 1024));
  });

  test('redacts quoted text and file paths', () {
    expect(
      ErrorLog.redact(
        "FileSystemException: Cannot open file, path = "
        "'/data/user/0/app/files/Bank statement.pdf' (OS Error)",
      ),
      'FileSystemException: Cannot open file, path = "…" (OS Error)',
    );
    expect(
      ErrorLog.redact('Failed at /var/mobile/Containers/Data/x/y.jpg now'),
      'Failed at <path> now',
    );
    expect(ErrorLog.redact('Empty key'), 'Empty key');
    expect(ErrorLog.redact('x' * 1000), hasLength(301));
  });

  test('keeps no text from FormatException', () async {
    final log = await open();
    log.record(
      const FormatException('Unexpected', 'secret document text'),
      null,
      context: 'import',
    );
    expect(log.entries.single.message, isEmpty);
    expect(await log.report(device: _device), isNot(contains('secret')));
  });

  test('imports Android crashes recorded natively', () async {
    File('${dir.path}/${ErrorLog.nativeCrashFileName}').writeAsStringSync(
      '${jsonEncode({'t': 1700000000000, 'type': 'java.lang.IllegalStateException', 'msg': "Bad state in '/data/x/y'", 'stack': 'java.lang.IllegalStateException\n\tat a.b(c:1)'})}\n',
    );
    final log = await open();
    final e = log.entries.single;
    expect(e.context, 'android-crash');
    expect(e.type, 'java.lang.IllegalStateException');
    expect(e.message, 'Bad state in "…"');
    expect(
      File('${dir.path}/${ErrorLog.nativeCrashFileName}').existsSync(),
      isFalse,
    );
  });

  test('a broken log file is replaced, not fatal', () async {
    File('${dir.path}/${ErrorLog.fileName}').writeAsStringSync('{not json');
    final log = await open();
    expect(log.entries, isEmpty);
  });

  test('report lists device details and entries, newest first', () async {
    final log = await open();
    log.record(
      StateError('alpha'),
      StackTrace.fromString('#0 a'),
      context: 'a',
    );
    log.record(
      ArgumentError('beta'),
      StackTrace.fromString('#0 b'),
      context: 'b',
    );
    final report = await log.report(
      device: _device,
      now: DateTime.utc(2026, 12, 5, 21),
    );
    expect(report, contains('App: 1.0.0 (1)'));
    expect(report, contains('Device: Google Pixel 8'));
    expect(report, contains('System: Android 16 (API 36)'));
    expect(report, contains('Created: 2026-12-05 21:00:00 UTC'));
    expect(report.indexOf('beta'), lessThan(report.indexOf('alpha')));
  });

  test('clear empties the log and its file', () async {
    final log = await open();
    log.record(StateError('x'), null, context: 'a');
    await log.clear();
    expect(log.count.value, 0);
    expect((await open()).entries, isEmpty);
  });

  testWidgets('startup failure screen offers report and retry', (tester) async {
    var retried = 0;
    await tester.pumpWidget(
      StartupFailedApp(log: ErrorLog.memory(), onRetry: () async => retried++),
    );
    expect(find.text('3dotz Scanner could not start'), findsOneWidget);
    expect(find.text('Share error report'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    expect(retried, 1);
  });
}
