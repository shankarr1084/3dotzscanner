import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scanner/app/providers.dart';
import 'package:scanner/features/qr/qr_actions.dart';
import 'package:scanner/features/qr/qr_scanner.dart';

class FakeScanner implements QrScanner {
  final opened = <Uri>[];
  bool canOpen = true;

  @override
  Future<QrScan?> scan() async => null;

  @override
  Future<void> open(Uri uri) async {
    if (!canOpen) throw const OpenLinkException();
    opened.add(uri);
  }
}

void main() {
  late FakeScanner scanner;
  setUp(() => scanner = FakeScanner());

  Future<void> pump(WidgetTester tester, QrScan scan) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [qrScannerProvider.overrideWithValue(scanner)],
        child: MaterialApp(
          home: Scaffold(body: QrResultSheet(scan: scan)),
        ),
      ),
    );
  }

  testWidgets('link: shows the host and a phishing hint, opens on tap', (
    tester,
  ) async {
    await pump(tester, const QrScan('http://pay.example.com/x', 'QR'));
    expect(find.text('Link'), findsOneWidget);
    expect(find.text('QR code'), findsOneWidget);
    expect(find.text('pay.example.com'), findsOneWidget);
    expect(find.textContaining('Not a secure (https) link'), findsOneWidget);
    await tester.tap(find.text('Open link'));
    expect(scanner.opened.single.toString(), 'http://pay.example.com/x');
  });

  testWidgets('Wi-Fi: shows network and password with a copy action', (
    tester,
  ) async {
    await pump(tester, const QrScan('WIFI:T:WPA;S:Home;P:secret1;;', 'QR'));
    expect(find.text('Wi-Fi network'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('secret1'), findsOneWidget);
    expect(find.text('Copy password'), findsOneWidget);
    expect(find.text('Open link'), findsNothing);
  });

  testWidgets('email opens a mailto link with encoded fields', (tester) async {
    await pump(
      tester,
      const QrScan('MATMSG:TO:a@b.co;SUB:Rent due;BODY:See you;;', 'QR'),
    );
    await tester.tap(find.text('Write email'));
    expect(
      scanner.opened.single.toString(),
      'mailto:a@b.co?subject=Rent%20due&body=See%20you',
    );
  });

  testWidgets('no app to open it: explains instead of failing', (tester) async {
    scanner.canOpen = false;
    await pump(tester, const QrScan('tel:+123', 'QR'));
    await tester.tap(find.text('Call'));
    await tester.pump();
    expect(find.text('No app on this device can open it.'), findsOneWidget);
  });

  testWidgets('barcodes with plain text show the text', (tester) async {
    await pump(tester, const QrScan('4006381333931', 'EAN-13'));
    expect(find.text('Text'), findsOneWidget);
    expect(find.text('EAN-13'), findsOneWidget);
    expect(find.text('4006381333931'), findsOneWidget);
  });
}
