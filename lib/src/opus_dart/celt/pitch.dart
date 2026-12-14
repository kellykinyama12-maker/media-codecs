// Pure-Dart port of libopus celt/pitch.h + pitch.c (v1.5.2, FIXED_POINT,
// generic C kernels): pitch analysis and inner-product helpers.
//
// Copyright (c) 2007-2008 CSIRO, 2007-2009 Xiph.Org Foundation.
// Written by Jean-Marc Valin. BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'celt_lpc.dart';
import 'fixed.dart';
import 'mathops.dart';

/// C `xcorr_kernel_c`: accumulates 4 correlations of [x] against [y] at lags
/// 0..3 into [sum].
void xcorrKernel(
  Int16List x,
  int xo,
  Int16List y,
  int yo,
  List<int> sum,
  int len,
) {
  assert(len >= 3);
  var y3 = 0;
  var y0 = y[yo++];
  var y1 = y[yo++];
  var y2 = y[yo++];
  var s0 = sum[0], s1 = sum[1], s2 = sum[2], s3 = sum[3];
  var j = 0;
  for (; j < len - 3; j += 4) {
    var tmp = x[xo++];
    y3 = y[yo++];
    s0 += tmp * y0;
    s1 += tmp * y1;
    s2 += tmp * y2;
    s3 += tmp * y3;
    tmp = x[xo++];
    y0 = y[yo++];
    s0 += tmp * y1;
    s1 += tmp * y2;
    s2 += tmp * y3;
    s3 += tmp * y0;
    tmp = x[xo++];
    y1 = y[yo++];
    s0 += tmp * y2;
    s1 += tmp * y3;
    s2 += tmp * y0;
    s3 += tmp * y1;
    tmp = x[xo++];
    y2 = y[yo++];
    s0 += tmp * y3;
    s1 += tmp * y0;
    s2 += tmp * y1;
    s3 += tmp * y2;
  }
  if (j++ < len) {
    final tmp = x[xo++];
    y3 = y[yo++];
    s0 += tmp * y0;
    s1 += tmp * y1;
    s2 += tmp * y2;
    s3 += tmp * y3;
  }
  if (j++ < len) {
    final tmp = x[xo++];
    y0 = y[yo++];
    s0 += tmp * y1;
    s1 += tmp * y2;
    s2 += tmp * y3;
    s3 += tmp * y0;
  }
  if (j < len) {
    final tmp = x[xo++];
    y1 = y[yo++];
    s0 += tmp * y2;
    s1 += tmp * y3;
    s2 += tmp * y0;
    s3 += tmp * y1;
  }
  sum[0] = s32(s0);
  sum[1] = s32(s1);
  sum[2] = s32(s2);
  sum[3] = s32(s3);
}

/// C `celt_inner_prod_c`.
int celtInnerProd(Int16List x, int xo, Int16List y, int yo, int n) {
  var xy = 0;
  for (var i = 0; i < n; i++) {
    xy += x[xo + i] * y[yo + i];
  }
  return s32(xy);
}

/// C `dual_inner_prod_c`: returns (x.y01, x.y02).
(int, int) dualInnerProd(
  Int16List x,
  int xo,
  Int16List y,
  int y1o,
  int y2o,
  int n,
) {
  var xy1 = 0, xy2 = 0;
  for (var i = 0; i < n; i++) {
    final v = x[xo + i];
    xy1 += v * y[y1o + i];
    xy2 += v * y[y2o + i];
  }
  return (s32(xy1), s32(xy2));
}

/// C `celt_pitch_xcorr_c`. Returns `maxcorr`.
int celtPitchXcorr(
  Int16List x,
  int xo,
  Int16List y,
  int yo,
  Int32List xcorr,
  int len,
  int maxPitch,
) {
  assert(maxPitch > 0);
  var maxcorr = 1;
  final sum = [0, 0, 0, 0];
  var i = 0;
  for (; i < maxPitch - 3; i += 4) {
    sum[0] = sum[1] = sum[2] = sum[3] = 0;
    xcorrKernel(x, xo, y, yo + i, sum, len);
    xcorr[i] = sum[0];
    xcorr[i + 1] = sum[1];
    xcorr[i + 2] = sum[2];
    xcorr[i + 3] = sum[3];
    final m = imax(imax(sum[0], sum[1]), imax(sum[2], sum[3]));
    maxcorr = imax(maxcorr, m);
  }
  for (; i < maxPitch; i++) {
    final s = celtInnerProd(x, xo, y, yo + i, len);
    xcorr[i] = s;
    maxcorr = imax(maxcorr, s);
  }
  return maxcorr;
}

