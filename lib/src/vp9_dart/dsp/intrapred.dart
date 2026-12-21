// Port of the 8-bit VP9 intra predictors in libvpx 1.16.0
// vpx_dsp/intrapred.c (generic C), bit-exact.
//
// Every predictor writes a bs x bs block at dst[dstOff] with row stride
// [stride]. The above row starts at above[aboveOff] and some modes read the
// top-left pixel above[aboveOff - 1], so callers must pass aboveOff >= 1.
// d45 reads above[0 .. bs] (4x4: above[0 .. 7]) and d63 reads
// above[0 .. bs + 1] (4x4: above[0 .. 6]); the left column starts at
// left[leftOff].

import 'dart:typed_data';

/// Signature shared by all predictors (`intra_pred_fn` in libvpx).
typedef IntraPredFn = void Function(Uint8List dst, int dstOff, int stride,
    Uint8List above, int aboveOff, Uint8List left, int leftOff);

/// `PREDICTION_MODE` values from vp9/common/vp9_enums.h.
const int dcPred = 0, vPred = 1, hPred = 2, d45Pred = 3, d135Pred = 4;
const int d117Pred = 5, d153Pred = 6, d207Pred = 7, d63Pred = 8, tmPred = 9;
const int intraModes = 10;

/// `TX_SIZE` values.
const int tx4x4 = 0, tx8x8 = 1, tx16x16 = 2, tx32x32 = 3;
const int txSizes = 4;

@pragma('vm:prefer-inline')
int _avg3(int a, int b, int c) => (a + 2 * b + c + 2) >> 2;

@pragma('vm:prefer-inline')
int _avg2(int a, int b) => (a + b + 1) >> 1;

@pragma('vm:prefer-inline')
void _fill(Uint8List d, int o, int v, int n) => d.fillRange(o, o + n, v);

// ---------------------------------------------------------------------------
// Generic (size-parameterised) predictors.

/// `d207_predictor`.
void _d207(Uint8List dst, int o, int stride, int bs, Uint8List left, int l) {
  for (var r = 0; r < bs - 1; ++r) {
    dst[o + r * stride] = _avg2(left[l + r], left[l + r + 1]);
  }
  final last = left[l + bs - 1];
  dst[o + (bs - 1) * stride] = last;
  o++;
  for (var r = 0; r < bs - 2; ++r) {
    dst[o + r * stride] = _avg3(left[l + r], left[l + r + 1], left[l + r + 2]);
  }
  dst[o + (bs - 2) * stride] = _avg3(left[l + bs - 2], last, last);
  dst[o + (bs - 1) * stride] = last;
  o++;
  _fill(dst, o + (bs - 1) * stride, last, bs - 2);
  for (var r = bs - 2; r >= 0; --r) {
    final d = o + r * stride, s = o + (r + 1) * stride - 2;
    for (var c = 0; c < bs - 2; ++c) {
      dst[d + c] = dst[s + c];
    }
  }
}

/// `d63_predictor`.
void _d63(Uint8List dst, int o, int stride, int bs, Uint8List above, int a) {
  for (var c = 0; c < bs; ++c) {
    dst[o + c] = _avg2(above[a + c], above[a + c + 1]);
    dst[o + stride + c] =
        _avg3(above[a + c], above[a + c + 1], above[a + c + 2]);
  }
  final ar = above[a + bs - 1];
  for (var r = 2, size = bs - 2; r < bs; r += 2, --size) {
    final r0 = o + r * stride, r1 = r0 + stride;
    dst.setRange(r0, r0 + size, dst, o + (r >> 1));
    _fill(dst, r0 + size, ar, bs - size);
    dst.setRange(r1, r1 + size, dst, o + stride + (r >> 1));
    _fill(dst, r1 + size, ar, bs - size);
  }
}

/// `d45_predictor`.
void _d45(Uint8List dst, int o, int stride, int bs, Uint8List above, int a) {
  final ar = above[a + bs - 1];
  for (var x = 0; x < bs - 1; ++x) {
    dst[o + x] = _avg3(above[a + x], above[a + x + 1], above[a + x + 2]);
  }
  dst[o + bs - 1] = ar;
  var d = o + stride;
  for (var x = 1, size = bs - 2; x < bs; ++x, --size) {
    dst.setRange(d, d + size, dst, o + x);
    _fill(dst, d + size, ar, x + 1);
    d += stride;
  }
}

