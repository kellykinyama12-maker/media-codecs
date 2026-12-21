// Leaf functions of the VP8 encoder, verified against libvpx 1.16.0's C
// versions through FFI (test/vp8/dsp_test.dart): vp8/encoder/dct.c,
// vp8/encoder/vp8_quantize.c (per block), vp8/encoder/boolhuff.[ch],
// vp8/common/filter.c (six-tap 16x16 / 8x8), vpx_dsp/subtract.c,
// vpx_dsp/sad.c and vpx_dsp/variance.c (16x16 / 8x8) and
// vpx_dsp/skin_detection.c.
//
// The hot kernels skip bounds checks (callers stay inside the bordered
// frame buffers, as in C), are unrolled and branch-free, and the filters
// work on eight pixels at a time in 16-bit lanes of 64-bit words (SWAR)
// where that is exact.

import 'dart:typed_data';

const int _lanes8 = 0x00ff00ff00ff00ff;
const int _lanesBit0 = 0x0001000100010001;

/// vpx_sad16x16_c, unrolled with branch-free absolute values.
@pragma('vm:unsafe:no-bounds-checks')
int sad16x16(Uint8List a, int ao, int as, Uint8List b, int bo, int bs) {
  var sad = 0;
  int d, s;
  for (var r = 0; r < 16; r++) {
    d = a[ao + 0] - b[bo + 0];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 1] - b[bo + 1];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 2] - b[bo + 2];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 3] - b[bo + 3];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 4] - b[bo + 4];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 5] - b[bo + 5];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 6] - b[bo + 6];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 7] - b[bo + 7];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 8] - b[bo + 8];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 9] - b[bo + 9];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 10] - b[bo + 10];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 11] - b[bo + 11];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 12] - b[bo + 12];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 13] - b[bo + 13];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 14] - b[bo + 14];
    s = d >> 63;
    sad += (d ^ s) - s;
    d = a[ao + 15] - b[bo + 15];
    s = d >> 63;
    sad += (d ^ s) - s;
    ao += as;
    bo += bs;
  }
  return sad;
}

/// The sse of the last [variance] / [subPixelVariance] call.
int lastSse = 0;

@pragma('vm:unsafe:no-bounds-checks')
int _variance16x16(Uint8List a, int ao, int as, Uint8List b, int bo, int bs) {
  var sum = 0, sse = 0;
  int d;
  for (var r = 0; r < 16; r++) {
    d = a[ao + 0] - b[bo + 0];
    sum += d;
    sse += d * d;
    d = a[ao + 1] - b[bo + 1];
    sum += d;
    sse += d * d;
    d = a[ao + 2] - b[bo + 2];
    sum += d;
    sse += d * d;
    d = a[ao + 3] - b[bo + 3];
    sum += d;
    sse += d * d;
    d = a[ao + 4] - b[bo + 4];
    sum += d;
    sse += d * d;
    d = a[ao + 5] - b[bo + 5];
    sum += d;
    sse += d * d;
    d = a[ao + 6] - b[bo + 6];
    sum += d;
    sse += d * d;
    d = a[ao + 7] - b[bo + 7];
    sum += d;
    sse += d * d;
    d = a[ao + 8] - b[bo + 8];
    sum += d;
    sse += d * d;
    d = a[ao + 9] - b[bo + 9];
    sum += d;
    sse += d * d;
    d = a[ao + 10] - b[bo + 10];
    sum += d;
    sse += d * d;
    d = a[ao + 11] - b[bo + 11];
    sum += d;
    sse += d * d;
    d = a[ao + 12] - b[bo + 12];
    sum += d;
    sse += d * d;
    d = a[ao + 13] - b[bo + 13];
    sum += d;
    sse += d * d;
    d = a[ao + 14] - b[bo + 14];
    sum += d;
    sse += d * d;
    d = a[ao + 15] - b[bo + 15];
    sum += d;
    sse += d * d;
    ao += as;
    bo += bs;
  }
  lastSse = sse;
  return (sse - (sum * sum) ~/ 256) & 0xffffffff;
}

