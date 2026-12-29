// Bounded DER reader for an exact X.509 iPAddress subjectAltName. This is
// not a general certificate verifier: the TLS implementation verifies trust,
// signatures, policy and validity. No CN/dNSName fallback is allowed.
bool certificateHasIpSan(List<int> der, String ipv4) {
  try {
    if (der.isEmpty ||
        der.length > 64 * 1024 ||
        der.any((b) => b < 0 || b > 255)) {
      return false;
    }
    final octets = ipv4.split('.');
    if (octets.length != 4) return false;
    final ip = octets.map(int.tryParse).toList();
    if (ip.any((v) => v == null || v < 0 || v > 255) || ip.join('.') != ipv4) {
      return false;
    }

    final root = _DerReader(der, 0, der.length);
    final cert = root.read(0x30).reader;
    root.end();
    final tbs = cert.read(0x30).reader;
    cert.read(0x30); // signatureAlgorithm
    cert.read(0x03); // signatureValue
    cert.end();

    // SAN requires v3, explicitly encoded as INTEGER 2.
    final version = tbs.read(0xa0).reader;
    final versionInt = version.read(0x02);
    if (!versionInt.matches([2])) return false;
    version.end();
    tbs.read(0x02); // serialNumber
    tbs.read(0x30); // signature
    tbs.read(0x30); // issuer
    tbs.read(0x30); // validity (checked by X509Certificate/TLS)
    tbs.read(0x30); // subject
    tbs.read(0x30); // subjectPublicKeyInfo
    if (tbs.peek == 0x81) tbs.read(0x81);
    if (tbs.peek == 0x82) tbs.read(0x82);
    final explicitExtensions = tbs.read(0xa3).reader;
    tbs.end();
    final extensions = explicitExtensions.read(0x30).reader;
    explicitExtensions.end();
    bool sawSan = false, sawIp = false;
    final oids = <String>{};
    while (!extensions.done) {
      final extension = extensions.read(0x30).reader;
      final oid = extension.read(0x06);
      if (oid.length == 0 || !oids.add(oid.bytes.join(','))) return false;
      if (extension.peek == 0x01) {
        // DER DEFAULT FALSE must be omitted, TRUE canonical 0xff.
        if (!extension.read(0x01).matches([0xff])) return false;
      }
      final value = extension.read(0x04);
      extension.end();
      if (!oid.matches([0x55, 0x1d, 0x11])) continue;
      if (sawSan) return false;
      sawSan = true;
      final generalNames = value.reader;
      final names = generalNames.read(0x30).reader;
      generalNames.end();
      while (!names.done) {
        final name = names.read();
        // GeneralName tags only. In particular, textual DNSName or a
        // constructed tag 7 can never be considered an IP SAN.
        if (!const [
          0xa0,
          0x81,
          0x82,
          0xa3,
          0xa4,
          0xa5,
          0x86,
          0x87,
          0x88,
        ].contains(name.tag)) {
          return false;
        }
        if (name.tag == 0x87) {
          if (name.length != 4 && name.length != 16) return false;
          if (name.matches(ip.cast<int>())) {
            if (sawIp) return false;
            sawIp = true;
          }
        }
      }
    }
    return sawSan && sawIp;
  } on FormatException {
    return false;
  }
}

final class _DerValue {
  const _DerValue(this.data, this.tag, this.start, this.stop);
  final List<int> data;
  final int tag, start, stop;
  int get length => stop - start;
  List<int> get bytes => data.sublist(start, stop);
  _DerReader get reader => _DerReader(data, start, stop);
  bool matches(List<int> expected) {
    if (length != expected.length) return false;
    for (var i = 0; i < length; i++) {
      if (data[start + i] != expected[i]) return false;
    }
    return true;
  }
}

final class _DerReader {
  _DerReader(this.data, this.offset, this.stop);
  final List<int> data;
  int offset;
  final int stop;
  bool get done => offset == stop;
  int? get peek => done ? null : data[offset];
  Never invalid() => throw const FormatException('Invalid certificate DER');
  void end() {
    if (!done) invalid();
  }

  int byte() {
    if (offset >= stop) invalid();
    return data[offset++];
  }

  _DerValue read([int? expected]) {
    final tag = byte();
    if ((tag & 0x1f) == 0x1f || (expected != null && expected != tag)) {
      invalid();
    }
    var n = byte();
    if (n >= 0x80) {
      final count = n & 0x7f;
      if (count < 1 || count > 3) invalid();
      n = byte();
      if (n == 0) invalid();
      for (var i = 1; i < count; i++) {
        n = (n << 8) | byte();
      }
      if (n < 128) invalid();
    }
    if (n > stop - offset) invalid();
    final value = _DerValue(data, tag, offset, offset + n);
    offset += n;
    return value;
  }
}