void _findBestPitch(
  Int32List xcorr,
  Int16List y,
  int yo,
  int len,
  int maxPitch,
  List<int> bestPitch,
  int yshift,
  int maxcorr,
) {
  var syy = 1;
  final bestNum = [-1, -1];
  final bestDen = [0, 0];
  final xshift = celtIlog2(maxcorr) - 14;
  bestPitch[0] = 0;
  bestPitch[1] = 1;
  for (var j = 0; j < len; j++) {
    syy += MULT16_16(y[yo + j], y[yo + j]) >> yshift;
  }
  for (var i = 0; i < maxPitch; i++) {
    if (xcorr[i] > 0) {
      final xcorr16 = s16(VSHR32(xcorr[i], xshift));
      final num = s16(MULT16_16_Q15(xcorr16, xcorr16));
      if (MULT16_32_Q15(num, bestDen[1]) > MULT16_32_Q15(bestNum[1], syy)) {
        if (MULT16_32_Q15(num, bestDen[0]) > MULT16_32_Q15(bestNum[0], syy)) {
          bestNum[1] = bestNum[0];
          bestDen[1] = bestDen[0];
          bestPitch[1] = bestPitch[0];
          bestNum[0] = num;
          bestDen[0] = syy;
          bestPitch[0] = i;
        } else {
          bestNum[1] = num;
          bestDen[1] = syy;
          bestPitch[1] = i;
        }
      }
    }
    syy +=
        (MULT16_16(y[yo + i + len], y[yo + i + len]) >> yshift) -
        (MULT16_16(y[yo + i], y[yo + i]) >> yshift);
    syy = imax(1, syy);
  }
}

void _celtFir5(Int16List x, List<int> num, int n) {
  final num0 = num[0], num1 = num[1], num2 = num[2], num3 = num[3];
  final num4 = num[4];
  var mem0 = 0, mem1 = 0, mem2 = 0, mem3 = 0, mem4 = 0;
  for (var i = 0; i < n; i++) {
    var sum = SHL32(x[i], sigShift);
    sum = MAC16_16(sum, num0, mem0);
    sum = MAC16_16(sum, num1, mem1);
    sum = MAC16_16(sum, num2, mem2);
    sum = MAC16_16(sum, num3, mem3);
    sum = MAC16_16(sum, num4, mem4);
    mem4 = mem3;
    mem3 = mem2;
    mem2 = mem1;
    mem1 = mem0;
    mem0 = x[i];
    x[i] = ROUND16(sum, sigShift);
  }
}

/// C `pitch_downsample`. [x] holds C channels (`celt_sig *x[]`), each read
/// from the matching [xOff].
void pitchDownsample(
  List<Int32List> x,
  List<int> xOff,
  Int16List xLp,
  int len,
  int c,
) {
  var tmp = q15One;
  const c1 = 26214; // QCONST16(.8f, 15)
  var maxabs = celtMaxabs32(x[0], xOff[0], len);
  if (c == 2) maxabs = imax(maxabs, celtMaxabs32(x[1], xOff[1], len));
  if (maxabs < 1) maxabs = 1;
  var shift = celtIlog2(maxabs) - 10;
  if (shift < 0) shift = 0;
  if (c == 2) shift++;
  final x0 = x[0], o0 = xOff[0];
  for (var i = 1; i < len >> 1; i++) {
    xLp[i] =
        (x0[o0 + 2 * i - 1] >> (shift + 2)) +
        (x0[o0 + 2 * i + 1] >> (shift + 2)) +
        (x0[o0 + 2 * i] >> (shift + 1));
  }
  xLp[0] = (x0[o0 + 1] >> (shift + 2)) + (x0[o0] >> (shift + 1));
  if (c == 2) {
    final x1 = x[1], o1 = xOff[1];
    for (var i = 1; i < len >> 1; i++) {
      xLp[i] +=
          (x1[o1 + 2 * i - 1] >> (shift + 2)) +
          (x1[o1 + 2 * i + 1] >> (shift + 2)) +
          (x1[o1 + 2 * i] >> (shift + 1));
    }
    xLp[0] += (x1[o1 + 1] >> (shift + 2)) + (x1[o1] >> (shift + 1));
  }
  final ac = Int32List(5);
  celtAutocorr(xLp, 0, ac, null, 0, 4, len >> 1);
  ac[0] += ac[0] >> 13;
  for (var i = 1; i <= 4; i++) {
    ac[i] -= MULT16_32_Q15(2 * i * i, ac[i]);
  }
  final lpc = Int16List(4);
  celtLpc(lpc, ac, 4);
  for (var i = 0; i < 4; i++) {
    tmp = s16(MULT16_16_Q15(29491, tmp));
    lpc[i] = MULT16_16_Q15(lpc[i], tmp);
  }
  final lpc2 = Int16List(5);
  lpc2[0] = lpc[0] + 3277;
  lpc2[1] = lpc[1] + MULT16_16_Q15(c1, lpc[0]);
  lpc2[2] = lpc[2] + MULT16_16_Q15(c1, lpc[1]);
  lpc2[3] = lpc[3] + MULT16_16_Q15(c1, lpc[2]);
  lpc2[4] = MULT16_16_Q15(c1, lpc[3]);
  _celtFir5(xLp, lpc2, len >> 1);
}

