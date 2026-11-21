import 'package:material_ui/material_ui.dart';

import 'bootstrap.dart';

class ScannerApp extends StatelessWidget {
  const ScannerApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) => const MaterialApp(
    title: '3dotz Scanner',
    home: Scaffold(body: Center(child: Text('3dotz Scanner'))),
  );
}
