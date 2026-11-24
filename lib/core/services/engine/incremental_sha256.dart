import 'dart:typed_data';

/// Incremental, snapshotable SHA-256 hasher (FIPS 180-4).
///
/// Unlike `package:crypto`'s `ChunkedConversionSink`, [snapshotHex] computes
/// the digest of all bytes fed so far without finalizing or mutating internal
/// state, allowing O(1) prefix digest snapshots at every durable save of an
/// incomplete download chunk.
class IncrementalSha256 {
  IncrementalSha256() {
    reset();
  }

  static final Uint32List _iv = Uint32List.fromList([
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ]);

  static final Uint32List _k = Uint32List.fromList([
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ]);

  final Uint32List _h = Uint32List(8);
  final Uint8List _block = Uint8List(64);
  final Uint32List _w = Uint32List(64);
  int _blockLen = 0;
  int _totalBytes = 0;

  int get totalBytes => _totalBytes;

  void reset() {
    _h.setAll(0, _iv);
    _blockLen = 0;
    _totalBytes = 0;
  }

  void add(List<int> data) {
    final len = data.length;
    if (len == 0) return;
    _totalBytes += len;
    var offset = 0;

    if (_blockLen > 0) {
      final space = 64 - _blockLen;
      if (len < space) {
        _block.setRange(_blockLen, _blockLen + len, data, 0);
        _blockLen += len;
        return;
      }
      _block.setRange(_blockLen, 64, data, 0);
      _compress(_h, _block, 0, _w);
      _blockLen = 0;
      offset = space;
    }

    while (offset + 64 <= len) {
      _compress(_h, data, offset, _w);
      offset += 64;
    }

    if (offset < len) {
      final rem = len - offset;
      _block.setRange(0, rem, data, offset);
      _blockLen = rem;
    }
  }

  /// Computes lowercase hex SHA-256 of all bytes added so far without altering
  /// this hasher's state.
  String snapshotHex() {
    final hCopy = Uint32List.fromList(_h);
    final tail = Uint8List(64);
    if (_blockLen > 0) {
      tail.setRange(0, _blockLen, _block);
    }
    final wTmp = Uint32List(64);
    var pos = _blockLen;
    tail[pos++] = 0x80;
    if (pos > 56) {
      tail.fillRange(pos, 64, 0);
      _compress(hCopy, tail, 0, wTmp);
      pos = 0;
    }
    tail.fillRange(pos, 56, 0);

    final bitLen = _totalBytes * 8;
    final hi = (bitLen ~/ 0x100000000) & 0xFFFFFFFF;
    final lo = bitLen & 0xFFFFFFFF;
    tail[56] = (hi >> 24) & 0xFF;
    tail[57] = (hi >> 16) & 0xFF;
    tail[58] = (hi >> 8) & 0xFF;
    tail[59] = hi & 0xFF;
    tail[60] = (lo >> 24) & 0xFF;
    tail[61] = (lo >> 16) & 0xFF;
    tail[62] = (lo >> 8) & 0xFF;
    tail[63] = lo & 0xFF;
    _compress(hCopy, tail, 0, wTmp);

    final sb = StringBuffer();
    for (var i = 0; i < 8; i++) {
      sb.write(hCopy[i].toRadixString(16).padLeft(8, '0'));
    }
    return sb.toString();
  }

  static int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xFFFFFFFF;

  static void _compress(
    Uint32List h,
    List<int> block,
    int offset,
    Uint32List w,
  ) {
    for (var i = 0; i < 16; i++) {
      final j = offset + i * 4;
      w[i] = ((block[j] & 0xFF) << 24) |
          ((block[j + 1] & 0xFF) << 16) |
          ((block[j + 2] & 0xFF) << 8) |
          (block[j + 3] & 0xFF);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
    }

    var a = h[0];
    var b = h[1];
    var c = h[2];
    var d = h[3];
    var e = h[4];
    var f = h[5];
    var g = h[6];
    var hh = h[7];

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
      final temp1 = (hh + s1 + ch + _k[i] + w[i]) & 0xFFFFFFFF;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xFFFFFFFF;

      hh = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xFFFFFFFF;
    }

    h[0] = (h[0] + a) & 0xFFFFFFFF;
    h[1] = (h[1] + b) & 0xFFFFFFFF;
    h[2] = (h[2] + c) & 0xFFFFFFFF;
    h[3] = (h[3] + d) & 0xFFFFFFFF;
    h[4] = (h[4] + e) & 0xFFFFFFFF;
    h[5] = (h[5] + f) & 0xFFFFFFFF;
    h[6] = (h[6] + g) & 0xFFFFFFFF;
    h[7] = (h[7] + hh) & 0xFFFFFFFF;
  }
}