/// vpx_variance{w}x{h}_c ([w] a multiple of 4); the sse goes to
/// [lastSse].
@pragma('vm:unsafe:no-bounds-checks')
int variance(
    Uint8List a, int ao, int as, Uint8List b, int bo, int bs, int w, int h) {
  if (w == 16 && h == 16) return _variance16x16(a, ao, as, b, bo, bs);
  var sum = 0, sse = 0;
  for (var i = 0; i < h; ++i) {
    for (var j = 0; j < w; j += 4) {
      final d0 = a[ao + j] - b[bo + j], d1 = a[ao + j + 1] - b[bo + j + 1];
      final d2 = a[ao + j + 2] - b[bo + j + 2];
      final d3 = a[ao + j + 3] - b[bo + j + 3];
      sum += d0 + d1 + d2 + d3;
      sse += d0 * d0 + d1 * d1 + d2 * d2 + d3 * d3;
    }
    ao += as;
    bo += bs;
  }
  lastSse = sse;
  return (sse - (sum * sum) ~/ (w * h)) & 0xffffffff;
}

/// vpx_mse16x16_c: the sum of squared differences.
@pragma('vm:unsafe:no-bounds-checks')
int mse16x16(Uint8List a, int ao, int as, Uint8List b, int bo, int bs) {
  var sse = 0;
  for (var i = 0; i < 16; ++i) {
    for (var j = 0; j < 16; j += 4) {
      final d0 = a[ao + j] - b[bo + j], d1 = a[ao + j + 1] - b[bo + j + 1];
      final d2 = a[ao + j + 2] - b[bo + j + 2];
      final d3 = a[ao + j + 3] - b[bo + j + 3];
      sse += d0 * d0 + d1 * d1 + d2 * d2 + d3 * d3;
    }
    ao += as;
    bo += bs;
  }
  return sse;
}

final Uint8List _bilPass1 = Uint8List(17 * 16), _bilPass2 = Uint8List(16 * 16);
final ByteData _bilPass1Bd = ByteData.sublistView(_bilPass1);
final ByteData _bilPass2Bd = ByteData.sublistView(_bilPass2);
const int _lanes64 = 0x0040004000400040;

/// One 2-tap pass of the bilinear filter over [rows] rows of [w] (8 or
/// 16) pixels, eight at a time in 16-bit lanes: `(a * f0 + b * f1 + 64)
/// >> 7` where b is the pixel [tap] bytes on. f0 + f1 = 128 keeps each lane
/// below 2^15, so the lanes cannot interfere.
@pragma('vm:unsafe:no-bounds-checks')
void _bilPass(
    ByteData s, int so, int ss, int tap, ByteData d, int w, int rows, int f0) {
  final f1 = 128 - f0;
  var dO = 0;
  if (f0 == 64) {
    // Half pel: (64a + 64b + 64) >> 7 is the rounded byte average.
    for (var r = 0; r < rows; r++) {
      for (var k = 0; k < w; k += 8) {
        final x = s.getUint64(so + k, Endian.little);
        final y = s.getUint64(so + k + tap, Endian.little);
        d.setUint64(dO + k, (x | y) - (((x ^ y) >>> 1) & 0x7f7f7f7f7f7f7f7f),
            Endian.little);
      }
      so += ss;
      dO += w;
    }
    return;
  }
  for (var r = 0; r < rows; r++) {
    for (var k = 0; k < w; k += 8) {
      final x = s.getUint64(so + k, Endian.little);
      final y = s.getUint64(so + k + tap, Endian.little);
      final e = ((((x & _lanes8) * f0 + (y & _lanes8) * f1 + _lanes64) >>> 7) &
          _lanes8);
      final o = (((((x >>> 8) & _lanes8) * f0 +
                      ((y >>> 8) & _lanes8) * f1 +
                      _lanes64) >>>
                  7) &
              _lanes8) <<
          8;
      d.setUint64(dO + k, e | o, Endian.little);
    }
    so += ss;
    dO += w;
  }
}