/// `d117_predictor`.
void _d117(Uint8List dst, int o, int stride, int bs, Uint8List above, int a,
    Uint8List left, int l) {
  for (var c = 0; c < bs; c++) {
    dst[o + c] = _avg2(above[a + c - 1], above[a + c]);
  }
  o += stride;
  dst[o] = _avg3(left[l], above[a - 1], above[a]);
  for (var c = 1; c < bs; c++) {
    dst[o + c] = _avg3(above[a + c - 2], above[a + c - 1], above[a + c]);
  }
  o += stride;
  dst[o] = _avg3(above[a - 1], left[l], left[l + 1]);
  for (var r = 3; r < bs; ++r) {
    dst[o + (r - 2) * stride] =
        _avg3(left[l + r - 3], left[l + r - 2], left[l + r - 1]);
  }
  for (var r = 2; r < bs; ++r) {
    final s = o - 2 * stride - 1;
    for (var c = 1; c < bs; c++) {
      dst[o + c] = dst[s + c];
    }
    o += stride;
  }
}

/// `d135_predictor`. Writes the 2*bs-1 border values into row 0 of the
/// block's anti-diagonal positions directly instead of a stack array.
void _d135(Uint8List dst, int o, int stride, int bs, Uint8List above, int a,
    Uint8List left, int l) {
  final tl = above[a - 1];
  // border[k], k in [0, 2*bs-1), lands at dst(row i, col k - (bs-1-i)).
  // Row bs-1 holds border[0 .. bs-1], row 0 holds border[bs-1 .. 2bs-2].
  final last = o + (bs - 1) * stride;
  for (var i = 0; i < bs - 2; ++i) {
    dst[last + i] =
        _avg3(left[l + bs - 3 - i], left[l + bs - 2 - i], left[l + bs - 1 - i]);
  }
  dst[last + bs - 2] = _avg3(tl, left[l], left[l + 1]);
  final b1 = _avg3(left[l], tl, above[a]);
  dst[last + bs - 1] = b1;
  dst[o] = b1;
  dst[o + 1] = _avg3(tl, above[a], above[a + 1]);
  for (var i = 0; i < bs - 2; ++i) {
    dst[o + 2 + i] = _avg3(above[a + i], above[a + i + 1], above[a + i + 2]);
  }
  // Rows 1 .. bs-2: row i = border[bs-1-i .. 2bs-2-i] = row (i-1) shifted
  // right by one with its first value taken from the last row.
  for (var i = 1; i < bs - 1; ++i) {
    final d = o + i * stride;
    dst.setRange(d + 1, d + bs, dst, d - stride);
    dst[d] = dst[last + bs - 1 - i];
  }
  // Row bs-1 was filled with border[0 .. bs-1] already.
}

/// `d153_predictor`.
void _d153(Uint8List dst, int o, int stride, int bs, Uint8List above, int a,
    Uint8List left, int l) {
  final tl = above[a - 1];
  dst[o] = _avg2(tl, left[l]);
  for (var r = 1; r < bs; r++) {
    dst[o + r * stride] = _avg2(left[l + r - 1], left[l + r]);
  }
  o++;
  dst[o] = _avg3(left[l], tl, above[a]);
  dst[o + stride] = _avg3(tl, left[l], left[l + 1]);
  for (var r = 2; r < bs; r++) {
    dst[o + r * stride] = _avg3(left[l + r - 2], left[l + r - 1], left[l + r]);
  }
  o++;
  for (var c = 0; c < bs - 2; c++) {
    dst[o + c] = _avg3(above[a + c - 1], above[a + c], above[a + c + 1]);
  }
  o += stride;
  for (var r = 1; r < bs; ++r) {
    final s = o - stride - 2;
    for (var c = 0; c < bs - 2; c++) {
      dst[o + c] = dst[s + c];
    }
    o += stride;
  }
}

/// `v_predictor`.
void _v(Uint8List dst, int o, int stride, int bs, Uint8List above, int a) {
  for (var r = 0; r < bs; r++, o += stride) {
    dst.setRange(o, o + bs, above, a);
  }
}

