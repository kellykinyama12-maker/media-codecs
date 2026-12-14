// Pure-Dart port of libopus celt/mathops.h + mathops.c, FIXED_POINT (v1.5.2).
//
// Copyright (c) 2002-2008 Jean-Marc Valin, 2007-2008 CSIRO,
// 2007-2009 Xiph.Org Foundation. BSD 3-clause licence: LICENSES/opus.txt.

// ignore_for_file: non_constant_identifier_names

import 'dart:typed_data';

import 'fixed.dart';

/// C `FRAC_MUL16`.
@pragma('vm:prefer-inline')
int FRAC_MUL16(int a, int b) => (16384 + s16(a) * s16(b)) >> 15;

/// C `isqrt32`: integer square root of a uint32.
int isqrt32(int val) {
  var g = 0;
  var bshift = (val.bitLength - 1) >> 1;
  var b = 1 << bshift;
  do {
    final t = ((g << 1) + b) << bshift;
    if (t <= val) {
      g += b;
      val -= t;
    }
    b >>= 1;
    bshift--;
  } while (bshift >= 0);
  return g;
}

/// C `celt_maxabs16`.
int celtMaxabs16(Int16List x, int offset, int len) {
  var maxval = 0, minval = 0;
  for (var i = offset; i < offset + len; i++) {
    final v = x[i];
    if (v > maxval) maxval = v;
    if (v < minval) minval = v;
  }
  return maxval > -minval ? maxval : -minval;
}

/// C `celt_maxabs32`.
int celtMaxabs32(Int32List x, int offset, int len) {
  var maxval = 0, minval = 0;
  for (var i = offset; i < offset + len; i++) {
    final v = x[i];
    if (v > maxval) maxval = v;
    if (v < minval) minval = v;
  }
  return maxval > -minval ? maxval : -minval;
}

/// C `celt_ilog2` (x > 0; like C, a negative int32 counts as its uint32).
@pragma('vm:prefer-inline')
int celtIlog2(int x) => (x & 0xFFFFFFFF).bitLength - 1;

/// C `celt_zlog2`.
@pragma('vm:prefer-inline')
int celtZlog2(int x) => x <= 0 ? 0 : celtIlog2(x);

const List<int> _log2C = [
  -6801 + (1 << (13 - dbShift)),
  15746,
  -5217,
  2545,
  -1401,
];

/// C `celt_log2`: log2 in Q(DB_SHIFT).
int celtLog2(int x) {
  if (x == 0) return -32767;
  final i = celtIlog2(x);
  final n = s16(VSHR32(x, i - 15) - 32768 - 16384);
  final frac = ADD16(
    _log2C[0],
    MULT16_16_Q15(
      n,
      ADD16(
        _log2C[1],
        MULT16_16_Q15(
          n,
          ADD16(
            _log2C[2],
            MULT16_16_Q15(n, ADD16(_log2C[3], MULT16_16_Q15(n, _log2C[4]))),
          ),
        ),
      ),
    ),
  );
  return s16(SHL16(i - 13, dbShift) + SHR16(frac, 14 - dbShift));
}

/// C `celt_exp2_frac`.
int celtExp2Frac(int x) {
  final frac = SHL16(x, 4);
  return ADD16(
    16383,
    MULT16_16_Q15(
      frac,
      ADD16(
        22804,
        MULT16_16_Q15(frac, ADD16(14819, MULT16_16_Q15(10204, frac))),
      ),
    ),
  );
}

/// C `celt_exp2`: 2^x for x in Q10, result in Q16.
int celtExp2(int x) {
  x = s16(x);
  final integer = SHR16(x, 10);
  if (integer > 14) return 0x7f000000;
  if (integer < -15) return 0;
  final frac = s16(celtExp2Frac(s16(x - SHL16(integer, 10))));
  return VSHR32(frac, -integer - 2);
}

/// C `celt_rcp`: reciprocal approximation (x > 0), Q(16) relative result.
int celtRcp(int x) {
  final i = celtIlog2(x);
  final n = s16(VSHR32(x, i - 15) - 32768);
  var r = ADD16(30840, MULT16_16_Q15(-15420, n));
  r = s16(
    SUB16(r, MULT16_16_Q15(r, ADD16(MULT16_16_Q15(r, n), ADD16(r, -32768)))),
  );
  r = s16(
    SUB16(
      r,
      ADD16(1, MULT16_16_Q15(r, ADD16(MULT16_16_Q15(r, n), ADD16(r, -32768)))),
    ),
  );
  return VSHR32(r, i - 16);
}