@pragma('vm:unsafe:no-bounds-checks')
void _copyRows(ByteData s, int so, int ss, ByteData d, int w, int rows) {
  var dO = 0;
  for (var r = 0; r < rows; r++) {
    for (var k = 0; k < w; k += 8) {
      d.setUint64(dO + k, s.getUint64(so + k, Endian.little), Endian.little);
    }
    so += ss;
    dO += w;
  }
}

/// vpx_sub_pixel_variance{w}x{h}_c for [w] 8 or 16 and [h] <= 16 (offsets
/// in 1/8 pel); the sse goes to [lastSse].
int subPixelVariance(ByteData src, int so, int ss, int xOffset, int yOffset,
    Uint8List ref, int ro, int rs, int w, int h) {
  // A zero offset is the identity: (v * 128 + 64) >> 7 == v.
  if (xOffset == 0) {
    _copyRows(src, so, ss, _bilPass1Bd, w, h + 1);
  } else {
    _bilPass(src, so, ss, 1, _bilPass1Bd, w, h + 1, 128 - 16 * xOffset);
  }
  if (yOffset == 0) {
    return variance(_bilPass1, 0, w, ref, ro, rs, w, h);
  }
  _bilPass(_bilPass1Bd, 0, w, w, _bilPass2Bd, w, h, 128 - 16 * yOffset);
  return variance(_bilPass2, 0, w, ref, ro, rs, w, h);
}

// vp8_sub_pel_filters (vp8/common/filter.c), as tap magnitudes; the taps
// at 1 and 4 are the negative ones.
const List<int> _sixtapTaps = [
  0, 0, 128, 0, 0, 0, //
  0, 6, 123, 12, 1, 0, //
  2, 11, 108, 36, 8, 1, //
  0, 9, 93, 50, 6, 0, //
  3, 16, 77, 77, 16, 3, //
  0, 6, 50, 93, 9, 0, //
  1, 8, 36, 108, 11, 2, //
  0, 1, 12, 123, 6, 0, //
];

final Uint8List _sixtapTmp = Uint8List(21 * 16);
final ByteData _sixtapTmpBd = ByteData.sublistView(_sixtapTmp);
const int _lanesSign = 0x8000800080008000;
const int _lanes9 = 0x01ff01ff01ff01ff;
const int _lanes64b = 0x0040004000400040;
const int _lanes319 = 0x013f013f013f013f;