/// `h_predictor`.
void _h(Uint8List dst, int o, int stride, int bs, Uint8List left, int l) {
  for (var r = 0; r < bs; r++, o += stride) {
    _fill(dst, o, left[l + r], bs);
  }
}

/// `tm_predictor`.
void _tm(Uint8List dst, int o, int stride, int bs, Uint8List above, int a,
    Uint8List left, int l) {
  final tl = above[a - 1];
  for (var r = 0; r < bs; r++, o += stride) {
    final base = left[l + r] - tl;
    for (var c = 0; c < bs; c++) {
      final v = base + above[a + c];
      dst[o + c] = v < 0 ? 0 : (v > 255 ? 255 : v);
    }
  }
}

void _dcFill(Uint8List dst, int o, int stride, int bs, int v) {
  for (var r = 0; r < bs; r++, o += stride) {
    _fill(dst, o, v, bs);
  }
}

/// `dc_left_predictor` / `dc_top_predictor` (sum of one edge).
void _dcEdge(Uint8List dst, int o, int stride, int bs, Uint8List e, int eo) {
  var sum = 0;
  for (var i = 0; i < bs; i++) {
    sum += e[eo + i];
  }
  _dcFill(dst, o, stride, bs, (sum + (bs >> 1)) ~/ bs);
}

/// `dc_predictor`.
void _dc(Uint8List dst, int o, int stride, int bs, Uint8List above, int a,
    Uint8List left, int l) {
  var sum = 0;
  for (var i = 0; i < bs; i++) {
    sum += above[a + i] + left[l + i];
  }
  final count = 2 * bs;
  _dcFill(dst, o, stride, bs, (sum + (count >> 1)) ~/ count);
}

// ---------------------------------------------------------------------------
// Special-cased 4x4 predictors.

/// `vpx_d207_predictor_4x4_c`.
void d207Predictor4x4(Uint8List dst, int o, int stride, Uint8List above, int a,
    Uint8List left, int l) {
  final i = left[l], j = left[l + 1], k = left[l + 2], ll = left[l + 3];
  final s1 = o + stride, s2 = o + 2 * stride, s3 = o + 3 * stride;
  dst[o] = _avg2(i, j);
  dst[o + 2] = dst[s1] = _avg2(j, k);
  dst[s1 + 2] = dst[s2] = _avg2(k, ll);
  dst[o + 1] = _avg3(i, j, k);
  dst[o + 3] = dst[s1 + 1] = _avg3(j, k, ll);
  dst[s1 + 3] = dst[s2 + 1] = _avg3(k, ll, ll);
  dst[s2 + 3] = dst[s2 + 2] = ll;
  _fill(dst, s3, ll, 4);
}

/// `vpx_d63_predictor_4x4_c`.
void d63Predictor4x4(Uint8List dst, int o, int stride, Uint8List above, int a,
    Uint8List left, int l) {
  final pa = above[a], b = above[a + 1], c = above[a + 2], d = above[a + 3];
  final e = above[a + 4], f = above[a + 5], g = above[a + 6];
  final s1 = o + stride, s2 = o + 2 * stride, s3 = o + 3 * stride;
  dst[o] = _avg2(pa, b);
  dst[o + 1] = dst[s2] = _avg2(b, c);
  dst[o + 2] = dst[s2 + 1] = _avg2(c, d);
  dst[o + 3] = dst[s2 + 2] = _avg2(d, e);
  dst[s2 + 3] = _avg2(e, f);
  dst[s1] = _avg3(pa, b, c);
  dst[s1 + 1] = dst[s3] = _avg3(b, c, d);
  dst[s1 + 2] = dst[s3 + 1] = _avg3(c, d, e);
  dst[s1 + 3] = dst[s3 + 2] = _avg3(d, e, f);
  dst[s3 + 3] = _avg3(e, f, g);
}

