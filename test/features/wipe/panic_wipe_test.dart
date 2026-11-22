import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/features/wipe/panic_wipe.dart';

import '../../helpers/memory_key_store.dart';

class MemoryMarker implements MarkerStore {
  bool value = false;
  @override
  Future<bool> isSet() async => value;
  @override
  Future<void> set() async => value = true;
  @override
  Future<void> clear() async => value = false;
}

void main() {
  late Directory support, cache;
  late MemoryKeyStore keys;
  late MemoryMarker marker;

  setUp(() async {
    final root = Directory.systemTemp.createTempSync('wipe');
    support = Directory('${root.path}/support')..createSync();
    cache = Directory('${root.path}/cache')..createSync();
    File('${support.path}/index.db').writeAsStringSync('db');
    Directory('${support.path}/documents').createSync();
    File('${support.path}/documents/a.3dz').writeAsStringSync('blob');
    File('${cache.path}/share.pdf').writeAsStringSync('tmp');
    keys = MemoryKeyStore();
    marker = MemoryMarker();
  });

  PanicWipe wiper({Future<void> Function()? close}) => PanicWipe(
    keyStore: keys,
    marker: marker,
    dataDirs: [support, cache],
    closeSession: close,
  );

  test(
    'wipe deletes the key first, then all data, and clears the marker',
    () async {
      final before = await (await keys.masterKey()).extractBytes();
      final order = <String>[];
      await wiper(close: () async => order.add('close')).wipe();

      final after = await (await keys.masterKey()).extractBytes();
      expect(after, isNot(before), reason: 'old master key destroyed');
      expect(order, ['close']);
      expect(support.listSync(), isEmpty);
      expect(cache.listSync(), isEmpty);
      expect(marker.value, isFalse);
    },
  );

  test('an interrupted wipe is finished at next startup', () async {
    marker.value = true; // app was killed mid-wipe
    expect(await wiper().finishPending(), isTrue);
    expect(support.listSync(), isEmpty);
    expect(marker.value, isFalse);
  });

  test('nothing happens at startup without a pending wipe', () async {
    expect(await wiper().finishPending(), isFalse);
    expect(File('${support.path}/index.db').existsSync(), isTrue);
  });

  test('a failing session close does not stop the wipe', () async {
    await wiper(close: () async => throw StateError('db busy')).wipe();
    expect(support.listSync(), isEmpty);
    expect(marker.value, isFalse);
  });
}
