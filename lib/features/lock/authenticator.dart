import 'package:local_auth/local_auth.dart';

import '../../core/logging/safe_logger.dart';

enum AuthOutcome { success, failed, unavailable }

/// Device-owner authentication (biometrics with passcode fallback).
abstract interface class Authenticator {
  /// True if the device has a passcode or biometrics, so a lock is possible.
  Future<bool> isSupported();
  Future<AuthOutcome> authenticate(String reason);
}

class LocalAuthAuthenticator implements Authenticator {
  LocalAuthAuthenticator([LocalAuthentication? auth])
    : _auth = auth ?? LocalAuthentication();

  final LocalAuthentication _auth;

  @override
  Future<bool> isSupported() async {
    try {
      return await _auth.isDeviceSupported();
    } on Exception catch (e) {
      SafeLogger.event('auth_support_check_failed', errorType: e);
      return false;
    }
  }

  @override
  Future<AuthOutcome> authenticate(String reason) async {
    try {
      // biometricOnly: false keeps the device passcode as a fallback, so a
      // failed fingerprint/face reader never locks the user out.
      final ok = await _auth.authenticate(localizedReason: reason);
      return ok ? AuthOutcome.success : AuthOutcome.failed;
    } on LocalAuthException catch (e) {
      SafeLogger.event('auth_error_${e.code.name}');
      return switch (e.code) {
        LocalAuthExceptionCode.noCredentialsSet ||
        LocalAuthExceptionCode.noBiometricHardware ||
        LocalAuthExceptionCode.uiUnavailable => AuthOutcome.unavailable,
        _ => AuthOutcome.failed,
      };
    }
  }
}