/// `vpx_d45_predictor_4x4_c`.
void d45Predictor4x4(Uint8List dst, int o, int stride, Uint8List above, int a,
    Uint8List left, int l) {
  final pa = above[a], b = above[a + 1], c = above[a + 2], d = above[a + 3];
  final e = above[a + 4], f = above[a + 5], g = above[a + 6];
  final h = above[a + 7];
  final s1 = o + stride, s2 = o + 2 * stride, s3 = o + 3 * stride;
  dst[o] = _avg3(pa, b, c);
  dst[o + 1] = dst[s1] = _avg3(b, c, d);
  dst[o + 2] = dst[s1 + 1] = dst[s2] = _avg3(c, d, e);
  dst[o + 3] = dst[s1 + 2] = dst[s2 + 1] = dst[s3] = _avg3(d, e, f);
  dst[s1 + 3] = dst[s2 + 2] = dst[s3 + 1] = _avg3(e, f, g);
  dst[s2 + 3] = dst[s3 + 2] = _avg3(f, g, h);
  dst[s3 + 3] = h;
}

/// `vpx_d117_predictor_4x4_c`.
void d117Predictor4x4(Uint8List dst, int o, int stride, Uint8List above, int a,
    Uint8List left, int l) {
  final i = left[l], j = left[l + 1], k = left[l + 2];
  final x = above[a - 1], pa = above[a], b = above[a + 1];
  final c = above[a + 2], d = above[a + 3];
  final s1 = o + stride, s2 = o + 2 * stride, s3 = o + 3 * stride;
  dst[o] = dst[s2 + 1] = _avg2(x, pa);
  dst[o + 1] = dst[s2 + 2] = _avg2(pa, b);
  dst[o + 2] = dst[s2 + 3] = _avg2(b, c);
  dst[o + 3] = _avg2(c, d);
  dst[s3] = _avg3(k, j, i);
  dst[s2] = _avg3(j, i, x);
  dst[s1] = dst[s3 + 1] = _avg3(i, x, pa);
  dst[s1 + 1] = dst[s3 + 2] = _avg3(x, pa, b);
  dst[s1 + 2] = dst[s3 + 3] = _avg3(pa, b, c);
  dst[s1 + 3] = _avg3(b, c, d);
}

/// `vpx_d135_predictor_4x4_c`.
void d135Predictor4x4(Uint8List dst, int o, int stride, Uint8List above, int a,
    Uint8List left, int l) {
  final i = left[l], j = left[l + 1], k = left[l + 2], ll = left[l + 3];
  final x = above[a - 1], pa = above[a], b = above[a + 1];
  final c = above[a + 2], d = above[a + 3];
  final s1 = o + stride, s2 = o + 2 * stride, s3 = o + 3 * stride;
  dst[s3] = _avg3(j, k, ll);
  dst[s3 + 1] = dst[s2] = _avg3(i, j, k);
  dst[s3 + 2] = dst[s2 + 1] = dst[s1] = _avg3(x, i, j);
  dst[s3 + 3] = dst[s2 + 2] = dst[s1 + 1] = dst[o] = _avg3(pa, x, i);
  dst[s2 + 3] = dst[s1 + 2] = dst[o + 1] = _avg3(b, pa, x);
  dst[s1 + 3] = dst[o + 2] = _avg3(c, b, pa);
  dst[o + 3] = _avg3(d, c, b);
}

/// `vpx_d153_predictor_4x4_c`.
void d153Predictor4x4(Uint8List dst, int o, int stride, Uint8List above, int a,
    Uint8List left, int l) {
  final i = left[l], j = left[l + 1], k = left[l + 2], ll = left[l + 3];
  final x = above[a - 1], pa = above[a], b = above[a + 1];
  final c = above[a + 2];
  final s1 = o + stride, s2 = o + 2 * stride, s3 = o + 3 * stride;
  dst[o] = dst[s1 + 2] = _avg2(i, x);
  dst[s1] = dst[s2 + 2] = _avg2(j, i);
  dst[s2] = dst[s3 + 2] = _avg2(k, j);
  dst[s3] = _avg2(ll, k);
  dst[o + 3] = _avg3(pa, b, c);
  dst[o + 2] = _avg3(x, pa, b);
  dst[o + 1] = dst[s1 + 3] = _avg3(i, x, pa);
  dst[s1 + 1] = dst[s2 + 3] = _avg3(j, i, x);
  dst[s2 + 1] = dst[s3 + 3] = _avg3(k, j, i);
  dst[s3 + 1] = _avg3(ll, k, j);
}

