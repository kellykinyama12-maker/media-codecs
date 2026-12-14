// SILK fixed-point primitives: Dart port of libopus silk/SigProc_FIX.h,
// silk/macros.h, silk/Inlines.h (OPUS_FAST_INT64 variants) plus the small
// helpers log2lin.c, lin2log.c, sum_sqr_shift.c, bwexpander.c,
// bwexpander_32.c and inner_prod_aligned.c (v1.5.2).
//
// Copyright (c) 2006-2011 Skype Limited. BSD 3-clause licence:
// LICENSES/opus.txt.
//
// Dart ints are 64-bit; results C stores as opus_int32 are wrapped with
// [s32] so that the (well-defined in practice) 32-bit wraparound matches.

// ignore_for_file: non_constant_identifier_names, constant_identifier_names

import 'dart:typed_data';

import '../celt/fixed.dart' show s16, s32, u32;

export '../celt/fixed.dart' show s16, s32, u32;

const int silk_int16_MAX = 0x7FFF;
const int silk_int16_MIN = -0x8000;
const int silk_int32_MAX = 0x7FFFFFFF;
const int silk_int32_MIN = -0x80000000;
const int silk_uint8_MAX = 0xFF;

@pragma('vm:prefer-inline')
int silk_SMULWB(int a32, int b32) => s32((a32 * s16(b32)) >> 16);
@pragma('vm:prefer-inline')
int silk_SMLAWB(int a32, int b32, int c32) =>
    s32(a32 + ((b32 * s16(c32)) >> 16));
@pragma('vm:prefer-inline')
int silk_SMULWT(int a32, int b32) => s32((a32 * (b32 >> 16)) >> 16);
@pragma('vm:prefer-inline')
int silk_SMLAWT(int a32, int b32, int c32) =>
    s32(a32 + ((b32 * (c32 >> 16)) >> 16));
@pragma('vm:prefer-inline')
int silk_SMULBB(int a32, int b32) => s16(a32) * s16(b32);
@pragma('vm:prefer-inline')
int silk_SMLABB(int a32, int b32, int c32) => s32(a32 + s16(b32) * s16(c32));
@pragma('vm:prefer-inline')
int silk_SMULBT(int a32, int b32) => s16(a32) * (b32 >> 16);
@pragma('vm:prefer-inline')
int silk_SMLABT(int a32, int b32, int c32) => s32(a32 + s16(b32) * (c32 >> 16));
@pragma('vm:prefer-inline')
int silk_SMULWW(int a32, int b32) => s32((a32 * b32) >> 16);
@pragma('vm:prefer-inline')
int silk_SMLAWW(int a32, int b32, int c32) => s32(a32 + ((b32 * c32) >> 16));
@pragma('vm:prefer-inline')
int silk_SMULL(int a32, int b32) => a32 * b32;

/// C `silk_SMMUL`: top 32 bits of the 64-bit product.
@pragma('vm:prefer-inline')
int silk_SMMUL(int a32, int b32) => s32((a32 * b32) >> 32);

@pragma('vm:prefer-inline')
int silk_MUL(int a32, int b32) => s32(a32 * b32);
@pragma('vm:prefer-inline')
int silk_MLA(int a32, int b32, int c32) => s32(a32 + b32 * c32);
@pragma('vm:prefer-inline')
int silk_SMULTT(int a32, int b32) => (a32 >> 16) * (b32 >> 16);
@pragma('vm:prefer-inline')
int silk_SMLATT(int a32, int b32, int c32) =>
    s32(a32 + (b32 >> 16) * (c32 >> 16));
@pragma('vm:prefer-inline')
int silk_ADD32_ovflw(int a, int b) => s32(a + b);
@pragma('vm:prefer-inline')
int silk_SUB32_ovflw(int a, int b) => s32(a - b);
@pragma('vm:prefer-inline')
int silk_MLA_ovflw(int a32, int b32, int c32) =>
    s32(a32 + u32(u32(b32) * u32(c32)));
@pragma('vm:prefer-inline')
int silk_SMLABB_ovflw(int a32, int b32, int c32) =>
    s32(a32 + s16(b32) * s16(c32));

/// C `silk_DIV32_16` / `silk_DIV32` (truncating).
@pragma('vm:prefer-inline')
int silk_DIV32(int a32, int b32) => s32(a32 ~/ b32);

@pragma('vm:prefer-inline')
int silk_SAT16(int a) => a > 0x7FFF ? 0x7FFF : (a < -0x8000 ? -0x8000 : a);
@pragma('vm:prefer-inline')
int silk_SAT32(int a) => a > silk_int32_MAX
    ? silk_int32_MAX
    : (a < silk_int32_MIN ? silk_int32_MIN : a);

/// C `silk_ADD_SAT32`.
int silk_ADD_SAT32(int a, int b) {
  final r = a + b;
  return r > silk_int32_MAX
      ? silk_int32_MAX
      : (r < silk_int32_MIN ? silk_int32_MIN : r);
}

