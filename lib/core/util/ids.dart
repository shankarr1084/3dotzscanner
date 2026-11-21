import 'dart:math';

final _random = Random.secure();
final _idPattern = RegExp(r'^[0-9a-f]{32}$');

/// 128-bit random id as 32 lowercase hex characters. Used for blob file names
/// and database keys, so it must never encode content or timestamps.
String newId() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

bool isValidId(String id) => _idPattern.hasMatch(id);