// ---------------------------------------------------------------------------
// Sized wrappers (`intra_pred_sized` in libvpx).

/// `vpx_d207_predictor_8x8_c`.
void d207Predictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d207(d, o, s, 8, l, lo);

/// `vpx_d207_predictor_16x16_c`.
void d207Predictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d207(d, o, s, 16, l, lo);

/// `vpx_d207_predictor_32x32_c`.
void d207Predictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d207(d, o, s, 32, l, lo);

/// `vpx_d63_predictor_8x8_c`.
void d63Predictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d63(d, o, s, 8, a, ao);

/// `vpx_d63_predictor_16x16_c`.
void d63Predictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d63(d, o, s, 16, a, ao);

/// `vpx_d63_predictor_32x32_c`.
void d63Predictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d63(d, o, s, 32, a, ao);

/// `vpx_d45_predictor_8x8_c`.
void d45Predictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d45(d, o, s, 8, a, ao);

/// `vpx_d45_predictor_16x16_c`.
void d45Predictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d45(d, o, s, 16, a, ao);

/// `vpx_d45_predictor_32x32_c`.
void d45Predictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d45(d, o, s, 32, a, ao);

/// `vpx_d117_predictor_8x8_c`.
void d117Predictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d117(d, o, s, 8, a, ao, l, lo);

/// `vpx_d117_predictor_16x16_c`.
void d117Predictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d117(d, o, s, 16, a, ao, l, lo);

/// `vpx_d117_predictor_32x32_c`.
void d117Predictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d117(d, o, s, 32, a, ao, l, lo);

/// `vpx_d135_predictor_8x8_c`.
void d135Predictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d135(d, o, s, 8, a, ao, l, lo);

/// `vpx_d135_predictor_16x16_c`.
void d135Predictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d135(d, o, s, 16, a, ao, l, lo);

/// `vpx_d135_predictor_32x32_c`.
void d135Predictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d135(d, o, s, 32, a, ao, l, lo);

/// `vpx_d153_predictor_8x8_c`.
void d153Predictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d153(d, o, s, 8, a, ao, l, lo);

/// `vpx_d153_predictor_16x16_c`.
void d153Predictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d153(d, o, s, 16, a, ao, l, lo);

/// `vpx_d153_predictor_32x32_c`.
void d153Predictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _d153(d, o, s, 32, a, ao, l, lo);