/// C `silk_SUB_SAT32`.
int silk_SUB_SAT32(int a, int b) {
  final r = a - b;
  return r > silk_int32_MAX
      ? silk_int32_MAX
      : (r < silk_int32_MIN ? silk_int32_MIN : r);
}

@pragma('vm:prefer-inline')
int silk_ADD_POS_SAT32(int a, int b) {
  final r = u32(a + b);
  return r & 0x80000000 != 0 ? silk_int32_MAX : s32(r);
}

@pragma('vm:prefer-inline')
int silk_LSHIFT(int a, int shift) => s32(a << shift);
@pragma('vm:prefer-inline')
int silk_LSHIFT16(int a, int shift) => s16(a << shift);
@pragma('vm:prefer-inline')
int silk_RSHIFT(int a, int shift) => a >> shift;
@pragma('vm:prefer-inline')
int silk_ADD_LSHIFT32(int a, int b, int shift) => s32(a + (b << shift));
@pragma('vm:prefer-inline')
int silk_ADD_RSHIFT32(int a, int b, int shift) => s32(a + (b >> shift));
@pragma('vm:prefer-inline')
int silk_SUB_LSHIFT32(int a, int b, int shift) => s32(a - (b << shift));

/// C `silk_LIMIT`.
@pragma('vm:prefer-inline')
int silk_LIMIT(int a, int limit1, int limit2) => limit1 > limit2
    ? (a > limit1 ? limit1 : (a < limit2 ? limit2 : a))
    : (a > limit2 ? limit2 : (a < limit1 ? limit1 : a));

/// C `silk_LSHIFT_SAT32`.
int silk_LSHIFT_SAT32(int a, int shift) => silk_LSHIFT(
  silk_LIMIT(a, silk_int32_MIN >> shift, silk_int32_MAX >> shift),
  shift,
);

/// C `silk_RSHIFT_ROUND` (also `silk_RSHIFT_ROUND64`).
@pragma('vm:prefer-inline')
int silk_RSHIFT_ROUND(int a, int shift) =>
    shift == 1 ? (a >> 1) + (a & 1) : ((a >> (shift - 1)) + 1) >> 1;

@pragma('vm:prefer-inline')
int silk_min(int a, int b) => a < b ? a : b;
@pragma('vm:prefer-inline')
int silk_max(int a, int b) => a > b ? a : b;
@pragma('vm:prefer-inline')
int silk_abs(int a) => a > 0 ? a : -a;

/// C `SILK_FIX_CONST(C, Q)`.
int SILK_FIX_CONST(double c, int q) => (c * (1 << q) + 0.5).toInt();

/// C `silk_RAND`.
@pragma('vm:prefer-inline')
int silk_RAND(int seed) => silk_MLA_ovflw(907633515, seed, 196314165);

/// C `silk_CLZ16`.
@pragma('vm:prefer-inline')
int silk_CLZ16(int in16) => 32 - u32(in16 << 16 | 0x8000).bitLength;

/// C `silk_CLZ32`.
@pragma('vm:prefer-inline')
int silk_CLZ32(int in32) => in32 != 0 ? 32 - u32(in32).bitLength : 32;

/// C `silk_CLZ64`.
int silk_CLZ64(int x) {
  final upper = s32(x >> 32);
  return upper == 0 ? 32 + silk_CLZ32(s32(x)) : silk_CLZ32(upper);
}

/// C `silk_ROR32`.
int silk_ROR32(int a32, int rot) {
  final x = u32(a32);
  if (rot == 0) return a32;
  if (rot < 0) {
    final m = -rot;
    return s32((x << m) | (x >> (32 - m)));
  }
  return s32((x << (32 - rot)) | (x >> rot));
}

/// C `silk_CLZ_FRAC`: returns (leading zeros, frac_Q7).
@pragma('vm:prefer-inline')
(int, int) silk_CLZ_FRAC(int in32) {
  final lz = silk_CLZ32(in32);
  return (lz, silk_ROR32(in32, 24 - lz) & 0x7f);
}

/// C `silk_SQRT_APPROX`.
int silk_SQRT_APPROX(int x) {
  if (x <= 0) return 0;
  final (lz, fracQ7) = silk_CLZ_FRAC(x);
  var y = lz & 1 != 0 ? 32768 : 46214;
  y >>= lz >> 1;
  return silk_SMLAWB(y, y, silk_SMULBB(213, fracQ7));
}

/// C `silk_DIV32_varQ`.
int silk_DIV32_varQ(int a32, int b32, int qres) {
  final aHeadrm = silk_CLZ32(silk_abs(a32)) - 1;
  var a32Nrm = silk_LSHIFT(a32, aHeadrm);
  final bHeadrm = silk_CLZ32(silk_abs(b32)) - 1;
  final b32Nrm = silk_LSHIFT(b32, bHeadrm);
  final b32Inv = silk_DIV32(silk_int32_MAX >> 2, b32Nrm >> 16);
  var result = silk_SMULWB(a32Nrm, b32Inv);
  a32Nrm = silk_SUB32_ovflw(a32Nrm, s32(u32(silk_SMMUL(b32Nrm, result)) << 3));
  result = silk_SMLAWB(result, a32Nrm, b32Inv);
  final lshift = 29 + aHeadrm - bHeadrm - qres;
  if (lshift < 0) return silk_LSHIFT_SAT32(result, -lshift);
  return lshift < 32 ? result >> lshift : 0;
}

