/// What a scanned QR/barcode contains, so the result can be shown and acted
/// on sensibly. Parsing is local and never fetches anything.
sealed class QrContent {
  const QrContent(this.raw);

  /// The exact scanned text.
  final String raw;

  static QrContent parse(String raw) {
    final t = raw.trim();
    final upper = t.toUpperCase();
    try {
      if (_url(raw, t) case final url?) return url;
      if (upper.startsWith('URLTO:')) {
        if (_url(raw, t.substring(6).trim()) case final url?) return url;
      }
      if (upper.startsWith('MEBKM:')) {
        final link = _meFields(t.substring(6))['URL']?.firstOrNull;
        if (link != null) {
          if (_url(raw, link.trim()) case final url?) return url;
        }
      }
      if (upper.startsWith('WIFI:')) return QrWifi._parse(raw, t.substring(5));
      if (upper.startsWith('MAILTO:')) {
        final mail = QrEmail._mailto(raw, t);
        if (mail.to.contains('@')) return mail;
      }
      if (upper.startsWith('MATMSG:')) {
        final f = _meFields(t.substring(7));
        return QrEmail(
          raw,
          to: f['TO']?.firstOrNull ?? '',
          subject: f['SUB']?.firstOrNull,
          body: f['BODY']?.firstOrNull,
        );
      }
      if (upper.startsWith('TEL:')) return QrPhone(raw, t.substring(4).trim());
      if (upper.startsWith('SMSTO:') || upper.startsWith('MMSTO:')) {
        final rest = t.substring(6);
        final colon = rest.indexOf(':');
        return QrSms(
          raw,
          number: colon < 0 ? rest : rest.substring(0, colon),
          body: colon < 0 ? null : rest.substring(colon + 1),
        );
      }
      if (upper.startsWith('SMS:')) {
        final uri = Uri.parse(t);
        return QrSms(raw, number: uri.path, body: uri.queryParameters['body']);
      }
      if (upper.startsWith('GEO:')) {
        final geo = QrGeo._parse(raw, t.substring(4));
        if (geo != null) return geo;
      }
      if (upper.startsWith('BEGIN:VCARD')) return QrContact._vcard(raw, t);
      if (upper.startsWith('MECARD:')) return QrContact._mecard(raw, t);
    } on FormatException {
      // Malformed structured content: show it as text.
    }
    return QrText(raw);
  }

  /// http(s) links, and bare "www." hosts (treated as https).
  static QrUrl? _url(String raw, String t) {
    final upper = t.toUpperCase();
    final text = upper.startsWith('WWW.') && !t.contains(' ')
        ? 'https://$t'
        : t;
    final u = text.toUpperCase();
    if (!u.startsWith('HTTP://') && !u.startsWith('HTTPS://')) return null;
    final uri = Uri.tryParse(text);
    return uri != null && uri.host.isNotEmpty ? QrUrl(raw, uri) : null;
  }
}

class QrText extends QrContent {
  const QrText(super.raw);
}

class QrUrl extends QrContent {
  const QrUrl(super.raw, this.uri);
  final Uri uri;
}

enum WifiSecurity { open, wep, wpa }

class QrWifi extends QrContent {
  const QrWifi(
    super.raw, {
    required this.ssid,
    required this.security,
    this.password,
    this.hidden = false,
  });

  final String ssid;
  final WifiSecurity security;
  final String? password;
  final bool hidden;

  static QrWifi _parse(String raw, String body) {
    final f = _meFields(body);
    final type = (f['T']?.firstOrNull ?? '').toUpperCase();
    final password = f['P']?.firstOrNull;
    return QrWifi(
      raw,
      ssid: f['S']?.firstOrNull ?? '',
      security: switch (type) {
        'WEP' => WifiSecurity.wep,
        'WPA' || 'WPA2' || 'WPA3' || 'SAE' => WifiSecurity.wpa,
        'NOPASS' => WifiSecurity.open,
        _ =>
          password == null || password.isEmpty
              ? WifiSecurity.open
              : WifiSecurity.wpa,
      },
      password: password == null || password.isEmpty ? null : password,
      hidden: (f['H']?.firstOrNull ?? '').toLowerCase() == 'true',
    );
  }
}

class QrEmail extends QrContent {
  const QrEmail(super.raw, {required this.to, this.subject, this.body});
  final String to;
  final String? subject, body;

  static QrEmail _mailto(String raw, String t) {
    final uri = Uri.parse(t);
    return QrEmail(
      raw,
      to: Uri.decodeComponent(uri.path),
      subject: uri.queryParameters['subject'],
      body: uri.queryParameters['body'],
    );
  }
}

class QrPhone extends QrContent {
  const QrPhone(super.raw, this.number);
  final String number;
}

