import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// App version, phone model and system version for error reports, from the
/// native side (`com.threedotz.scanner/diagnostics`).
class DeviceInfo {
  const DeviceInfo({
    required this.appVersion,
    required this.model,
    required this.os,
  });

  final String appVersion;
  final String model;
  final String os;

  static const _channel = MethodChannel('com.threedotz.scanner/diagnostics');

  static Future<DeviceInfo> load() async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('info');
      if (m != null) {
        return DeviceInfo(
          appVersion: '${m['appVersion'] ?? '?'}',
          model: '${m['model'] ?? '?'}',
          os: '${m['os'] ?? '?'}',
        );
      }
    } on Exception {
      // Tests and unsupported platforms.
    }
    return DeviceInfo(
      appVersion: '?',
      model: '?',
      os: '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    );
  }
}

/// One recorded error. Contains no document content: the message is
/// redacted ([ErrorLog.redact]) and the stack trace lists code locations.
class ErrorEntry {
  ErrorEntry({
    required this.time,
    required this.context,
    required this.type,
    required this.message,
    required this.stack,
    required this.appVersion,
    this.count = 1,
  });

  factory ErrorEntry.fromJson(Map<String, Object?> j) => ErrorEntry(
    time: DateTime.fromMillisecondsSinceEpoch(
      (j['t'] as num?)?.toInt() ?? 0,
      isUtc: true,
    ),
    context: j['c'] as String? ?? '?',
    type: j['type'] as String? ?? '?',
    message: j['msg'] as String? ?? '',
    stack: j['stack'] as String? ?? '',
    appVersion: j['v'] as String? ?? '?',
    count: (j['n'] as num?)?.toInt() ?? 1,
  );

  DateTime time;
  final String context;
  final String type;
  final String message;
  final String stack;
  final String appVersion;

  /// How often this error happened in a row (repeats are folded).
  int count;

  String get _signature =>
      '$context|$type|${stack.split('\n').firstOrNull ?? ''}';

  Map<String, Object?> toJson() => {
    't': time.millisecondsSinceEpoch,
    'c': context,
    'type': type,
    'msg': message,
    'stack': stack,
    'v': appVersion,
    'n': count,
  };
}

/// The on-phone error log: the last [maxEntries] errors, kept in a small
/// file in the app's private storage so they survive a restart, and shared
/// only when the user taps "Share error report". Nothing is sent anywhere.
///
/// Not encrypted on purpose: it must be readable when startup fails before
/// the encryption key is available, and it holds no document content.
class ErrorLog {
  ErrorLog._(this._file, this._appVersion);

  /// A log that keeps entries in memory only (tests, or if the private
  /// storage can't be found).
  ErrorLog.memory() : this._(null, '?');

  // Size limits: at most [maxEntries] entries of at most ~4.5 KB each, so
  // the file never exceeds about 0.25 MB however often errors happen.
  static const maxEntries = 50;
  static const _maxStackLines = 30;
  static const _maxStackChars = 4000;
  static const _maxMessage = 300;

  /// Errors that come in bursts are written to storage together, at most
  /// once per [writeDelay], instead of rewriting the file for each one.
  static const writeDelay = Duration(seconds: 2);
  static const fileName = 'error_log.jsonl';

  /// Written by the Android crash recorder (MainActivity) when Kotlin code
  /// crashes the app; folded into the log at the next start.
  static const nativeCrashFileName = 'native_crash.jsonl';

  final File? _file;
  final String _appVersion;
  final List<ErrorEntry> _entries = [];
  Future<void> _writes = Future.value();
  Timer? _writeTimer;

  /// Number of recorded errors, for the Settings entry.
  final ValueNotifier<int> count = ValueNotifier(0);

  List<ErrorEntry> get entries => List.unmodifiable(_entries);

  /// Opens the log in [dir] (the app support directory). Never throws: a
  /// broken log file is replaced by an empty one.
  static Future<ErrorLog> open(Directory dir, {String? appVersion}) async {
    final log = ErrorLog._(
      File('${dir.path}/$fileName'),
      appVersion ?? (await DeviceInfo.load()).appVersion,
    );
    try {
      if (await log._file!.exists()) {
        for (final line in await log._file.readAsLines()) {
          if (line.trim().isEmpty) continue;
          log._entries.add(
            ErrorEntry.fromJson(jsonDecode(line) as Map<String, Object?>),
          );
        }
      }
    } on Object catch (e) {
      _debug('error_log_unreadable', e);
      log._entries.clear();
    }
    await log._importNativeCrashes(File('${dir.path}/$nativeCrashFileName'));
    log.count.value = log._entries.length;
    return log;
  }