/// `vpx_v_predictor_4x4_c`.
void vPredictor4x4(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _v(d, o, s, 4, a, ao);

/// `vpx_v_predictor_8x8_c`.
void vPredictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _v(d, o, s, 8, a, ao);

/// `vpx_v_predictor_16x16_c`.
void vPredictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _v(d, o, s, 16, a, ao);

/// `vpx_v_predictor_32x32_c`.
void vPredictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _v(d, o, s, 32, a, ao);

/// `vpx_h_predictor_4x4_c`.
void hPredictor4x4(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _h(d, o, s, 4, l, lo);

/// `vpx_h_predictor_8x8_c`.
void hPredictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _h(d, o, s, 8, l, lo);

/// `vpx_h_predictor_16x16_c`.
void hPredictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _h(d, o, s, 16, l, lo);

/// `vpx_h_predictor_32x32_c`.
void hPredictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _h(d, o, s, 32, l, lo);

/// `vpx_tm_predictor_4x4_c`.
void tmPredictor4x4(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _tm(d, o, s, 4, a, ao, l, lo);

/// `vpx_tm_predictor_8x8_c`.
void tmPredictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _tm(d, o, s, 8, a, ao, l, lo);

/// `vpx_tm_predictor_16x16_c`.
void tmPredictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _tm(d, o, s, 16, a, ao, l, lo);

/// `vpx_tm_predictor_32x32_c`.
void tmPredictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _tm(d, o, s, 32, a, ao, l, lo);

/// `vpx_dc_128_predictor_4x4_c`.
void dc128Predictor4x4(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcFill(d, o, s, 4, 128);

/// `vpx_dc_128_predictor_8x8_c`.
void dc128Predictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcFill(d, o, s, 8, 128);

/// `vpx_dc_128_predictor_16x16_c`.
void dc128Predictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcFill(d, o, s, 16, 128);

/// `vpx_dc_128_predictor_32x32_c`.
void dc128Predictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcFill(d, o, s, 32, 128);

/// `vpx_dc_left_predictor_4x4_c`.
void dcLeftPredictor4x4(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcEdge(d, o, s, 4, l, lo);

/// `vpx_dc_left_predictor_8x8_c`.
void dcLeftPredictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcEdge(d, o, s, 8, l, lo);

/// `vpx_dc_left_predictor_16x16_c`.
void dcLeftPredictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcEdge(d, o, s, 16, l, lo);

/// `vpx_dc_left_predictor_32x32_c`.
void dcLeftPredictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcEdge(d, o, s, 32, l, lo);

/// `vpx_dc_top_predictor_4x4_c`.
void dcTopPredictor4x4(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcEdge(d, o, s, 4, a, ao);

/// `vpx_dc_top_predictor_8x8_c`.
void dcTopPredictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcEdge(d, o, s, 8, a, ao);

/// `vpx_dc_top_predictor_16x16_c`.
void dcTopPredictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcEdge(d, o, s, 16, a, ao);

/// `vpx_dc_top_predictor_32x32_c`.
void dcTopPredictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dcEdge(d, o, s, 32, a, ao);

/// `vpx_dc_predictor_4x4_c`.
void dcPredictor4x4(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dc(d, o, s, 4, a, ao, l, lo);

/// `vpx_dc_predictor_8x8_c`.
void dcPredictor8x8(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dc(d, o, s, 8, a, ao, l, lo);

/// `vpx_dc_predictor_16x16_c`.
void dcPredictor16x16(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dc(d, o, s, 16, a, ao, l, lo);

/// `vpx_dc_predictor_32x32_c`.
void dcPredictor32x32(
        Uint8List d, int o, int s, Uint8List a, int ao, Uint8List l, int lo) =>
    _dc(d, o, s, 32, a, ao, l, lo);

// ---------------------------------------------------------------------------
// Dispatch tables (vp9_reconintra.c `vp9_init_intra_predictors_internal`).

/// `pred[INTRA_MODES][TX_SIZES]`; the DC_PRED row is unused by libvpx (DC
/// goes through [dcPredTable]) and is filled with the both-edges DC
/// predictor here for convenience.
const List<List<IntraPredFn>> intraPredTable = [
  [dcPredictor4x4, dcPredictor8x8, dcPredictor16x16, dcPredictor32x32],
  [vPredictor4x4, vPredictor8x8, vPredictor16x16, vPredictor32x32],
  [hPredictor4x4, hPredictor8x8, hPredictor16x16, hPredictor32x32],
  [d45Predictor4x4, d45Predictor8x8, d45Predictor16x16, d45Predictor32x32],
  [d135Predictor4x4, d135Predictor8x8, d135Predictor16x16, d135Predictor32x32],
  [d117Predictor4x4, d117Predictor8x8, d117Predictor16x16, d117Predictor32x32],
  [d153Predictor4x4, d153Predictor8x8, d153Predictor16x16, d153Predictor32x32],
  [d207Predictor4x4, d207Predictor8x8, d207Predictor16x16, d207Predictor32x32],
  [d63Predictor4x4, d63Predictor8x8, d63Predictor16x16, d63Predictor32x32],
  [tmPredictor4x4, tmPredictor8x8, tmPredictor16x16, tmPredictor32x32],
];

/// `dc_pred[left_available][up_available][TX_SIZES]`.
const List<List<List<IntraPredFn>>> dcPredTable = [
  [
    [
      dc128Predictor4x4,
      dc128Predictor8x8,
      dc128Predictor16x16,
      dc128Predictor32x32
    ],
    [
      dcTopPredictor4x4,
      dcTopPredictor8x8,
      dcTopPredictor16x16,
      dcTopPredictor32x32
    ],
  ],
  [
    [
      dcLeftPredictor4x4,
      dcLeftPredictor8x8,
      dcLeftPredictor16x16,
      dcLeftPredictor32x32
    ],
    [dcPredictor4x4, dcPredictor8x8, dcPredictor16x16, dcPredictor32x32],
  ],
];
