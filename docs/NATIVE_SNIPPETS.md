# Native snippets (apply after `flutter create`)

The `android/` and `ios/` projects are not generated yet. From the repo root:

```
flutter create . --project-name scanner --org com.threedotz --platforms ios,android
```

Do not let it overwrite `lib/`, `test/` or `pubspec.yaml` (check `git diff` afterwards). Then apply the following.

## Android

`app/build.gradle.kts`:
```kotlin
android {
  compileSdk = 36
  defaultConfig { minSdk = 26; targetSdk = 36 }   // use the level Play currently requires
  flavorDimensions += "store"
  productFlavors {
    create("androidPlayStore") { dimension = "store"; applicationId = "com.threedotz.scanner" }
  }
  signingConfigs {
    create("release") {
      storeFile = System.getenv("ANDROID_KEYSTORE_PATH")?.let { file(it) }
      storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
      keyAlias = System.getenv("ANDROID_KEY_ALIAS")
      keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
    }
  }
  buildTypes {
    release {
      signingConfig = signingConfigs.getByName("release")
      isMinifyEnabled = true
      isShrinkResources = true
    }
  }
  packaging { jniLibs { useLegacyPackaging = false } }  // 16 KB page-size alignment
}
```

`src/main/AndroidManifest.xml`. There is **no** INTERNET permission in main; Flutter adds it only to the debug and profile manifests.
```xml
<uses-permission android:name="android.permission.CAMERA" />
<application
    android:allowBackup="false"
    android:fullBackupContent="false"
    android:dataExtractionRules="@xml/data_extraction_rules"
    android:networkSecurityConfig="@xml/network_security_config" ...>
```

`res/xml/data_extraction_rules.xml`:
```xml
<data-extraction-rules>
  <cloud-backup><exclude domain="root" /><exclude domain="file" /><exclude domain="database" /><exclude domain="sharedpref" /></cloud-backup>
  <device-transfer><exclude domain="root" /><exclude domain="file" /><exclude domain="database" /><exclude domain="sharedpref" /></device-transfer>
</data-extraction-rules>
```

`res/xml/network_security_config.xml`:
```xml
<network-security-config>
  <base-config cleartextTrafficPermitted="false" />
</network-security-config>
```

`MainActivity.kt`. Use `FlutterFragmentActivity` if `local_auth` is added.
```kotlin
class MainActivity : FlutterActivity() {
  override fun configureFlutterEngine(engine: FlutterEngine) {
    super.configureFlutterEngine(engine)
    MethodChannel(engine.dartExecutor.binaryMessenger, "com.threedotz.scanner/secure_window")
      .setMethodCallHandler { call, result ->
        if (call.method == "setSecure") {
          if (call.argument<Boolean>("enabled") == true)
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
          else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
          result.success(null)
        } else result.notImplemented()
      }
  }
}
```

## iOS

### Flavor `iosAppStore` (required: the release workflow builds with `--flavor iosAppStore`)
Flutter maps `--flavor X` to an Xcode **scheme** named `X` and build configurations named `<Config>-X`. In Xcode:
1. Project Runner → Info → Configurations: duplicate `Debug`, `Release` and `Profile` as `Debug-iosAppStore`, `Release-iosAppStore` and `Profile-iosAppStore`.
2. Product → Scheme → Manage Schemes: duplicate `Runner` as `iosAppStore` (mark it **Shared** so it gets committed). Point Run to `Debug-iosAppStore`, and Archive/Profile to `Release-iosAppStore`/`Profile-iosAppStore`.
3. Add `ios/Flutter/iosAppStore.xcconfig` and set it as the base configuration for the three new configs:
   ```
   #include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.release.xcconfig"
   #include "Generated.xcconfig"
   PRODUCT_BUNDLE_IDENTIFIER = com.threedotz.scanner
   ```
   (Use the matching `debug`/`profile` Pods include for those configs, or keep three small files.)
4. `Release-iosAppStore` signing: manual, Apple Distribution certificate, App Store provisioning profile. The profile name must equal the `IOS_PROFILE_NAME` repository variable.
5. Update `ios/Podfile`'s `project 'Runner', {...}` map so the new configs are classified as `:debug`/`:release`.

`ios/ExportOptions.plist` is committed as a template; CI fills `teamID` and the profile mapping from repository variables.

### Hardening (applied)
- `ios/Runner/PrivacyInfo.xcprivacy` is in the Runner target (Copy Bundle Resources).
- `Info.plist`: `NSCameraUsageDescription`, `NSFaceIDUsageDescription`, `UIFileSharingEnabled=false`, `LSSupportsOpeningDocumentsInPlace=false`, display name "3dotz Scanner".
  Still open: `ITSAppUsesNonExemptEncryption=false`, only if the export-compliance review confirms the exemption.
- `AppDelegate.swift` → `PrivacyCover`: covers the window while the scene is inactive (app-switcher snapshot) and while the screen is captured/mirrored. It listens to `UIScene` notifications instead of overriding `FlutterSceneDelegate` methods. The `secure_window` channel toggles it; it is on before Dart starts.
- `AppDelegate.swift` sets `isExcludedFromBackup` on `Library/Application Support` (documents + index DB) at launch; done natively instead of via Pigeon.