class QrSms extends QrContent {
  const QrSms(super.raw, {required this.number, this.body});
  final String number;
  final String? body;
}

class QrGeo extends QrContent {
  const QrGeo(super.raw, this.latitude, this.longitude);
  final double latitude, longitude;

  static QrGeo? _parse(String raw, String body) {
    final coords = body.split('?').first.split(',');
    if (coords.length < 2) return null;
    final lat = double.tryParse(coords[0].trim());
    final lon = double.tryParse(coords[1].trim());
    if (lat == null || lon == null || lat.abs() > 90 || lon.abs() > 180) {
      return null;
    }
    return QrGeo(raw, lat, lon);
  }
}

class QrContact extends QrContent {
  const QrContact(
    super.raw, {
    required this.name,
    this.organisation,
    this.phones = const [],
    this.emails = const [],
    this.urls = const [],
    this.address,
  });

  final String name;
  final String? organisation;
  final List<String> phones, emails, urls;
  final String? address;

  static QrContact _vcard(String raw, String t) {
    // Unfold continuation lines (RFC 6350 3.2).
    final lines = t
        .replaceAll(RegExp(r'\r?\n[ \t]'), '')
        .split(RegExp(r'\r?\n'));
    String? fn, n, org, adr;
    final phones = <String>[], emails = <String>[], urls = <String>[];
    for (final line in lines) {
      final colon = line.indexOf(':');
      if (colon < 0) continue;
      final key = line.substring(0, colon).split(';').first.toUpperCase();
      final value = _unescapeVcard(line.substring(colon + 1).trim());
      if (value.isEmpty) continue;
      switch (key.split('.').last) {
        case 'FN':
          fn = value;
        case 'N':
          n = value
              .split(';')
              .take(2)
              .toList()
              .reversed
              .where((s) => s.isNotEmpty)
              .join(' ');
        case 'ORG':
          org = value.replaceAll(';', ' ').trim();
        case 'TEL':
          phones.add(value);
        case 'EMAIL':
          emails.add(value);
        case 'URL':
          urls.add(value);
        case 'ADR':
          adr = value.split(';').where((s) => s.trim().isNotEmpty).join(', ');
      }
    }
    return QrContact(
      raw,
      name: fn ?? n ?? '',
      organisation: org,
      phones: phones,
      emails: emails,
      urls: urls,
      address: adr,
    );
  }

  static QrContact _mecard(String raw, String t) {
    final f = _meFields(t.substring(7));
    final n = f['N']?.firstOrNull ?? '';
    // MECARD names are "Last,First".
    final comma = n.indexOf(',');
    final name = comma < 0
        ? n
        : '${n.substring(comma + 1).trim()} ${n.substring(0, comma).trim()}'
              .trim();
    return QrContact(
      raw,
      name: name,
      organisation: f['ORG']?.firstOrNull,
      phones: f['TEL'] ?? const [],
      emails: f['EMAIL'] ?? const [],
      urls: f['URL'] ?? const [],
      address: f['ADR']?.firstOrNull,
    );
  }

  static String _unescapeVcard(String v) => v
      .replaceAll(r'\n', '\n')
      .replaceAll(r'\N', '\n')
      .replaceAll(r'\,', ',')
      .replaceAll(r'\;', ';')
      .replaceAll(r'\\', r'\');
}

/// `KEY:value;KEY:value;;` as used by WIFI:, MECARD:, MATMSG:, MEBKM:.
/// Backslash escapes `\;`, `\,`, `\:`, `\\`, `\"`. Repeated keys are kept.
Map<String, List<String>> _meFields(String body) {
  final fields = <String, List<String>>{};
  final current = StringBuffer();
  void flush() {
    final s = current.toString();
    current.clear();
    if (s.isEmpty) return;
    final colon = _unescapedColon(s);
    if (colon <= 0) return;
    final key = s.substring(0, colon).trim().toUpperCase();
    final value = _unescapeMe(s.substring(colon + 1));
    (fields[key] ??= []).add(value);
  }

  for (var i = 0; i < body.length; i++) {
    final c = body[i];
    if (c == r'\' && i + 1 < body.length) {
      current
        ..write(c)
        ..write(body[++i]);
    } else if (c == ';') {
      flush();
    } else {
      current.write(c);
    }
  }
  flush();
  return fields;
}

int _unescapedColon(String s) {
  for (var i = 0; i < s.length; i++) {
    if (s[i] == r'\') {
      i++;
    } else if (s[i] == ':') {
      return i;
    }
  }
  return -1;
}

String _unescapeMe(String v) {
  final out = StringBuffer();
  for (var i = 0; i < v.length; i++) {
    if (v[i] == r'\' && i + 1 < v.length) {
      out.write(v[++i]);
    } else {
      out.write(v[i]);
    }
  }
  return out.toString();
}