/// One six-tap pass of filter [f] (filter_block2d_first/second_pass:
/// clamp((sum of taps x pixels + 64) >> 7)) over [rows] rows of [w] (8 or
/// 16) pixels; [step] is 1 (horizontal) or the stride (vertical).
///
/// Eight pixels at a time in 16-bit lanes. The negative taps (1 and 4)
/// multiply 255 - pixel instead, which keeps every lane non-negative:
/// v = sum + 255 * (tap1 + tap4) <= 255 * 192. Adding 64 + 128 * 64 -
/// 255 * (tap1 + tap4) gives 128 * (t + 64) + rem with t the C result
/// before clamping, so (v + c) >> 7 is t + 64 in 0..447, clamped per lane
/// to 64..319 with borrow-free compares.
@pragma('vm:unsafe:no-bounds-checks')
void _sixtapPass(ByteData s, int so, int ss, int step, ByteData d, int dO,
    int ds, int w, int rows, int f) {
  final t0 = _sixtapTaps[f * 6], t1 = _sixtapTaps[f * 6 + 1];
  final t2 = _sixtapTaps[f * 6 + 2], t3 = _sixtapTaps[f * 6 + 3];
  final t4 = _sixtapTaps[f * 6 + 4], t5 = _sixtapTaps[f * 6 + 5];
  final c = (64 + 128 * 64 - 255 * (t1 + t4)) * _lanesBit0;
  final s2 = 2 * step, s3 = 3 * step;
  // Odd positions have zero outer taps.
  final sixTaps = t0 != 0;
  for (var r = 0; r < rows; r++) {
    for (var k = 0; k < w; k += 8) {
      final b = so + k;
      final x1 = ~s.getUint64(b - step, Endian.little);
      final x2 = s.getUint64(b, Endian.little);
      final x3 = s.getUint64(b + step, Endian.little);
      final x4 = ~s.getUint64(b + s2, Endian.little);
      var e = (x1 & _lanes8) * t1 +
          (x2 & _lanes8) * t2 +
          (x3 & _lanes8) * t3 +
          (x4 & _lanes8) * t4 +
          c;
      var o = ((x1 >>> 8) & _lanes8) * t1 +
          ((x2 >>> 8) & _lanes8) * t2 +
          ((x3 >>> 8) & _lanes8) * t3 +
          ((x4 >>> 8) & _lanes8) * t4 +
          c;
      if (sixTaps) {
        final x0 = s.getUint64(b - s2, Endian.little);
        final x5 = s.getUint64(b + s3, Endian.little);
        e += (x0 & _lanes8) * t0 + (x5 & _lanes8) * t5;
        o += ((x0 >>> 8) & _lanes8) * t0 + ((x5 >>> 8) & _lanes8) * t5;
      }
      e = (e >>> 7) & _lanes9;
      o = (o >>> 7) & _lanes9;
      // Bit 15 of each lane of lo / hi: v >= 64 / v <= 319.
      final loE = (e | _lanesSign) - _lanes64b;
      final hiE = (_lanes319 | _lanesSign) - e;
      final loO = (o | _lanesSign) - _lanes64b;
      final hiO = (_lanes319 | _lanesSign) - o;
      if ((loE & hiE & loO & hiO & _lanesSign) != _lanesSign) {
        var m = ((loE >>> 15) & _lanesBit0) * 0xffff;
        e = (e & m) | (_lanes64b & ~m);
        m = ((loO >>> 15) & _lanesBit0) * 0xffff;
        o = (o & m) | (_lanes64b & ~m);
        m = ((((_lanes319 | _lanesSign) - e) >>> 15) & _lanesBit0) * 0xffff;
        e = (e & m) | (_lanes319 & ~m);
        m = ((((_lanes319 | _lanesSign) - o) >>> 15) & _lanesBit0) * 0xffff;
        o = (o & m) | (_lanes319 & ~m);
      }
      d.setUint64(
          dO + k, (e - _lanes64b) | ((o - _lanes64b) << 8), Endian.little);
    }
    so += ss;
    dO += ds;
  }
}

/// vp8_sixtap_predict{w}x{h}_c for [w] 8 or 16 (offsets in 1/8 pel,
/// not both 0). A zero offset skips its pass: filter 0 is the identity.
void sixtapPredict(ByteData src, int so, int ss, int xOffset, int yOffset,
    ByteData dst, int dO, int ds, int w, int h) {
  if (yOffset == 0) {
    _sixtapPass(src, so, ss, 1, dst, dO, ds, w, h, xOffset);
  } else if (xOffset == 0) {
    _sixtapPass(src, so, ss, ss, dst, dO, ds, w, h, yOffset);
  } else {
    _sixtapPass(src, so - 2 * ss, ss, 1, _sixtapTmpBd, 0, w, w, h + 5, xOffset);
    _sixtapPass(_sixtapTmpBd, 2 * w, w, w, dst, dO, ds, w, h, yOffset);
  }
}

/// Copies a [w] x [h] block ([w] a multiple of 8), eight bytes at a time.
@pragma('vm:unsafe:no-bounds-checks')
void copyBlock(
    ByteData s, int so, int ss, ByteData d, int dO, int ds, int w, int h) {
  for (var r = 0; r < h; r++) {
    for (var k = 0; k < w; k += 8) {
      d.setUint64(dO + k, s.getUint64(so + k, Endian.little), Endian.little);
    }
    so += ss;
    dO += ds;
  }
}

final Int16List _fdctTmp = Int16List(16);

