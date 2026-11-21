import 'dart:io';

import 'bootstrap.dart';
import 'core/config/flavor.dart';

/// Default entrypoint for `flutter run` during development. Release builds use
/// the flavor-specific entrypoints (see the release workflows).
Future<void> main() =>
    bootstrap(Platform.isIOS ? Flavor.iosAppStore : Flavor.androidPlayStore);