/// C `celt_div`.
@pragma('vm:prefer-inline')
int celtDiv(int a, int b) => MULT32_32_Q31(a, celtRcp(b));

/// C `frac_div32`.
int fracDiv32(int a, int b) {
  final shift = celtIlog2(b) - 29;
  a = VSHR32(a, shift);
  b = VSHR32(b, shift);
  final rcp = ROUND16(celtRcp(ROUND16(b, 16)), 3);
  var result = MULT16_32_Q15(rcp, a);
  final rem = s32(PSHR32(a, 2) - MULT32_32_Q31(result, b));
  result = s32(result + SHL32(MULT16_32_Q15(rcp, rem), 2));
  if (result >= 536870912) return 2147483647;
  if (result <= -536870912) return -2147483647;
  return SHL32(result, 2);
}

/// C `celt_rsqrt_norm`.
int celtRsqrtNorm(int x) {
  final n = s16(x - 32768);
  final r = ADD16(
    23557,
    MULT16_16_Q15(n, ADD16(-13490, MULT16_16_Q15(n, 6713))),
  );
  final r2 = s16(MULT16_16_Q15(r, r));
  final y = SHL16(SUB16(ADD16(MULT16_16_Q15(r2, n), r2), 16384), 1);
  return ADD16(
    r,
    MULT16_16_Q15(r, MULT16_16_Q15(y, SUB16(MULT16_16_Q15(y, 12288), 16384))),
  );
}

const List<int> _sqrtC = [23175, 11561, -3011, 1699, -664];

/// C `celt_sqrt`.
int celtSqrt(int x) {
  if (x == 0) return 0;
  if (x >= 1073741824) return 32767;
  final k = (celtIlog2(x) >> 1) - 7;
  x = VSHR32(x, 2 * k);
  final n = s16(x - 32768);
  final rt = ADD16(
    _sqrtC[0],
    MULT16_16_Q15(
      n,
      ADD16(
        _sqrtC[1],
        MULT16_16_Q15(
          n,
          ADD16(
            _sqrtC[2],
            MULT16_16_Q15(n, ADD16(_sqrtC[3], MULT16_16_Q15(n, _sqrtC[4]))),
          ),
        ),
      ),
    ),
  );
  return VSHR32(rt, 7 - k);
}

int _cosPi2(int x) {
  final x2 = s16(MULT16_16_P15(x, x));
  final v =
      SUB16(32767, x2) +
      MULT16_16_P15(
        x2,
        -7651 + MULT16_16_P15(x2, 8277 + MULT16_16_P15(-626, x2)),
      );
  return ADD16(1, v < 32766 ? v : 32766);
}

/// C `celt_cos_norm`.
int celtCosNorm(int x) {
  x &= 0x0001ffff;
  if (x > (1 << 16)) x = (1 << 17) - x;
  if (x & 0x00007fff != 0) {
    if (x < (1 << 15)) return _cosPi2(s16(x));
    return s16(-_cosPi2(s16(65536 - x)));
  }
  if (x & 0x0000ffff != 0) return 0;
  if (x & 0x0001ffff != 0) return -32767;
  return 32767;
}

/// C `celt_atan01`.
int celtAtan01(int x) => s16(
  MULT16_16_P15(
    x,
    32767 +
        MULT16_16_P15(
          x,
          -21 + MULT16_16_P15(x, -11943 + MULT16_16_P15(4936, x)),
        ),
  ),
);

/// C `celt_atan2p`.
int celtAtan2p(int y, int x) {
  if (y < x) {
    var arg = celtDiv(SHL32(y, 15), x);
    if (arg >= 32767) arg = 32767;
    return SHR16(celtAtan01(s16(arg)), 1);
  }
  var arg = celtDiv(SHL32(x, 15), y);
  if (arg >= 32767) arg = 32767;
  return s16(25736 - SHR16(celtAtan01(s16(arg)), 1));
}