/// vp8_short_fdct4x4_c; [pitch] is in bytes as in C. For inputs within
/// +-1023 (residuals of 8-bit pixels are 9-bit) the intermediate values,
/// shorts in C, need no truncation.
@pragma('vm:unsafe:no-bounds-checks')
void shortFdct4x4(
    Int16List input, int ip, Int16List output, int op, int pitch) {
  final step = pitch >> 1;
  int i0, i1, i2, i3, a1, b1, c1, d1;
  i0 = input[ip];
  i1 = input[ip + 1];
  i2 = input[ip + 2];
  i3 = input[ip + 3];
  a1 = (i0 + i3) * 8;
  b1 = (i1 + i2) * 8;
  c1 = (i1 - i2) * 8;
  d1 = (i0 - i3) * 8;
  final t00 = a1 + b1;
  final t02 = a1 - b1;
  final t01 = (c1 * 2217 + d1 * 5352 + 14500) >> 12;
  final t03 = (d1 * 2217 - c1 * 5352 + 7500) >> 12;
  ip += step;
  i0 = input[ip];
  i1 = input[ip + 1];
  i2 = input[ip + 2];
  i3 = input[ip + 3];
  a1 = (i0 + i3) * 8;
  b1 = (i1 + i2) * 8;
  c1 = (i1 - i2) * 8;
  d1 = (i0 - i3) * 8;
  final t10 = a1 + b1;
  final t12 = a1 - b1;
  final t11 = (c1 * 2217 + d1 * 5352 + 14500) >> 12;
  final t13 = (d1 * 2217 - c1 * 5352 + 7500) >> 12;
  ip += step;
  i0 = input[ip];
  i1 = input[ip + 1];
  i2 = input[ip + 2];
  i3 = input[ip + 3];
  a1 = (i0 + i3) * 8;
  b1 = (i1 + i2) * 8;
  c1 = (i1 - i2) * 8;
  d1 = (i0 - i3) * 8;
  final t20 = a1 + b1;
  final t22 = a1 - b1;
  final t21 = (c1 * 2217 + d1 * 5352 + 14500) >> 12;
  final t23 = (d1 * 2217 - c1 * 5352 + 7500) >> 12;
  ip += step;
  i0 = input[ip];
  i1 = input[ip + 1];
  i2 = input[ip + 2];
  i3 = input[ip + 3];
  a1 = (i0 + i3) * 8;
  b1 = (i1 + i2) * 8;
  c1 = (i1 - i2) * 8;
  d1 = (i0 - i3) * 8;
  final t30 = a1 + b1;
  final t32 = a1 - b1;
  final t31 = (c1 * 2217 + d1 * 5352 + 14500) >> 12;
  final t33 = (d1 * 2217 - c1 * 5352 + 7500) >> 12;
  a1 = t00 + t30;
  b1 = t10 + t20;
  c1 = t10 - t20;
  d1 = t00 - t30;
  output[op + 0] = (a1 + b1 + 7) >> 4;
  output[op + 8] = (a1 - b1 + 7) >> 4;
  output[op + 4] = ((c1 * 2217 + d1 * 5352 + 12000) >> 16) + (d1 != 0 ? 1 : 0);
  output[op + 12] = (d1 * 2217 - c1 * 5352 + 51000) >> 16;
  a1 = t01 + t31;
  b1 = t11 + t21;
  c1 = t11 - t21;
  d1 = t01 - t31;
  output[op + 1] = (a1 + b1 + 7) >> 4;
  output[op + 9] = (a1 - b1 + 7) >> 4;
  output[op + 5] = ((c1 * 2217 + d1 * 5352 + 12000) >> 16) + (d1 != 0 ? 1 : 0);
  output[op + 13] = (d1 * 2217 - c1 * 5352 + 51000) >> 16;
  a1 = t02 + t32;
  b1 = t12 + t22;
  c1 = t12 - t22;
  d1 = t02 - t32;
  output[op + 2] = (a1 + b1 + 7) >> 4;
  output[op + 10] = (a1 - b1 + 7) >> 4;
  output[op + 6] = ((c1 * 2217 + d1 * 5352 + 12000) >> 16) + (d1 != 0 ? 1 : 0);
  output[op + 14] = (d1 * 2217 - c1 * 5352 + 51000) >> 16;
  a1 = t03 + t33;
  b1 = t13 + t23;
  c1 = t13 - t23;
  d1 = t03 - t33;
  output[op + 3] = (a1 + b1 + 7) >> 4;
  output[op + 11] = (a1 - b1 + 7) >> 4;
  output[op + 7] = ((c1 * 2217 + d1 * 5352 + 12000) >> 16) + (d1 != 0 ? 1 : 0);
  output[op + 15] = (d1 * 2217 - c1 * 5352 + 51000) >> 16;
}