/// C `pitch_search`. Returns the pitch lag.
int pitchSearch(
  Int16List xLp,
  int xo,
  Int16List y,
  int yo,
  int len,
  int maxPitch,
) {
  assert(len > 0 && maxPitch > 0);
  final bestPitch = [0, 0];
  final lag = len + maxPitch;
  final xLp4 = Int16List(len >> 2);
  final yLp4 = Int16List(lag >> 2);
  final xcorr = Int32List(maxPitch >> 1);
  for (var j = 0; j < len >> 2; j++) {
    xLp4[j] = xLp[xo + 2 * j];
  }
  for (var j = 0; j < lag >> 2; j++) {
    yLp4[j] = y[yo + 2 * j];
  }
  final xmax = celtMaxabs16(xLp4, 0, len >> 2);
  final ymax = celtMaxabs16(yLp4, 0, lag >> 2);
  var shift = celtIlog2(imax(1, imax(xmax, ymax))) - 11;
  if (shift > 0) {
    for (var j = 0; j < len >> 2; j++) {
      xLp4[j] = xLp4[j] >> shift;
    }
    for (var j = 0; j < lag >> 2; j++) {
      yLp4[j] = yLp4[j] >> shift;
    }
    shift *= 2;
  } else {
    shift = 0;
  }
  var maxcorr = celtPitchXcorr(
    xLp4,
    0,
    yLp4,
    0,
    xcorr,
    len >> 2,
    maxPitch >> 2,
  );
  _findBestPitch(
    xcorr,
    yLp4,
    0,
    len >> 2,
    maxPitch >> 2,
    bestPitch,
    0,
    maxcorr,
  );
  maxcorr = 1;
  for (var i = 0; i < maxPitch >> 1; i++) {
    xcorr[i] = 0;
    if ((i - 2 * bestPitch[0]).abs() > 2 && (i - 2 * bestPitch[1]).abs() > 2) {
      continue;
    }
    var sum = 0;
    for (var j = 0; j < len >> 1; j++) {
      sum += MULT16_16(xLp[xo + j], y[yo + i + j]) >> shift;
    }
    sum = s32(sum);
    xcorr[i] = imax(-1, sum);
    maxcorr = imax(maxcorr, sum);
  }
  _findBestPitch(
    xcorr,
    y,
    yo,
    len >> 1,
    maxPitch >> 1,
    bestPitch,
    shift + 1,
    maxcorr,
  );
  var offset = 0;
  if (bestPitch[0] > 0 && bestPitch[0] < (maxPitch >> 1) - 1) {
    final a = xcorr[bestPitch[0] - 1];
    final b = xcorr[bestPitch[0]];
    final c = xcorr[bestPitch[0] + 1];
    if ((c - a) > MULT16_32_Q15(22938, b - a)) {
      offset = 1;
    } else if ((a - c) > MULT16_32_Q15(22938, b - c)) {
      offset = -1;
    }
  }
  return 2 * bestPitch[0] - offset;
}

