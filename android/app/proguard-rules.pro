# Flutter and plugin keep rules are supplied by their own consumer rules.
# Strip android.util.Log calls from release builds as a second line of
# defence against accidental logging of sensitive data.
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
    public static int i(...);
}
