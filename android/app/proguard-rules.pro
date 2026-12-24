# Flutter and plugin keep rules are supplied by their own consumer rules.
# Strip android.util.Log calls from release builds as a second line of
# defence against accidental logging of sensitive data.
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
}

# Google ML Kit (text recognition, QR code scanner, document scanner) finds
# its components through registrar classes named in the manifest and creates
# them by reflection with their no-argument constructor. R8 keeps the class
# names but removed the constructors, so ML Kit never initialised and every
# QR scan and text recognition failed in release builds only (NPE in
# TextRecognition.getClient / GmsBarcodeScanning.getClient).
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    public <init>();
}
