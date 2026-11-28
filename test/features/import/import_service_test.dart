import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanner/data/document_repository.dart';
import 'package:scanner/features/import/import_backend.dart';
import 'package:scanner/features/import/import_service.dart';

import '../../helpers/memory_key_store.dart';

Uint8List jpeg(int w, int h, {int shade = 128, bool withGps = false}) {
  final image = img.Image(width: w, height: h);
  for (final p in image) {
    p.setRgb(shade, shade, shade);
  }
  if (withGps) {
    image.exif.gpsIfd['GPSLatitudeRef'] = img.IfdValueAscii('N');
    image.exif.imageIfd['Model'] = img.IfdValueAscii('SecretPhone');
  }
  return img.encodeJpg(image);
}

class FakePdf implements OpenPdf {
  FakePdf(this.pageCount, {this.failAt});
  @override
  final int pageCount;
  final int? failAt;
  bool closed = false;
  final rendered = <int>[];

  @override
  Future<Uint8List> renderPage(int index, {required int maxSide}) async {
    if (index == failAt) throw const ImportRenderException('render_failed');
    rendered.add(index);
    return jpeg(20, 30, shade: index * 10);
  }

  @override
  Future<void> close() async => closed = true;
}

class FakeBackend implements ImportBackend {
  FakeBackend({this.pdf, this.password, this.failure});
  FakePdf? pdf;
  String? password; // required password, if any
  PdfOpenFailure? failure; // forced failure
  final passwordsTried = <String?>[];
  Uint8List? decoded; // result of decodeImage; null -> fails
  int decodeCalls = 0;

  @override
  Future<OpenPdf> openPdf(String path, {String? password}) async {
    passwordsTried.add(password);
    if (failure != null) throw PdfOpenException(failure!);
    if (this.password != null && password != this.password) {
      throw PdfOpenException(
        password == null
            ? PdfOpenFailure.passwordRequired
            : PdfOpenFailure.wrongPassword,
      );
    }
    return pdf!;
  }

  @override
  Future<Uint8List> decodeImage(String path, {required int maxSide}) async {
    decodeCalls++;
    return decoded ?? (throw const ImportRenderException('decode_failed'));
  }
}

