import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/features/backup/backup_format.dart';

/// Cheap KDF so tests run fast; the format stores the parameters.
const fastKdf = KdfParams(memoryKiB: 8, iterations: 1, parallelism: 1);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('backup_fmt'));
  tearDown(() => dir.deleteSync(recursive: true));

  Uint8List blob(int n, int seed) =>
      Uint8List.fromList(List.generate(n, (i) => (i * 31 + seed) % 256));

  Future<File> write(
    String password,
    List<(BackupRecordType, List<int>)> records, {
    int chunkSize = 1024,
  }) async {
    final file = File('${dir.path}/b.3dzbak');
    final sink = file.openWrite();
    final w = await BackupWriter.create(
      sink,
      password,
      kdf: fastKdf,
      chunkSize: chunkSize,
    );
    for (final (t, p) in records) {
      await w.add(t, p);
    }
    await w.close();
    await sink.close();
    return file;
  }

  Future<List<BackupRecord>> read(File f, String password) async {
    final raf = await f.open();
    try {
      final r = await BackupReader.open(raf, password);
      return await r.records().toList();
    } finally {
      await raf.close();
    }
  }

  final sample = [
    (BackupRecordType.manifest, '{"v":1}'.codeUnits),
    (BackupRecordType.blob, blob(5000, 1)), // spans several 1 KiB chunks
    (BackupRecordType.blob, blob(10, 2)),
    (BackupRecordType.blob, <int>[]),
  ];

  test('round trip across chunk boundaries', () async {
    final f = await write('correct horse', sample);
    final records = await read(f, 'correct horse');
    expect(records.map((r) => r.type), [
      BackupRecordType.manifest,
      BackupRecordType.blob,
      BackupRecordType.blob,
      BackupRecordType.blob,
      BackupRecordType.end,
    ]);
    expect(records[1].payload, blob(5000, 1));
    expect(records[2].payload, blob(10, 2));
    expect(records[3].payload, isEmpty);
  });

  test('content is not readable in the file', () async {
    final f = await write('pw-pw-pw', [
      (BackupRecordType.manifest, 'SECRET-TITLE-XYZ'.codeUnits),
    ]);
    expect(
      String.fromCharCodes(f.readAsBytesSync()),
      isNot(contains('SECRET')),
    );
  });

  test('wrong password fails authentication', () async {
    final f = await write('right one', sample);
    expect(read(f, 'wrong one'), throwsA(isA<BackupAuthException>()));
  });

  test('tampering with the KDF settings in the header is detected', () async {
    final f = await write('pw-pw-pw', sample);
    final bytes = f.readAsBytesSync();
    // Iterations (big-endian u32 at offset 10): 1 -> 2. Still a valid
    // setting, just not the one the file was written with.
    bytes[13] = 2;
    f.writeAsBytesSync(bytes);
    expect(read(f, 'pw-pw-pw'), throwsA(isA<BackupAuthException>()));
  });

  test('a flipped ciphertext byte is detected', () async {
    final f = await write('pw-pw-pw', sample);
    final bytes = f.readAsBytesSync();
    bytes[BackupFormat.headerLength + 10] ^= 0x80;
    f.writeAsBytesSync(bytes);
    expect(read(f, 'pw-pw-pw'), throwsA(isA<BackupAuthException>()));
  });

  test('truncation at a chunk boundary is detected', () async {
    final f = await write('pw-pw-pw', sample);
    final bytes = f.readAsBytesSync();
    // Drop the last chunk entirely (length prefix + data).
    var off = BackupFormat.headerLength;
    final starts = <int>[];
    while (off < bytes.length) {
      starts.add(off);
      off += 4 + ByteData.sublistView(bytes, off, off + 4).getUint32(0);
    }
    expect(starts.length, greaterThan(2));
    f.writeAsBytesSync(bytes.sublist(0, starts.last));
    expect(read(f, 'pw-pw-pw'), throwsA(isA<BackupAuthException>()));
  });

  test('truncation inside a chunk is detected', () async {
    final f = await write('pw-pw-pw', sample);
    final bytes = f.readAsBytesSync();
    f.writeAsBytesSync(bytes.sublist(0, bytes.length - 7));
    expect(
      read(f, 'pw-pw-pw'),
      throwsA(anyOf(isA<BackupAuthException>(), isA<BackupFormatException>())),
    );
  });

  test('appended data is detected', () async {
    final f = await write('pw-pw-pw', sample);
    f.writeAsBytesSync([
      ...f.readAsBytesSync(),
      0,
      0,
      0,
      20,
      ...List.filled(20, 7),
    ]);
    expect(read(f, 'pw-pw-pw'), throwsA(isA<BackupAuthException>()));
  });

  test('swapping two chunks is detected', () async {
    final f = await write('pw-pw-pw', sample);
    final bytes = f.readAsBytesSync();
    final h = BackupFormat.headerLength;
    final len0 = 4 + ByteData.sublistView(bytes, h, h + 4).getUint32(0);
    final len1 =
        4 + ByteData.sublistView(bytes, h + len0, h + len0 + 4).getUint32(0);
    expect(len0, len1, reason: 'full chunks have equal size');
    final swapped = [
      ...bytes.sublist(0, h),
      ...bytes.sublist(h + len0, h + len0 + len1),
      ...bytes.sublist(h, h + len0),
      ...bytes.sublist(h + len0 + len1),
    ];
    f.writeAsBytesSync(swapped);
    expect(read(f, 'pw-pw-pw'), throwsA(isA<BackupAuthException>()));
  });

  test(
    'non-backup files and hostile KDF settings are rejected early',
    () async {
      final f = File('${dir.path}/x.pdf')
        ..writeAsBytesSync('%PDF-1.5 hello world, not a backup'.codeUnits);
      expect(read(f, 'x'), throwsA(isA<BackupFormatException>()));

      final good = await write('pw-pw-pw', sample);
      final bytes = good.readAsBytesSync();
      ByteData.sublistView(bytes).setUint32(6, 4 * 1024 * 1024); // 4 GiB memory
      good.writeAsBytesSync(bytes);
      expect(read(good, 'pw-pw-pw'), throwsA(isA<BackupFormatException>()));
    },
  );
}
