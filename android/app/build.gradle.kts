plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.threedotz.scanner"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.threedotz.scanner"
        // flutter_secure_storage needs 23+; 26 drops very old, unpatched devices.
        minSdk = maxOf(flutter.minSdkVersion, 26)
        targetSdk = flutter.targetSdkVersion // keep at the level Play requires (36+)
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // One flavor per store, matching lib/main_android_playstore.dart.
    flavorDimensions += "store"
    productFlavors {
        create("androidPlayStore") {
            dimension = "store"
            applicationId = "com.threedotz.scanner"
        }
    }

    // Upload key comes from CI environment variables only; never committed.
    val keystorePath: String? = System.getenv("ANDROID_KEYSTORE_PATH")
    signingConfigs {
        if (keystorePath != null) {
            create("release") {
                storeFile = file(keystorePath)
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // Local `flutter run --release` falls back to debug keys; CI always
            // provides the upload key (android-release.yml).
            signingConfig = signingConfigs.findByName("release")
                ?: signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    // Uncompressed, page-aligned native libs: required for 16 KB page devices.
    packaging {
        jniLibs { useLegacyPackaging = false }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // Theme.AppCompat for LaunchTheme (local_auth requirement on Android <= 8).
    implementation("androidx.appcompat:appcompat:1.7.1")
    // On-device OCR, Latin script, model bundled in the APK (no download).
    implementation("com.google.mlkit:text-recognition:16.0.1")
    // Other scripts, chosen in Settings: the models are downloaded by Google
    // Play services only when the user picks that language, so they add
    // almost nothing to the APK. Each also reads Latin text.
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-chinese:16.0.2")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-devanagari:16.0.2")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2")
    implementation("com.google.android.gms:play-services-mlkit-text-recognition-korean:16.0.2")
    // ModuleInstallClient, to fetch a language model when it's chosen.
    implementation("com.google.android.gms:play-services-base:18.5.0")
    // QR/barcode scanning: Google code scanner. The scanner UI and model run
    // inside Google Play services, so the app needs no camera permission
    // for it and bundles no model.
    implementation("com.google.android.gms:play-services-code-scanner:16.1.0")
    // Same version cunning_document_scanner ships; used directly only to
    // report why Google's scanner is unavailable (MainActivity).
    implementation("com.google.android.gms:play-services-mlkit-document-scanner:16.0.0")
}