/// vp8_short_fdct8x4_c.
void shortFdct8x4(
    Int16List input, int ip, Int16List output, int op, int pitch) {
  shortFdct4x4(input, ip, output, op, pitch);
  shortFdct4x4(input, ip + 4, output, op + 16, pitch);
}

/// vp8_short_walsh4x4_c.
@pragma('vm:unsafe:no-bounds-checks')
void shortWalsh4x4(
    Int16List input, int ip, Int16List output, int op, int pitch) {
  final t = _fdctTmp;
  final step = pitch >> 1;
  for (var i = 0; i < 4; ++i) {
    final a1 = (input[ip] + input[ip + 2]) * 4;
    final d1 = (input[ip + 1] + input[ip + 3]) * 4;
    final c1 = (input[ip + 1] - input[ip + 3]) * 4;
    final b1 = (input[ip] - input[ip + 2]) * 4;
    t[i * 4] = a1 + d1 + (a1 != 0 ? 1 : 0);
    t[i * 4 + 1] = b1 + c1;
    t[i * 4 + 2] = b1 - c1;
    t[i * 4 + 3] = a1 - d1;
    ip += step;
  }
  for (var i = 0; i < 4; ++i) {
    final a1 = t[i] + t[i + 8];
    final d1 = t[i + 4] + t[i + 12];
    final c1 = t[i + 4] - t[i + 12];
    final b1 = t[i] - t[i + 8];
    var a2 = a1 + d1;
    var b2 = b1 + c1;
    var c2 = b1 - c1;
    var d2 = a1 - d1;
    if (a2 < 0) a2++;
    if (b2 < 0) b2++;
    if (c2 < 0) c2++;
    if (d2 < 0) d2++;
    output[op + i] = (a2 + 3) >> 3;
    output[op + i + 4] = (b2 + 3) >> 3;
    output[op + i + 8] = (c2 + 3) >> 3;
    output[op + i + 12] = (d2 + 3) >> 3;
  }
}

/// vpx_subtract_block_c.
@pragma('vm:unsafe:no-bounds-checks')
void subtractBlock(
    int rows,
    int cols,
    Int16List diff,
    int dOff,
    int dStride,
    Uint8List src,
    int sOff,
    int sStride,
    Uint8List pred,
    int pOff,
    int pStride) {
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < cols; c++) {
      diff[dOff + c] = src[sOff + c] - pred[pOff + c];
    }
    dOff += dStride;
    sOff += sStride;
    pOff += pStride;
  }
}

final Uint8List _zigzag = Uint8List.fromList(
    const [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15]);

/// vp8_regular_quantize_b_c on 16 coefficients at `coeff[co]` with the
/// per-coefficient tables at `[to]` (zbin, round, quant, quant_shift) and
/// the zero-run boosts at `[boost]`; writes `qcoeff` / `dqcoeff` at [co]
/// and returns the eob.
@pragma('vm:unsafe:no-bounds-checks')
int regularQuantizeB(
    Int16List coeff,
    int co,
    Int16List zbin,
    Int16List round,
    Int16List quant,
    Int16List quantShift,
    int to,
    Int16List zrunZbinBoost,
    int boost,
    int zbinExtra,
    Int16List qcoeff,
    Int16List dqcoeff,
    Int16List dequant) {
  var eob = -1;
  for (var i = 0; i < 16; ++i) {
    qcoeff[co + i] = 0;
    dqcoeff[co + i] = 0;
  }
  var b = boost;
  for (var i = 0; i < 16; ++i) {
    final rc = _zigzag[i];
    final z = coeff[co + rc];
    final zb = zbin[to + rc] + zrunZbinBoost[b] + zbinExtra;
    b++;
    final sz = z >> 63;
    var x = (z ^ sz) - sz;
    if (x >= zb) {
      x += round[to + rc];
      final y =
          ((((x * quant[to + rc]) >> 16) + x) * quantShift[to + rc]) >> 16;
      final v = (y ^ sz) - sz;
      qcoeff[co + rc] = v;
      dqcoeff[co + rc] = v * dequant[rc];
      if (y != 0) {
        eob = i;
        b = boost;
      }
    }
  }
  return eob + 1;
}

