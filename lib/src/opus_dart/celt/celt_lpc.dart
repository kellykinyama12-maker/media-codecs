// Pure-Dart port of libopus celt/celt_lpc.c (v1.5.2, FIXED_POINT, generic C
// kernels): LPC analysis, FIR/IIR filters and autocorrelation.
//
// Copyright (c) 2009-2010 Xiph.Org Foundation. Written by Jean-Marc Valin.
// BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'fixed.dart';
import 'mathops.dart';
import 'pitch.dart';

/// C `CELT_LPC_ORDER`.
const int celtLpcOrder = 24;

/// C `_celt_lpc`: Levinson-Durbin from autocorrelation [ac] into the Q12
/// predictor [lpcOut] of order [p].
void celtLpc(Int16List lpcOut, Int32List ac, int p, [int outOff = 0]) {
  final lpc = List<int>.filled(celtLpcOrder, 0);
  var error = ac[0];
  if (ac[0] != 0) {
    for (var i = 0; i < p; i++) {
      var rr = 0;
      for (var j = 0; j < i; j++) {
        rr += MULT32_32_Q31(lpc[j], ac[i - j]);
      }
      rr += ac[i + 1] >> 6;
      rr = s32(rr);
      final r = s32(-fracDiv32(SHL32(rr, 6), error));
      lpc[i] = r >> 6;
      for (var j = 0; j < (i + 1) >> 1; j++) {
        final tmp1 = lpc[j];
        final tmp2 = lpc[i - 1 - j];
        lpc[j] = s32(tmp1 + MULT32_32_Q31(r, tmp2));
        lpc[i - 1 - j] = s32(tmp2 + MULT32_32_Q31(r, tmp1));
      }
      error = s32(error - MULT32_32_Q31(MULT32_32_Q31(r, r), error));
      if (error <= ac[0] >> 10) break;
    }
  }
  var iter = 0;
  var idx = 0;
  for (; iter < 10; iter++) {
    var maxabs = 0;
    for (var i = 0; i < p; i++) {
      final absval = lpc[i].abs();
      if (absval > maxabs) {
        maxabs = absval;
        idx = i;
      }
    }
    maxabs = PSHR32(maxabs, 13);
    if (maxabs > 32767) {
      maxabs = imin(maxabs, 163838);
      var chirpQ16 =
          65470 -
          DIV32(SHL32(maxabs - 32767, 14), MULT32_32_32(maxabs, idx + 1) >> 2);
      final chirpMinusOneQ16 = chirpQ16 - 65536;
      for (var i = 0; i < p - 1; i++) {
        lpc[i] = MULT32_32_Q16(chirpQ16, lpc[i]);
        chirpQ16 += PSHR32(MULT32_32_32(chirpQ16, chirpMinusOneQ16), 16);
      }
      lpc[p - 1] = MULT32_32_Q16(chirpQ16, lpc[p - 1]);
    } else {
      break;
    }
  }
  if (iter == 10) {
    for (var i = 0; i < p; i++) {
      lpcOut[outOff + i] = 0;
    }
    lpcOut[outOff] = 4096;
  } else {
    for (var i = 0; i < p; i++) {
      lpcOut[outOff + i] = PSHR32(lpc[i], 13);
    }
  }
}

/// C `celt_fir_c`. Reads [x] from `xo - ord` (history) to `xo + n`.
void celtFir(
  Int16List x,
  int xo,
  List<int> num,
  Int16List y,
  int yo,
  int n,
  int ord,
) {
  final rnum = Int16List(ord);
  for (var i = 0; i < ord; i++) {
    rnum[i] = num[ord - i - 1];
  }
  final sum = [0, 0, 0, 0];
  var i = 0;
  for (; i < n - 3; i += 4) {
    sum[0] = SHL32(x[xo + i], sigShift);
    sum[1] = SHL32(x[xo + i + 1], sigShift);
    sum[2] = SHL32(x[xo + i + 2], sigShift);
    sum[3] = SHL32(x[xo + i + 3], sigShift);
    xcorrKernel(rnum, 0, x, xo + i - ord, sum, ord);
    y[yo + i] = SROUND16(sum[0], sigShift);
    y[yo + i + 1] = SROUND16(sum[1], sigShift);
    y[yo + i + 2] = SROUND16(sum[2], sigShift);
    y[yo + i + 3] = SROUND16(sum[3], sigShift);
  }
  for (; i < n; i++) {
    var s = SHL32(x[xo + i], sigShift);
    for (var j = 0; j < ord; j++) {
      s = MAC16_16(s, rnum[j], x[xo + i + j - ord]);
    }
    y[yo + i] = SROUND16(s32(s), sigShift);
  }
}

