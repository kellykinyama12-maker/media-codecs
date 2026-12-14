// Pure-Dart port of libopus celt/vq.c (v1.5.2, FIXED_POINT, generic C):
// pyramid vector quantisation and spreading rotations.
//
// Copyright (c) 2007-2008 CSIRO, 2007-2009 Xiph.Org Foundation.
// Written by Jean-Marc Valin. BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'cwrs.dart';
import 'entcode.dart';
import 'fixed.dart';
import 'mathops.dart';
import 'pitch.dart';

const int spreadNone = 0;
const int spreadLight = 1;
const int spreadNormal = 2;
const int spreadAggressive = 3;

const List<int> _spreadFactor = [15, 10, 5];

void _expRotation1(Int16List x, int xo, int len, int stride, int c, int s) {
  final ms = -s;
  var p = xo;
  for (var i = 0; i < len - stride; i++) {
    final x1 = x[p], x2 = x[p + stride];
    x[p + stride] = PSHR32(MAC16_16(MULT16_16(c, x2), s, x1), 15);
    x[p++] = PSHR32(MAC16_16(MULT16_16(c, x1), ms, x2), 15);
  }
  p = xo + len - 2 * stride - 1;
  for (var i = len - 2 * stride - 1; i >= 0; i--) {
    final x1 = x[p], x2 = x[p + stride];
    x[p + stride] = PSHR32(MAC16_16(MULT16_16(c, x2), s, x1), 15);
    x[p--] = PSHR32(MAC16_16(MULT16_16(c, x1), ms, x2), 15);
  }
}

/// C `exp_rotation`.
void expRotation(
  Int16List x,
  int xo,
  int len,
  int dir,
  int stride,
  int k,
  int spread,
) {
  if (2 * k >= len || spread == spreadNone) return;
  final factor = _spreadFactor[spread - 1];
  final gain = s16(celtDiv(MULT16_16(q15One, len), len + factor * k));
  final theta = s16(HALF16(MULT16_16_Q15(gain, gain)));
  final c = celtCosNorm(theta);
  final s = celtCosNorm(SUB16(q15One, theta));
  var stride2 = 0;
  if (len >= 8 * stride) {
    stride2 = 1;
    while ((stride2 * stride2 + stride2) * stride + (stride >> 2) < len) {
      stride2++;
    }
  }
  len = len ~/ stride;
  for (var i = 0; i < stride; i++) {
    final o = xo + i * len;
    if (dir < 0) {
      if (stride2 != 0) _expRotation1(x, o, len, stride2, s, c);
      _expRotation1(x, o, len, 1, c, s);
    } else {
      _expRotation1(x, o, len, 1, c, s16(-s));
      if (stride2 != 0) _expRotation1(x, o, len, stride2, s, s16(-c));
    }
  }
}

void _normaliseResidual(
  Int32List iy,
  Int16List x,
  int xo,
  int n,
  int ryy,
  int gain,
) {
  final k = celtIlog2(ryy) >> 1;
  final t = VSHR32(ryy, 2 * (k - 7));
  final g = s16(MULT16_16_P15(celtRsqrtNorm(t), gain));
  for (var i = 0; i < n; i++) {
    x[xo + i] = PSHR32(MULT16_16(g, iy[i]), k + 1);
  }
}

int _extractCollapseMask(Int32List iy, int n, int b) {
  if (b <= 1) return 1;
  final n0 = n ~/ b;
  var mask = 0;
  for (var i = 0; i < b; i++) {
    var tmp = 0;
    for (var j = 0; j < n0; j++) {
      tmp |= iy[i * n0 + j];
    }
    if (tmp != 0) mask |= 1 << i;
  }
  return mask;
}