/// vp8_fast_quantize_b_c (tables as [regularQuantizeB]); returns the eob.
@pragma('vm:unsafe:no-bounds-checks')
int fastQuantizeB(Int16List coeff, int co, Int16List round, Int16List quant,
    int to, Int16List qcoeff, Int16List dqcoeff, Int16List dequant) {
  var eob = 0;
  int z, sz, y, v;
  z = coeff[co + 0];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 0]) * quant[to + 0]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 0] = v;
  dqcoeff[co + 0] = v * dequant[0];
  if (y != 0) eob = 1;
  z = coeff[co + 1];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 1]) * quant[to + 1]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 1] = v;
  dqcoeff[co + 1] = v * dequant[1];
  if (y != 0) eob = 2;
  z = coeff[co + 4];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 4]) * quant[to + 4]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 4] = v;
  dqcoeff[co + 4] = v * dequant[4];
  if (y != 0) eob = 3;
  z = coeff[co + 8];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 8]) * quant[to + 8]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 8] = v;
  dqcoeff[co + 8] = v * dequant[8];
  if (y != 0) eob = 4;
  z = coeff[co + 5];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 5]) * quant[to + 5]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 5] = v;
  dqcoeff[co + 5] = v * dequant[5];
  if (y != 0) eob = 5;
  z = coeff[co + 2];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 2]) * quant[to + 2]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 2] = v;
  dqcoeff[co + 2] = v * dequant[2];
  if (y != 0) eob = 6;
  z = coeff[co + 3];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 3]) * quant[to + 3]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 3] = v;
  dqcoeff[co + 3] = v * dequant[3];
  if (y != 0) eob = 7;
  z = coeff[co + 6];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 6]) * quant[to + 6]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 6] = v;
  dqcoeff[co + 6] = v * dequant[6];
  if (y != 0) eob = 8;
  z = coeff[co + 9];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 9]) * quant[to + 9]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 9] = v;
  dqcoeff[co + 9] = v * dequant[9];
  if (y != 0) eob = 9;
  z = coeff[co + 12];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 12]) * quant[to + 12]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 12] = v;
  dqcoeff[co + 12] = v * dequant[12];
  if (y != 0) eob = 10;
  z = coeff[co + 13];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 13]) * quant[to + 13]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 13] = v;
  dqcoeff[co + 13] = v * dequant[13];
  if (y != 0) eob = 11;
  z = coeff[co + 10];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 10]) * quant[to + 10]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 10] = v;
  dqcoeff[co + 10] = v * dequant[10];
  if (y != 0) eob = 12;
  z = coeff[co + 7];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 7]) * quant[to + 7]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 7] = v;
  dqcoeff[co + 7] = v * dequant[7];
  if (y != 0) eob = 13;
  z = coeff[co + 11];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 11]) * quant[to + 11]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 11] = v;
  dqcoeff[co + 11] = v * dequant[11];
  if (y != 0) eob = 14;
  z = coeff[co + 14];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 14]) * quant[to + 14]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 14] = v;
  dqcoeff[co + 14] = v * dequant[14];
  if (y != 0) eob = 15;
  z = coeff[co + 15];
  sz = z >> 63;
  y = ((((z ^ sz) - sz) + round[to + 15]) * quant[to + 15]) >> 16;
  v = (y ^ sz) - sz;
  qcoeff[co + 15] = v;
  dqcoeff[co + 15] = v * dequant[15];
  if (y != 0) eob = 16;
  return eob;
}

const List<int> _skinMean = [
  7463, 9614, 6400, 10240, 7040, 10240, 8320, 9280, 6800, 9614, //
];
const List<int> _skinInvCov = [4107, 1663, 1663, 2157];
const List<int> _skinThreshold = [
  1570636, 1400000, 800000, 800000, 800000, 800000, //
];

