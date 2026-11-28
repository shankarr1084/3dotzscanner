import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Licences of native components that Flutter's licence page can't find on
/// its own (it lists Dart packages automatically). Shown in Settings →
/// Open-source licences.
void registerNativeLicenses() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'SQLCipher',
    ], await rootBundle.loadString('assets/licenses/SQLCIPHER.txt'));
    // Linked into SQLCipher on Android.
    yield LicenseEntryWithLineBreaks(const [
      'OpenSSL',
    ], await rootBundle.loadString('assets/licenses/OPENSSL.txt'));
    yield const LicenseEntryWithLineBreaks(
      ['Google ML Kit', 'Google Play services'],
      'Text recognition, document scanning and code scanning on Android use '
      'Google ML Kit and Google Play services, subject to the Google APIs '
      'Terms of Service (https://developers.google.com/terms) and the ML '
      'Kit terms (https://developers.google.com/ml-kit/terms).',
    );
  });
}
