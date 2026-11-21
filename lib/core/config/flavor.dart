enum Flavor {
  iosAppStore(appId: 'com.threedotz.scanner'),
  androidPlayStore(appId: 'com.threedotz.scanner');

  const Flavor({required this.appId});
  final String appId;
}

/// Set once from the flavor-specific entrypoint (main_ios_appstore.dart /
/// main_android_playstore.dart).
class AppConfig {
  AppConfig._(this.flavor);
  static late final AppConfig instance;

  final Flavor flavor;

  static void init(Flavor flavor) => instance = AppConfig._(flavor);
}
