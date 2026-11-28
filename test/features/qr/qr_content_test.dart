import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/features/qr/qr_content.dart';

void main() {
  T parse<T extends QrContent>(String raw) {
    final c = QrContent.parse(raw);
    expect(c, isA<T>());
    expect(c.raw, raw);
    return c as T;
  }

  test('links', () {
    expect(parse<QrUrl>('https://example.com/a?b=1').uri.host, 'example.com');
    expect(parse<QrUrl>('HTTP://EXAMPLE.COM').uri.scheme, 'http');
    expect(
      parse<QrUrl>('www.example.org/x').uri.toString(),
      'https://www.example.org/x',
    );
    expect(parse<QrUrl>('URLTO:https://a.io').uri.host, 'a.io');
    expect(parse<QrUrl>('MEBKM:TITLE:A;URL:https\\://b.io;;').uri.host, 'b.io');
    parse<QrText>('https://'); // no host
  });

  test('Wi-Fi with escapes, any field order', () {
    final w = parse<QrWifi>(r'WIFI:S:My\;Net;T:WPA;P:p\:a\\ss;H:true;;');
    expect(w.ssid, 'My;Net');
    expect(w.password, r'p:a\ss');
    expect(w.security, WifiSecurity.wpa);
    expect(w.hidden, isTrue);

    final open = parse<QrWifi>('WIFI:T:nopass;S:Cafe;;');
    expect(open.security, WifiSecurity.open);
    expect(open.password, isNull);
    expect(
      parse<QrWifi>('WIFI:T:WEP;S:Old;P:12345;;').security,
      WifiSecurity.wep,
    );
  });

  test('email', () {
    final m = parse<QrEmail>('mailto:a%40b.com?subject=Hi&body=Hello%20there');
    expect(m.to, 'a@b.com');
    expect(m.subject, 'Hi');
    expect(m.body, 'Hello there');
    final mat = parse<QrEmail>('MATMSG:TO:x@y.z;SUB:Re;BODY:Text;;');
    expect([mat.to, mat.subject, mat.body], ['x@y.z', 'Re', 'Text']);
  });

  test('phone, SMS, geo', () {
    expect(parse<QrPhone>('tel:+44 20 7946 0958').number, '+44 20 7946 0958');
    final s = parse<QrSms>('SMSTO:+123:Pay rent');
    expect([s.number, s.body], ['+123', 'Pay rent']);
    expect(parse<QrSms>('sms:+456?body=Hi').body, 'Hi');
    final g = parse<QrGeo>('geo:51.5007,-0.1246?q=Big+Ben');
    expect([g.latitude, g.longitude], [51.5007, -0.1246]);
    parse<QrText>('geo:200,0'); // out of range
  });

  test('vCard', () {
    final c = parse<QrContact>(
      'BEGIN:VCARD\r\nVERSION:3.0\r\nN:Doe;Jane;;;\r\nFN:Jane Doe\r\n'
      'ORG:Acme\\, Inc.\r\nTEL;TYPE=CELL:+1 555 0100\r\n'
      'EMAIL:jane@acme.test\r\nADR:;;1 Main St;Springfield;;12345;US\r\n'
      'END:VCARD',
    );
    expect(c.name, 'Jane Doe');
    expect(c.organisation, 'Acme, Inc.');
    expect(c.phones, ['+1 555 0100']);
    expect(c.emails, ['jane@acme.test']);
    expect(c.address, '1 Main St, Springfield, 12345, US');

    final noFn = parse<QrContact>('BEGIN:VCARD\nN:Doe;John\nEND:VCARD');
    expect(noFn.name, 'John Doe');
  });

  test('MECARD', () {
    final c = parse<QrContact>(
      'MECARD:N:Smith,Ann;TEL:+1;TEL:+2;EMAIL:ann@x.y;;',
    );
    expect(c.name, 'Ann Smith');
    expect(c.phones, ['+1', '+2']);
    expect(c.emails, ['ann@x.y']);
  });

  test('anything else is text', () {
    expect(parse<QrText>('Order #4411 – table 7'), isA<QrText>());
    expect(parse<QrText>('mailto:%'), isA<QrText>()); // malformed
  });
}