int _computePitchGain(int xy, int xx, int yy) {
  if (xy == 0 || xx == 0 || yy == 0) return 0;
  final sx = celtIlog2(xx) - 14;
  final sy = celtIlog2(yy) - 14;
  var shift = sx + sy;
  var x2y2 = MULT16_16(VSHR32(xx, sx), VSHR32(yy, sy)) >> 14;
  if (shift & 1 != 0) {
    if (x2y2 < 32768) {
      x2y2 <<= 1;
      shift--;
    } else {
      x2y2 >>= 1;
      shift++;
    }
  }
  final den = celtRsqrtNorm(x2y2);
  var g = MULT16_32_Q15(den, xy);
  g = VSHR32(g, (shift >> 1) - 1);
  return s16(imin(g, q15One));
}

const List<int> _secondCheck = [0, 0, 3, 2, 3, 2, 5, 2, 3, 2, 3, 2, 5, 2, 3, 2];

/// C `remove_doubling`. [x] (from [xo]) is the C `x` pointer; [t0] is the
/// input `*T0_`. Returns (pitch gain, new `*T0_`).
(int, int) removeDoubling(
  Int16List x,
  int xo,
  int maxperiod,
  int minperiod,
  int n,
  int t0,
  int prevPeriod,
  int prevGain,
) {
  final minperiod0 = minperiod;
  maxperiod ~/= 2;
  minperiod ~/= 2;
  t0 ~/= 2;
  prevPeriod ~/= 2;
  n ~/= 2;
  xo += maxperiod;
  if (t0 >= maxperiod) t0 = maxperiod - 1;
  var t = t0;
  final yyLookup = Int32List(maxperiod + 1);
  final (xx, xy0) = dualInnerProd(x, xo, x, xo, xo - t0, n);
  var xy = xy0;
  yyLookup[0] = xx;
  var yy = xx;
  for (var i = 1; i <= maxperiod; i++) {
    yy =
        yy +
        MULT16_16(x[xo - i], x[xo - i]) -
        MULT16_16(x[xo + n - i], x[xo + n - i]);
    yyLookup[i] = imax(0, yy);
  }
  yy = yyLookup[t0];
  var bestXy = xy;
  var bestYy = yy;
  final g0 = _computePitchGain(xy, xx, yy);
  var g = g0;
  for (var k = 2; k <= 15; k++) {
    final t1 = (2 * t0 + k) ~/ (2 * k);
    if (t1 < minperiod) break;
    int t1b;
    if (k == 2) {
      t1b = t1 + t0 > maxperiod ? t0 : t0 + t1;
    } else {
      t1b = (2 * _secondCheck[k] * t0 + k) ~/ (2 * k);
    }
    final (a, b) = dualInnerProd(x, xo, x, xo - t1, xo - t1b, n);
    xy = (a + b) >> 1;
    yy = (yyLookup[t1] + yyLookup[t1b]) >> 1;
    final g1 = _computePitchGain(xy, xx, yy);
    int cont;
    if ((t1 - prevPeriod).abs() <= 1) {
      cont = prevGain;
    } else if ((t1 - prevPeriod).abs() <= 2 && 5 * k * k < t0) {
      cont = prevGain >> 1;
    } else {
      cont = 0;
    }
    var thresh = s16(imax(9830, MULT16_16_Q15(22938, g0) - cont));
    if (t1 < 3 * minperiod) {
      thresh = s16(imax(13107, MULT16_16_Q15(27853, g0) - cont));
    } else if (t1 < 2 * minperiod) {
      thresh = s16(imax(16384, MULT16_16_Q15(29491, g0) - cont));
    }
    if (g1 > thresh) {
      bestXy = xy;
      bestYy = yy;
      t = t1;
      g = g1;
    }
  }
  bestXy = imax(0, bestXy);
  int pg;
  if (bestYy <= bestXy) {
    pg = q15One;
  } else {
    pg = s16(fracDiv32(bestXy, bestYy + 1) >> 16);
  }
  final xcorr = [
    for (var k = 0; k < 3; k++) celtInnerProd(x, xo, x, xo - (t + k - 1), n),
  ];
  var offset = 0;
  if ((xcorr[2] - xcorr[0]) > MULT16_32_Q15(22938, xcorr[1] - xcorr[0])) {
    offset = 1;
  } else if ((xcorr[0] - xcorr[2]) >
      MULT16_32_Q15(22938, xcorr[1] - xcorr[2])) {
    offset = -1;
  }
  if (pg > g) pg = g;
  var t0Out = 2 * t + offset;
  if (t0Out < minperiod0) t0Out = minperiod0;
  return (pg, t0Out);
}