  Future<void> _importNativeCrashes(File file) async {
    try {
      if (!await file.exists()) return;
      for (final line in await file.readAsLines()) {
        if (line.trim().isEmpty) continue;
        final j = jsonDecode(line) as Map<String, Object?>;
        _add(
          ErrorEntry(
            time: DateTime.fromMillisecondsSinceEpoch(
              (j['t'] as num?)?.toInt() ?? 0,
              isUtc: true,
            ),
            context: 'android-crash',
            type: j['type'] as String? ?? '?',
            message: redact(j['msg'] as String? ?? ''),
            stack: _trimStack(j['stack'] as String? ?? ''),
            appVersion: _appVersion,
          ),
        );
      }
      await file.delete();
      await flush();
    } on Object catch (e) {
      _debug('native_crash_unreadable', e);
      try {
        await file.delete();
      } on Object {
        // Nothing more to do.
      }
    }
  }

  /// Records [error]. [context] says where it was caught (`startup`,
  /// `flutter`, `platform`, …). Repeats of the newest entry are folded.
  void record(Object error, StackTrace? stack, {required String context}) {
    _debug('error_recorded_$context', error);
    _add(
      ErrorEntry(
        time: DateTime.now().toUtc(),
        context: context,
        type: error.runtimeType.toString(),
        // FormatException carries the text it failed to parse.
        message: error is FormatException ? '' : redact(error.toString()),
        stack: _trimStack(stack?.toString() ?? ''),
        appVersion: _appVersion,
      ),
    );
    if (_file != null) {
      _writeTimer ??= Timer(writeDelay, () {
        _writeTimer = null;
        _writeNow();
      });
    }
  }

  void _add(ErrorEntry e) {
    final last = _entries.lastOrNull;
    if (last != null && last._signature == e._signature) {
      last
        ..count += e.count
        ..time = e.time;
    } else {
      _entries.add(e);
      if (_entries.length > maxEntries) {
        _entries.removeRange(0, _entries.length - maxEntries);
      }
    }
    count.value = _entries.length;
  }

  Future<void> clear() async {
    _entries.clear();
    count.value = 0;
    _writeTimer?.cancel();
    _writeTimer = null;
    _writeNow();
    await _writes;
  }

  /// Writes pending entries now and waits until they are stored (after a
  /// startup failure, before sharing a report, in tests).
  Future<void> flush() {
    if (_writeTimer != null) {
      _writeTimer!.cancel();
      _writeTimer = null;
      _writeNow();
    }
    return _writes;
  }

  void _writeNow() {
    final file = _file;
    if (file == null) return;
    final text = _entries.map((e) => '${jsonEncode(e.toJson())}\n').join();
    _writes = _writes.then((_) async {
      try {
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(file.path);
      } on Object catch (e) {
        _debug('error_log_write_failed', e);
      }
    });
  }

  /// The report the user shares: device details and every entry, newest
  /// first.
  Future<String> report({DeviceInfo? device, DateTime? now}) async {
    final d = device ?? await DeviceInfo.load();
    final b = StringBuffer()
      ..writeln('3dotz Scanner error report')
      ..writeln('App: ${d.appVersion}')
      ..writeln('Device: ${d.model}')
      ..writeln('System: ${d.os}')
      ..writeln('Created: ${_time(now ?? DateTime.now().toUtc())}')
      ..writeln('Errors: ${_entries.length} (newest first)')
      ..writeln('Contains no document content, file names or passwords.');
    var i = 1;
    for (final e in _entries.reversed) {
      b
        ..writeln()
        ..writeln(
          '#${i++} ${_time(e.time)} · ${e.context} · ${e.type}'
          '${e.count > 1 ? ' ×${e.count}' : ''} · app ${e.appVersion}',
        );
      if (e.message.isNotEmpty) b.writeln(e.message);
      if (e.stack.isNotEmpty) b.writeln(e.stack);
    }
    return b.toString();
  }

  static String _time(DateTime t) {
    final u = t.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${u.year}-${two(u.month)}-${two(u.day)} '
        '${two(u.hour)}:${two(u.minute)}:${two(u.second)} UTC';
  }

  static String _trimStack(String stack) {
    final lines = stack.trimRight().split('\n');
    var out = lines.length <= _maxStackLines
        ? lines.join('\n')
        : [
            ...lines.take(_maxStackLines),
            '… ${lines.length - _maxStackLines} more lines',
          ].join('\n');
    if (out.length > _maxStackChars) {
      out = '${out.substring(0, _maxStackChars)}\n…';
    }
    return out;
  }

  static final _quoted = RegExp(r'''(["'])(?:(?!\1).)*\1''');
  static final _path = RegExp(r'(?:[A-Za-z]:)?(?:[/\\][^\s/\\:,;)\]]+){2,}');

  /// Removes what could identify a user's files or text from an error
  /// message: anything in quotes and file paths. Caps the length.
  static String redact(String message) {
    var out = message
        .replaceAll(_quoted, '"…"')
        .replaceAll(_path, '<path>')
        .trim();
    if (out.length > _maxMessage) out = '${out.substring(0, _maxMessage)}…';
    return out;
  }

  /// Console only: the log's own problems must not be recorded in the log
  /// (a failing write would otherwise schedule another write, forever).
  static void _debug(String name, Object error) {
    if (kDebugMode) debugPrint('[scanner] $name (${error.runtimeType})');
  }
}