/// C `silk_INVERSE32_varQ`.
int silk_INVERSE32_varQ(int b32, int qres) {
  final bHeadrm = silk_CLZ32(silk_abs(b32)) - 1;
  final b32Nrm = silk_LSHIFT(b32, bHeadrm);
  final b32Inv = silk_DIV32(silk_int32_MAX >> 2, b32Nrm >> 16);
  var result = silk_LSHIFT(b32Inv, 16);
  final errQ32 = silk_LSHIFT((1 << 29) - silk_SMULWB(b32Nrm, b32Inv), 3);
  result = silk_SMLAWW(result, errQ32, b32Inv);
  final lshift = 61 - bHeadrm - qres;
  if (lshift <= 0) return silk_LSHIFT_SAT32(result, -lshift);
  return lshift < 32 ? result >> lshift : 0;
}

/// C `silk_log2lin`.
int silk_log2lin(int inLogQ7) {
  if (inLogQ7 < 0) return 0;
  if (inLogQ7 >= 3967) return silk_int32_MAX;
  var out = silk_LSHIFT(1, inLogQ7 >> 7);
  final fracQ7 = inLogQ7 & 0x7F;
  final t = silk_SMLAWB(fracQ7, silk_SMULBB(fracQ7, 128 - fracQ7), -174);
  if (inLogQ7 < 2048) {
    out = silk_ADD_RSHIFT32(out, silk_MUL(out, t), 7);
  } else {
    out = silk_MLA(out, out >> 7, t);
  }
  return out;
}

/// C `silk_lin2log`.
int silk_lin2log(int inLin) {
  final (lz, fracQ7) = silk_CLZ_FRAC(inLin);
  return silk_ADD_LSHIFT32(
    silk_SMLAWB(fracQ7, silk_MUL(fracQ7, 128 - fracQ7), 179),
    31 - lz,
    7,
  );
}

/// C `silk_sum_sqr_shift`: returns (energy, shift).
(int, int) silk_sum_sqr_shift(Int16List x, int xo, int len) {
  var shft = 31 - silk_CLZ32(len);
  var nrg = len;
  int i;
  for (i = 0; i < len - 1; i += 2) {
    final t = u32(x[xo + i] * x[xo + i] + x[xo + i + 1] * x[xo + i + 1]);
    nrg = s32(nrg + (t >> shft));
  }
  if (i < len) nrg = s32(nrg + (u32(x[xo + i] * x[xo + i]) >> shft));
  shft = silk_max(0, shft + 3 - silk_CLZ32(nrg));
  nrg = 0;
  for (i = 0; i < len - 1; i += 2) {
    final t = u32(x[xo + i] * x[xo + i] + x[xo + i + 1] * x[xo + i + 1]);
    nrg = s32(nrg + (t >> shft));
  }
  if (i < len) nrg = s32(nrg + (u32(x[xo + i] * x[xo + i]) >> shft));
  return (nrg, shft);
}

/// C `silk_bwexpander`.
void silk_bwexpander(Int16List ar, int d, int chirpQ16, [int o = 0]) {
  final chirpMinusOneQ16 = chirpQ16 - 65536;
  for (var i = 0; i < d - 1; i++) {
    ar[o + i] = silk_RSHIFT_ROUND(silk_MUL(chirpQ16, ar[o + i]), 16);
    chirpQ16 += silk_RSHIFT_ROUND(silk_MUL(chirpQ16, chirpMinusOneQ16), 16);
  }
  ar[o + d - 1] = silk_RSHIFT_ROUND(silk_MUL(chirpQ16, ar[o + d - 1]), 16);
}

/// C `silk_bwexpander_32`.
void silk_bwexpander_32(Int32List ar, int d, int chirpQ16) {
  final chirpMinusOneQ16 = chirpQ16 - 65536;
  for (var i = 0; i < d - 1; i++) {
    ar[i] = silk_SMULWW(chirpQ16, ar[i]);
    chirpQ16 += silk_RSHIFT_ROUND(silk_MUL(chirpQ16, chirpMinusOneQ16), 16);
  }
  ar[d - 1] = silk_SMULWW(chirpQ16, ar[d - 1]);
}

/// C `silk_inner_prod_aligned_scale`.
int silk_inner_prod_aligned_scale(
  Int16List a,
  int ao,
  Int16List b,
  int bo,
  int scale,
  int len,
) {
  var sum = 0;
  for (var i = 0; i < len; i++) {
    sum = silk_ADD_RSHIFT32(sum, silk_SMULBB(a[ao + i], b[bo + i]), scale);
  }
  return sum;
}