/// C `celt_iir` (non-SMALL_FOOTPRINT). [mem] holds [ord] past outputs.
void celtIir(
  Int32List x,
  int xo,
  List<int> den,
  Int32List y,
  int yo,
  int n,
  int ord,
  Int16List mem,
) {
  assert(ord & 3 == 0);
  final rden = Int16List(ord);
  final yy = Int16List(n + ord);
  for (var i = 0; i < ord; i++) {
    rden[i] = den[ord - i - 1];
  }
  for (var i = 0; i < ord; i++) {
    yy[i] = -mem[ord - i - 1];
  }
  final sum = [0, 0, 0, 0];
  var i = 0;
  for (; i < n - 3; i += 4) {
    sum[0] = x[xo + i];
    sum[1] = x[xo + i + 1];
    sum[2] = x[xo + i + 2];
    sum[3] = x[xo + i + 3];
    xcorrKernel(rden, 0, yy, i, sum, ord);
    yy[i + ord] = -SROUND16(sum[0], sigShift);
    y[yo + i] = sum[0];
    sum[1] = s32(MAC16_16(sum[1], yy[i + ord], den[0]));
    yy[i + ord + 1] = -SROUND16(sum[1], sigShift);
    y[yo + i + 1] = sum[1];
    sum[2] = s32(MAC16_16(sum[2], yy[i + ord + 1], den[0]));
    sum[2] = s32(MAC16_16(sum[2], yy[i + ord], den[1]));
    yy[i + ord + 2] = -SROUND16(sum[2], sigShift);
    y[yo + i + 2] = sum[2];
    sum[3] = s32(MAC16_16(sum[3], yy[i + ord + 2], den[0]));
    sum[3] = s32(MAC16_16(sum[3], yy[i + ord + 1], den[1]));
    sum[3] = s32(MAC16_16(sum[3], yy[i + ord], den[2]));
    yy[i + ord + 3] = -SROUND16(sum[3], sigShift);
    y[yo + i + 3] = sum[3];
  }
  for (; i < n; i++) {
    var s = x[xo + i];
    for (var j = 0; j < ord; j++) {
      s -= MULT16_16(rden[j], yy[i + j]);
    }
    s = s32(s);
    yy[i + ord] = SROUND16(s, sigShift);
    y[yo + i] = s;
  }
  for (var k = 0; k < ord; k++) {
    mem[k] = y[yo + n - k - 1];
  }
}

/// C `_celt_autocorr`. Fills `ac[0..lag]`; returns the scaling shift.
int celtAutocorr(
  Int16List x,
  int xo,
  Int32List ac,
  List<int>? window,
  int overlap,
  int lag,
  int n,
) {
  final fastN = n - lag;
  final xx = Int16List(n);
  Int16List xptr;
  var xpo = 0;
  if (overlap == 0) {
    xptr = x;
    xpo = xo;
  } else {
    for (var i = 0; i < n; i++) {
      xx[i] = x[xo + i];
    }
    for (var i = 0; i < overlap; i++) {
      xx[i] = MULT16_16_Q15(x[xo + i], window![i]);
      xx[n - i - 1] = MULT16_16_Q15(x[xo + n - i - 1], window[i]);
    }
    xptr = xx;
  }
  var ac0 = 1 + (n << 7);
  if (n & 1 != 0) ac0 += MULT16_16(xptr[xpo], xptr[xpo]) >> 9;
  for (var i = n & 1; i < n; i += 2) {
    ac0 += MULT16_16(xptr[xpo + i], xptr[xpo + i]) >> 9;
    ac0 += MULT16_16(xptr[xpo + i + 1], xptr[xpo + i + 1]) >> 9;
  }
  ac0 = s32(ac0);
  var shift = celtIlog2(ac0) - 30 + 10;
  shift = shift ~/ 2;
  if (shift > 0) {
    for (var i = 0; i < n; i++) {
      xx[i] = PSHR32(xptr[xpo + i], shift);
    }
    xptr = xx;
    xpo = 0;
  } else {
    shift = 0;
  }
  celtPitchXcorr(xptr, xpo, xptr, xpo, ac, fastN, lag + 1);
  for (var k = 0; k <= lag; k++) {
    var d = 0;
    for (var i = k + fastN; i < n; i++) {
      d += xptr[xpo + i] * xptr[xpo + i - k];
    }
    ac[k] += d;
  }
  shift = 2 * shift;
  if (shift <= 0) ac[0] += SHL32(1, -shift);
  if (ac[0] < 268435456) {
    final shift2 = 29 - ac[0].bitLength;
    for (var i = 0; i <= lag; i++) {
      ac[i] = SHL32(ac[i], shift2);
    }
    shift -= shift2;
  } else if (ac[0] >= 536870912) {
    var shift2 = 1;
    if (ac[0] >= 1073741824) shift2++;
    for (var i = 0; i <= lag; i++) {
      ac[i] = ac[i] >> shift2;
    }
    shift += shift2;
  }
  return shift;
}
