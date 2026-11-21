import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app/router.dart';
import 'features/lock/app_lock.dart';
import 'features/lock/lock_screen.dart';

class ScannerApp extends ConsumerWidget {
  const ScannerApp({super.key});

  static const _seed = Color(0xFF2F5D8A);

  static ThemeData _theme(ColorScheme? dynamic, Brightness brightness) =>
      ThemeData(
        colorScheme:
            dynamic?.harmonized() ??
            ColorScheme.fromSeed(seedColor: _seed, brightness: brightness),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final locked =
        ref.watch(appLockStateProvider).value?.locked ??
        ref.read(appLockProvider).state.locked;
    return DynamicColorBuilder(
      builder: (light, dark) => MaterialApp.router(
        title: '3dotz Scanner',
        debugShowCheckedModeBanner: false,
        theme: _theme(light, Brightness.light),
        darkTheme: _theme(dark, Brightness.dark),
        routerConfig: router,
        // The lock covers the navigator instead of replacing routes, so an
        // edit in progress is still there after unlocking.
        // Offstage keeps the screens' state but stops them painting, taking
        // input or being read by accessibility services while locked.
        builder: (context, child) => Stack(
          children: [
            Offstage(
              offstage: locked,
              child: TickerMode(enabled: !locked, child: child!),
            ),
            if (locked) const Positioned.fill(child: LockScreen()),
          ],
        ),
      ),
    );
  }
}