/// C `op_pvq_search_c`. Modifies [x] (absolute values); writes the pulse
/// vector to [iy]. Returns `yy` (opus_val16).
int opPvqSearch(Int16List x, int xo, Int32List iy, int k, int n) {
  final y = Int16List(n);
  final signx = Int32List(n);
  var sum = 0;
  for (var j = 0; j < n; j++) {
    signx[j] = x[xo + j] < 0 ? 1 : 0;
    x[xo + j] = x[xo + j].abs();
    iy[j] = 0;
  }
  var xy = 0;
  var yy = 0;
  var pulsesLeft = k;
  if (k > (n >> 1)) {
    for (var j = 0; j < n; j++) {
      sum += x[xo + j];
    }
    if (sum <= k) {
      x[xo] = 16384;
      for (var j = 1; j < n; j++) {
        x[xo + j] = 0;
      }
      sum = 16384;
    }
    final rcp = s16(MULT16_32_Q16(k, celtRcp(sum)));
    for (var j = 0; j < n; j++) {
      iy[j] = MULT16_16_Q15(x[xo + j], rcp);
      y[j] = iy[j];
      yy = s16(MAC16_16(yy, y[j], y[j]));
      xy = s32(MAC16_16(xy, x[xo + j], y[j]));
      y[j] *= 2;
      pulsesLeft -= iy[j];
    }
  }
  if (pulsesLeft > n + 3) {
    final tmp = s16(pulsesLeft);
    yy = s16(MAC16_16(yy, tmp, tmp));
    yy = s16(MAC16_16(yy, tmp, y[0]));
    iy[0] += pulsesLeft;
    pulsesLeft = 0;
  }
  for (var i = 0; i < pulsesLeft; i++) {
    final rshift = 1 + celtIlog2(k - pulsesLeft + i + 1);
    var bestId = 0;
    yy = ADD16(yy, 1);
    var rxy = s16((xy + x[xo]) >> rshift);
    var ryy = ADD16(yy, y[0]);
    rxy = s16(MULT16_16_Q15(rxy, rxy));
    var bestDen = ryy;
    var bestNum = rxy;
    for (var j = 1; j < n; j++) {
      rxy = s16((xy + x[xo + j]) >> rshift);
      ryy = ADD16(yy, y[j]);
      rxy = s16(MULT16_16_Q15(rxy, rxy));
      if (MULT16_16(bestDen, rxy) > MULT16_16(ryy, bestNum)) {
        bestDen = ryy;
        bestNum = rxy;
        bestId = j;
      }
    }
    xy = s32(xy + x[xo + bestId]);
    yy = ADD16(yy, y[bestId]);
    y[bestId] += 2;
    iy[bestId]++;
  }
  for (var j = 0; j < n; j++) {
    iy[j] = (iy[j] ^ -signx[j]) + signx[j];
  }
  return yy;
}

/// C `alg_quant`. Returns the collapse mask.
int algQuant(
  Int16List x,
  int xo,
  int n,
  int k,
  int spread,
  int b,
  EcEnc enc,
  int gain,
  bool resynth,
) {
  assert(k > 0 && n > 1);
  final iy = Int32List(n + 3);
  expRotation(x, xo, n, 1, b, k, spread);
  final yy = opPvqSearch(x, xo, iy, k, n);
  encodePulses(iy, 0, n, k, enc);
  if (resynth) {
    _normaliseResidual(iy, x, xo, n, yy, gain);
    expRotation(x, xo, n, -1, b, k, spread);
  }
  return _extractCollapseMask(iy, n, b);
}

/// C `alg_unquant`. Returns the collapse mask.
int algUnquant(
  Int16List x,
  int xo,
  int n,
  int k,
  int spread,
  int b,
  EcDec dec,
  int gain,
) {
  assert(k > 0 && n > 1);
  final iy = Int32List(n);
  final ryy = decodePulses(iy, 0, n, k, dec);
  _normaliseResidual(iy, x, xo, n, ryy, gain);
  expRotation(x, xo, n, -1, b, k, spread);
  return _extractCollapseMask(iy, n, b);
}

/// C `renormalise_vector`.
void renormaliseVector(Int16List x, int xo, int n, int gain) {
  final e = 1 + celtInnerProd(x, xo, x, xo, n);
  final k = celtIlog2(e) >> 1;
  final t = VSHR32(e, 2 * (k - 7));
  final g = s16(MULT16_16_P15(celtRsqrtNorm(t), gain));
  for (var i = 0; i < n; i++) {
    x[xo + i] = PSHR32(MULT16_16(g, x[xo + i]), k + 1);
  }
}

/// C `stereo_itheta`.
int stereoItheta(Int16List x, int xo, Int16List y, int yo, bool stereo, int n) {
  var emid = 1, eside = 1;
  if (stereo) {
    for (var i = 0; i < n; i++) {
      final m = ADD16(x[xo + i] >> 1, y[yo + i] >> 1);
      final s = SUB16(x[xo + i] >> 1, y[yo + i] >> 1);
      emid = MAC16_16(emid, m, m);
      eside = MAC16_16(eside, s, s);
    }
    emid = s32(emid);
    eside = s32(eside);
  } else {
    emid += celtInnerProd(x, xo, x, xo, n);
    eside += celtInnerProd(y, yo, y, yo, n);
  }
  final mid = celtSqrt(emid);
  final side = celtSqrt(eside);
  return MULT16_16_Q15(20861, celtAtan2p(side, mid));
}
