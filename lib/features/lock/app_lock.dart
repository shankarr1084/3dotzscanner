import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/settings_repository.dart';
import 'authenticator.dart';

/// Auto-lock delays offered in settings.
const lockTimeouts = <Duration>[
  Duration.zero,
  Duration(seconds: 30),
  Duration(minutes: 1),
  Duration(minutes: 5),
];

class AppLockState {
  const AppLockState({
    required this.supported,
    required this.enabled,
    required this.timeout,
    required this.locked,
  });

  final bool supported;
  final bool enabled;
  final Duration timeout;
  final bool locked;

  AppLockState copyWith({bool? enabled, Duration? timeout, bool? locked}) =>
      AppLockState(
        supported: supported,
        enabled: enabled ?? this.enabled,
        timeout: timeout ?? this.timeout,
        locked: locked ?? this.locked,
      );
}

/// Locks the UI at startup and after the app has been in the background for
/// longer than the configured timeout. The lock covers the navigation stack
/// instead of replacing it, so an in-progress edit survives unlocking.
class AppLockController {
  AppLockController({
    required Authenticator authenticator,
    required SettingsRepository settings,
    required AppLockState initial,
    DateTime Function()? clock,
  }) : _auth = authenticator,
       _settings = settings,
       _now = clock ?? DateTime.now,
       _state = initial;

  static const _kEnabled = 'lock.enabled';
  static const _kTimeout = 'lock.timeout_seconds';
  static const defaultTimeout = Duration(seconds: 30);

  final Authenticator _auth;
  final SettingsRepository _settings;
  final DateTime Function() _now;
  final _changes = StreamController<AppLockState>.broadcast();

  AppLockState _state;
  DateTime? _backgroundedAt;
  int _suspended = 0;
  bool _authInProgress = false;

  AppLockState get state => _state;
  Stream<AppLockState> get changes => _changes.stream;

  /// Reads settings; the lock is on by default wherever the device supports
  /// it, and the app starts locked.
  static Future<AppLockController> load({
    required Authenticator authenticator,
    required SettingsRepository settings,
    DateTime Function()? clock,
  }) async {
    final supported = await authenticator.isSupported();
    final enabled = supported && (await settings.readBool(_kEnabled) ?? true);
    final seconds = await settings.readInt(_kTimeout);
    return AppLockController(
      authenticator: authenticator,
      settings: settings,
      clock: clock,
      initial: AppLockState(
        supported: supported,
        enabled: enabled,
        timeout: seconds == null
            ? defaultTimeout
            : Duration(seconds: seconds.clamp(0, 3600)),
        locked: enabled,
      ),
    );
  }

  Future<AuthOutcome> unlock() async {
    if (!_state.locked) return AuthOutcome.success;
    final outcome = await _authenticate('Unlock your encrypted documents');
    if (outcome == AuthOutcome.success) _set(_state.copyWith(locked: false));
    return outcome;
  }

  /// The system prompt makes the app briefly inactive; that must not count
  /// as leaving the app, or "lock immediately" would relock right away.
  Future<AuthOutcome> _authenticate(String reason) async {
    if (_authInProgress) return AuthOutcome.failed;
    _authInProgress = true;
    try {
      return await _auth.authenticate(reason);
    } finally {
      _authInProgress = false;
      _backgroundedAt = null;
    }
  }

  /// Turning the lock on or off requires authenticating first, so someone
  /// holding an unlocked phone can't silently disable it.
  Future<bool> setEnabled(bool enabled) async {
    if (!_state.supported || enabled == _state.enabled) return false;
    final outcome = await _authenticate(
      enabled ? 'Turn on app lock' : 'Turn off app lock',
    );
    if (outcome != AuthOutcome.success) return false;
    await _settings.write(_kEnabled, '$enabled');
    _set(_state.copyWith(enabled: enabled));
    return true;
  }

  Future<void> setTimeout(Duration timeout) async {
    await _settings.write(_kTimeout, '${timeout.inSeconds}');
    _set(_state.copyWith(timeout: timeout));
  }

  /// Runs [action] (native scanner, share sheet) without locking when it
  /// sends the app to the background.
  Future<T> whileSuspended<T>(Future<T> Function() action) async {
    _suspended++;
    try {
      return await action();
    } finally {
      _suspended--;
      _backgroundedAt = null;
    }
  }

  void onBackground() {
    if (_suspended > 0 || _authInProgress) return;
    _backgroundedAt ??= _now();
  }

  void onResume() {
    final since = _backgroundedAt;
    _backgroundedAt = null;
    if (since == null || !_state.enabled || _state.locked) return;
    if (_now().difference(since) >= _state.timeout) {
      _set(_state.copyWith(locked: true));
    }
  }

  void _set(AppLockState s) {
    _state = s;
    _changes.add(s);
  }

  void dispose() => unawaited(_changes.close());
}

final appLockProvider = Provider<AppLockController>(
  (ref) => throw UnimplementedError('overridden in bootstrap'),
);

final appLockStateProvider = StreamProvider<AppLockState>((ref) async* {
  final controller = ref.watch(appLockProvider);
  yield controller.state;
  yield* controller.changes;
});
