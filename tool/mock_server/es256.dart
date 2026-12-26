// The device key's signatures, checked as the contract words them
// (CompleteInput.devicePublicKey, RefreshInput.signature): ECDSA on P-256 with
// SHA-256, the public key as SPKI DER, the signature as DER, both base64url
// without padding. Nothing near it is let through: not r and s side by side,
// not ordinary base64, not padding.
//
// For the mock server and tests only. It is slow, and its arithmetic takes
// longer for some numbers than for others, which would give a real key away.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

final _p = _hex(
  'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
);
final _n = _hex(
  'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
);
final _b = _hex(
  '5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b',
);
final _g = (
  _hex('6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296'),
  _hex('4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5'),
);
final _three = BigInt.from(3);

typedef _Point = (BigInt x, BigInt y);

/// SubjectPublicKeyInfo up to the point: id-ecPublicKey, prime256v1, and the
/// 04 of an uncompressed point. A P-256 key has exactly this in front.
const _spkiHead = [
  0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, //
  0x01, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03,
  0x42, 0x00, 0x04,
];

class Es256PublicKey {
  const Es256PublicKey._(this._q);
  final _Point _q;

  /// Null for anything but a P-256 key as the contract sends it.
  static Es256PublicKey? parse(String text) {
    final der = _base64Url(text);
    if (der == null || der.length != _spkiHead.length + 64) return null;
    for (var i = 0; i < _spkiHead.length; i++) {
      if (der[i] != _spkiHead[i]) return null;
    }
    final x = _int(der.sublist(_spkiHead.length, _spkiHead.length + 32));
    final y = _int(der.sublist(_spkiHead.length + 32));
    if (x >= _p || y >= _p) return null;
    if ((y * y - (x * x * x - _three * x + _b)) % _p != BigInt.zero) {
      return null;
    }
    return Es256PublicKey._((x, y));
  }

  /// Whether [signature] is this key's over the UTF-8 bytes of [message].
  bool verify(String message, String signature) {
    final der = _base64Url(signature);
    final rs = der == null ? null : _signature(der);
    if (rs == null) return false;
    final (r, s) = rs;
    final w = s.modInverse(_n);
    final sum = _add(
      _times(_hash(message) * w % _n, _g),
      _times(r * w % _n, _q),
    );
    return sum != null && sum.$1 % _n == r;
  }
}

/// A key in software, for a test's phone.
class Es256TestKey {
  Es256TestKey(String seed)
    : _d = _int(sha256.convert(utf8.encode(seed)).bytes) % _n;
  final BigInt _d;

  late final String publicKey = () {
    final (x, y) = _times(_d, _g)!;
    return _text([..._spkiHead, ..._bytes(x), ..._bytes(y)]);
  }();

  String sign(String message) {
    final e = _hash(message);
    final k = _int(sha256.convert(utf8.encode('$_d.$message')).bytes) % _n;
    final r = _times(k, _g)!.$1 % _n;
    final s = k.modInverse(_n) * (e + r * _d) % _n;
    final body = [..._derInt(r), ..._derInt(s)];
    return _text([0x30, body.length, ...body]);
  }

  static List<int> _derInt(BigInt v) {
    final b = _bytes(v).skipWhile((x) => x == 0).toList();
    if (b.first >= 0x80) b.insert(0, 0);
    return [0x02, b.length, ...b];
  }

  static String _text(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}

/// SEQUENCE { INTEGER r, INTEGER s } in DER: shortest form, nothing after it.
(BigInt, BigInt)? _signature(Uint8List der) {
  // At most 2 + 2 * (2 + 33) bytes, so every length is a single byte.
  if (der.length < 8 || der[0] != 0x30 || der[1] != der.length - 2) return null;
  var at = 2;
  BigInt? next() {
    if (at + 2 > der.length || der[at] != 0x02) return null;
    final length = der[at + 1];
    final end = at + 2 + length;
    if (length == 0 || length > 33 || end > der.length) return null;
    final b = der.sublist(at + 2, end);
    if (b[0] >= 0x80) return null;
    if (length > 1 && b[0] == 0 && b[1] < 0x80) return null;
    at = end;
    final v = _int(b);
    return v > BigInt.zero && v < _n ? v : null;
  }

  final r = next();
  final s = r == null ? null : next();
  return r == null || s == null || at != der.length ? null : (r, s);
}

Uint8List? _base64Url(String text) {
  if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(text)) return null;
  try {
    return base64Url.decode(base64Url.normalize(text));
  } on FormatException {
    return null;
  }
}

BigInt _hash(String message) =>
    _int(sha256.convert(utf8.encode(message)).bytes);

BigInt _hex(String hex) => BigInt.parse(hex, radix: 16);

BigInt _int(List<int> bytes) =>
    bytes.fold(BigInt.zero, (v, b) => (v << 8) | BigInt.from(b));

List<int> _bytes(BigInt v) => [
  for (var shift = 248; shift >= 0; shift -= 8)
    ((v >> shift) & BigInt.from(255)).toInt(),
];

/// Null is the point at infinity.
_Point? _add(_Point? a, _Point? b) {
  if (a == null) return b;
  if (b == null) return a;
  final (x1, y1) = a;
  final (x2, y2) = b;
  final BigInt slope;
  if (x1 == x2) {
    if ((y1 + y2) % _p == BigInt.zero) return null;
    slope = _three * (x1 * x1 - BigInt.one) * (y1 << 1).modInverse(_p) % _p;
  } else {
    slope = (y2 - y1) * ((x2 - x1) % _p).modInverse(_p) % _p;
  }
  final x = (slope * slope - x1 - x2) % _p;
  return (x, (slope * (x1 - x) - y1) % _p);
}

_Point? _times(BigInt k, _Point point) {
  _Point? sum;
  _Point? doubled = point;
  for (var i = 0; i < k.bitLength; i++) {
    if ((k >> i).isOdd) sum = _add(sum, doubled);
    doubled = _add(doubled, doubled);
  }
  return sum;
}