int _skinColorDiff(int cb, int cr, int idx) {
  final db = (cb << 6) - _skinMean[idx * 2];
  final dr = (cr << 6) - _skinMean[idx * 2 + 1];
  final cbDiffQ2 = (db * db + (1 << 9)) >> 10;
  final cbcrDiffQ2 = (db * dr + (1 << 9)) >> 10;
  final crDiffQ2 = (dr * dr + (1 << 9)) >> 10;
  return _skinInvCov[0] * cbDiffQ2 +
      _skinInvCov[1] * cbcrDiffQ2 +
      _skinInvCov[2] * cbcrDiffQ2 +
      _skinInvCov[3] * crDiffQ2;
}

/// vpx_skin_pixel.
int skinPixel(int y, int cb, int cr, int motion) {
  if (y < 40 || y > 220) return 0;
  if (cb == 128 && cr == 128) return 0;
  if (cb > 150 && cr < 110) return 0;
  for (var i = 0; i < 5; ++i) {
    final d = _skinColorDiff(cb, cr, i);
    if (d < _skinThreshold[i + 1]) {
      if (y < 60 && d > 3 * (_skinThreshold[i + 1] >> 2)) return 0;
      if (motion == 0 && d > (_skinThreshold[i + 1] >> 1)) return 0;
      return 1;
    }
    if (d > (_skinThreshold[i + 1] << 3)) return 0;
  }
  return 0;
}

/// vp8_norm: leading-zero count of a byte range value.
final Uint8List vp8Norm = Uint8List.fromList([
  for (var i = 0; i < 256; i++) i == 0 ? 0 : (i < 128 ? 8 - i.bitLength : 0),
]);

/// VP8's boolean entropy encoder (BOOL_CODER of vp8/encoder/boolhuff.h),
/// writing into a growable buffer.
final class Vp8BoolEncoder {
  Uint8List buffer = Uint8List(1 << 12);
  int lowvalue = 0, range = 255, count = -24, pos = 0;

  /// vp8_start_encode.
  void start() {
    lowvalue = 0;
    range = 255;
    count = -24;
    pos = 0;
  }

  void _grow() {
    final n = Uint8List(buffer.length * 2);
    n.setRange(0, pos, buffer);
    buffer = n;
  }

  void _carry() {
    var x = pos - 1;
    while (x >= 0 && buffer[x] == 0xff) {
      buffer[x] = 0;
      x--;
    }
    buffer[x] += 1;
  }

  /// vp8_encode_bool.
  void encodeBool(int bit, int probability) {
    final split = 1 + (((range - 1) * probability) >> 8);
    var r = split;
    var low = lowvalue;
    if (bit != 0) {
      low += split;
      r = range - split;
    }
    var shift = vp8Norm[r];
    r <<= shift;
    count += shift;
    if (count >= 0) {
      final offset = shift - count;
      if (((low << (offset - 1)) & 0x80000000) != 0) _carry();
      if (pos >= buffer.length) _grow();
      buffer[pos++] = (low >> (24 - offset)) & 0xff;
      shift = count;
      low = (low << offset) & 0xffffff;
      count -= 8;
    }
    lowvalue = (low << shift) & 0xffffffff;
    range = r;
  }

  /// vp8_encode_value: [bits] bits of [data], MSB first, at probability 128.
  void encodeValue(int data, int bits) {
    for (var bit = bits - 1; bit >= 0; bit--) {
      encodeBool(1 & (data >> bit), 0x80);
    }
  }

  void writeBit(int b) => encodeBool(b, 128);

  /// vp8_stop_encode.
  void stop() {
    for (var i = 0; i < 32; ++i) {
      encodeBool(0, 128);
    }
  }

  /// vp8_treed_write: [n] bits of [v] down tree [t] with probabilities
  /// `p[pOff + node]`.
  void treedWrite(List<int> t, List<int> p, int pOff, int v, int n) {
    var i = 0;
    do {
      final b = (v >> --n) & 1;
      encodeBool(b, p[pOff + (i >> 1)]);
      i = t[i + b];
    } while (n != 0);
  }

  /// The bytes written so far.
  Uint8List get bytes => Uint8List.sublistView(buffer, 0, pos);
}