void main() {
  late Directory dir;
  late DocumentRepository repo;
  late FakeBackend backend;
  late ImportService service;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('import_test');
    repo = DocumentRepository(
      root: Directory('${dir.path}/blobs'),
      encryption: testEncryption(),
    );
    backend = FakeBackend();
    service = ImportService(repository: repo, backend: backend);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  ImportSource file(String name, List<int> bytes) {
    final f = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    return ImportSource(f, name: name);
  }

  final pdfBytes = '%PDF-1.7\n...'.codeUnits;

  Future<String?> noPassword(String _, {required bool retry}) async =>
      fail('no password expected');

  test('detects PDFs by signature, also after leading junk', () {
    expect(ImportService.isPdf(Uint8List.fromList(pdfBytes)), isTrue);
    expect(
      ImportService.isPdf(Uint8List.fromList([0, 1, 2, ...pdfBytes])),
      isTrue,
    );
    expect(ImportService.isPdf(jpeg(4, 4)), isFalse);
  });

  test('imports every PDF page in order and closes the PDF', () async {
    backend.pdf = FakePdf(3);
    final statuses = <String>[];
    final ids = await service.importPages(
      [file('Statement.pdf', pdfBytes)],
      askPassword: noPassword,
      onProgress: statuses.add,
    );
    expect(ids, hasLength(3));
    expect(backend.pdf!.rendered, [0, 1, 2]);
    expect(backend.pdf!.closed, isTrue);
    for (final (i, id) in ids.indexed) {
      final page = img.decodeJpg(await repo.read(id))!;
      expect(page.getPixel(0, 0).r, closeTo(i * 10, 3));
    }
    expect(statuses.last, 'Importing page 3 of 3…');
  });

  test('asks for the password, again after a wrong one', () async {
    backend
      ..pdf = FakePdf(1)
      ..password = 'right';
    final prompts = <bool>[];
    final answers = ['wrong', 'right'];
    final ids = await service.importPages(
      [file('Locked.pdf', pdfBytes)],
      askPassword: (name, {required retry}) async {
        expect(name, 'Locked.pdf');
        prompts.add(retry);
        return answers.removeAt(0);
      },
    );
    expect(ids, hasLength(1));
    expect(prompts, [false, true]);
    expect(backend.passwordsTried, [null, 'wrong', 'right']);
  });

  test('declining the password cancels and keeps nothing', () async {
    backend.pdf = FakePdf(2);
    backend.password = 'x';
    await expectLater(
      service.importPages([
        file('a.jpg', jpeg(10, 10)),
        file('Locked.pdf', pdfBytes),
      ], askPassword: (_, {required retry}) async => null),
      throwsA(isA<ImportCancelled>()),
    );
    expect(await repo.listIds(), isEmpty); // the image page was removed
  });

  test('password-protected PDF on an old OS is reported', () async {
    backend.failure = PdfOpenFailure.passwordUnsupported;
    await expectLater(
      service.importPages([
        file('Locked.pdf', pdfBytes),
      ], askPassword: noPassword),
      throwsA(
        isA<ImportException>()
            .having(
              (e) => e.failure,
              'failure',
              ImportFailure.passwordUnsupported,
            )
            .having((e) => e.fileName, 'fileName', 'Locked.pdf'),
      ),
    );
  });

  test('a page that fails to render removes earlier pages', () async {
    backend.pdf = FakePdf(4, failAt: 2);
    await expectLater(
      service.importPages([
        file('Broken.pdf', pdfBytes),
      ], askPassword: noPassword),
      throwsA(
        isA<ImportException>().having(
          (e) => e.failure,
          'failure',
          ImportFailure.unreadable,
        ),
      ),
    );
    expect(backend.pdf!.closed, isTrue);
    expect(await repo.listIds(), isEmpty);
  });

  test('cancelling between pages stops and cleans up', () async {
    backend.pdf = FakePdf(5);
    var cancel = false;
    await expectLater(
      service.importPages(
        [file('Long.pdf', pdfBytes)],
        askPassword: noPassword,
        onProgress: (s) {
          if (s.startsWith('Importing page 3')) cancel = true;
        },
        isCancelled: () => cancel,
      ),
      throwsA(isA<ImportCancelled>()),
    );
    expect(backend.pdf!.rendered.length, lessThan(5));
    expect(await repo.listIds(), isEmpty);
  });

  test('refuses more than maxPages before rendering anything', () async {
    backend.pdf = FakePdf(ImportService.maxPages + 1);
    await expectLater(
      service.importPages([
        file('Huge.pdf', pdfBytes),
      ], askPassword: noPassword),
      throwsA(
        isA<ImportException>().having(
          (e) => e.failure,
          'failure',
          ImportFailure.tooManyPages,
        ),
      ),
    );
    expect(backend.pdf!.rendered, isEmpty);
  });

  test('images lose EXIF/GPS and are shrunk to the size limit', () async {
    final ids = await service.importPages([
      file(
        'photo.jpg',
        jpeg(ImportService.imageMaxSide + 500, 50, withGps: true),
      ),
    ], askPassword: noPassword);
    final stored = await repo.read(ids.single);
    final decoded = img.decodeJpg(stored)!;
    expect(decoded.width, ImportService.imageMaxSide);
    expect(decoded.exif.gpsIfd.isEmpty, isTrue);
    expect(decoded.exif.imageIfd['Model'], isNull);
    expect(backend.decodeCalls, 0);
  });

  test('formats Dart cannot decode go through the platform decoder', () async {
    backend.decoded = jpeg(30, 40);
    final ids = await service.importPages([
      file('photo.heic', [0, 0, 0, 24, 102, 116, 121, 112, 104, 101, 105, 99]),
    ], askPassword: noPassword);
    expect(backend.decodeCalls, 1);
    expect(img.decodeJpg(await repo.read(ids.single))!.height, 40);
  });

  test('unreadable files are reported by name', () async {
    await expectLater(
      service.importPages([
        file('notes.txt', 'hello'.codeUnits),
      ], askPassword: noPassword),
      throwsA(
        isA<ImportException>()
            .having((e) => e.failure, 'failure', ImportFailure.unreadable)
            .having((e) => e.fileName, 'fileName', 'notes.txt'),
      ),
    );
  });

  test(
    'mixed files keep the picked order; title drops the extension',
    () async {
      backend.pdf = FakePdf(2);
      final sources = [
        file('Front.jpg', jpeg(10, 10, shade: 250)),
        file('Rest.pdf', pdfBytes),
      ];
      final ids = await service.importPages(sources, askPassword: noPassword);
      expect(ids, hasLength(3));
      expect(
        img.decodeJpg(await repo.read(ids.first))!.getPixel(0, 0).r,
        greaterThan(240),
      );
      expect(sources.first.title, 'Front');
      expect(ImportSource(File('x'), name: '.hidden').title, '.hidden');
    },
  );
}
