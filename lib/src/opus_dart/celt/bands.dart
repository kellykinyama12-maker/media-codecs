// Pure-Dart port of libopus celt/bands.c (v1.5.2, FIXED_POINT): band
// energies, normalisation, folding and the recursive band quantiser.
//
// Copyright (c) 2007-2008 CSIRO, 2007-2009 Xiph.Org Foundation,
// 2008-2009 Gregory Maxwell. Written by Jean-Marc Valin and Gregory Maxwell.
// BSD 3-clause licence: LICENSES/opus.txt.
//
// C pointers into celt_norm buffers are (Int16List, offset) pairs here; a
// null list stands for a NULL pointer.

import 'dart:typed_data';

import 'entcode.dart';
import 'fixed.dart';
import 'mathops.dart';
import 'modes.dart';
import 'pitch.dart';
import 'quant_bands.dart';
import 'rate.dart';
import 'vq.dart';

/// C `hysteresis_decision`.
int hysteresisDecision(
  int val,
  List<int> thresholds,
  List<int> hysteresis,
  int n,
  int prev,
) {
  var i = 0;
  for (; i < n; i++) {
    if (val < thresholds[i]) break;
  }
  if (i > prev && val < thresholds[prev] + hysteresis[prev]) i = prev;
  if (i < prev && val > thresholds[prev - 1] - hysteresis[prev - 1]) i = prev;
  return i;
}

/// C `celt_lcg_rand`.
@pragma('vm:prefer-inline')
int celtLcgRand(int seed) => (1664525 * seed + 1013904223) & 0xFFFFFFFF;

/// C `bitexact_cos`.
int bitexactCos(int x) {
  final tmp = (4096 + x * x) >> 13;
  var x2 = s16(tmp);
  x2 = s16(
    (32767 - x2) +
        FRAC_MUL16(x2, -7651 + FRAC_MUL16(x2, 8277 + FRAC_MUL16(-626, x2))),
  );
  return s16(1 + x2);
}

/// C `bitexact_log2tan`.
int bitexactLog2tan(int isin, int icos) {
  final lc = icos.bitLength;
  final ls = isin.bitLength;
  icos <<= 15 - lc;
  isin <<= 15 - ls;
  return (ls - lc) * (1 << 11) +
      FRAC_MUL16(isin, FRAC_MUL16(isin, -2597) + 7932) -
      FRAC_MUL16(icos, FRAC_MUL16(icos, -2597) + 7932);
}

/// C `compute_band_energies` (FIXED_POINT).
void computeBandEnergies(
  CeltMode m,
  Int32List x,
  Int32List bandE,
  int end,
  int c,
  int lm,
) {
  final eBands = m.eBands;
  final n = m.shortMdctSize << lm;
  for (var ch = 0; ch < c; ch++) {
    for (var i = 0; i < end; i++) {
      final maxval = celtMaxabs32(
        x,
        ch * n + (eBands[i] << lm),
        (eBands[i + 1] - eBands[i]) << lm,
      );
      if (maxval > 0) {
        final shift =
            celtIlog2(maxval) - 14 + (((m.logN[i] >> bitRes) + lm + 1) >> 1);
        var j = eBands[i] << lm;
        var sum = 0;
        final jEnd = eBands[i + 1] << lm;
        if (shift > 0) {
          do {
            final v = s16(x[j + ch * n] >> shift);
            sum += v * v;
          } while (++j < jEnd);
        } else {
          do {
            final v = s16(SHL32(x[j + ch * n], -shift));
            sum += v * v;
          } while (++j < jEnd);
        }
        bandE[i + ch * m.nbEBands] =
            epsilon + VSHR32(celtSqrt(s32(sum)), -shift);
      } else {
        bandE[i + ch * m.nbEBands] = epsilon;
      }
    }
  }
}

/// C `normalise_bands` (FIXED_POINT).
void normaliseBands(
  CeltMode m,
  Int32List freq,
  Int16List x,
  Int32List bandE,
  int end,
  int c,
  int mm,
) {
  final eBands = m.eBands;
  final n = mm * m.shortMdctSize;
  for (var ch = 0; ch < c; ch++) {
    for (var i = 0; i < end; i++) {
      final shift = celtZlog2(bandE[i + ch * m.nbEBands]) - 13;
      final e = s16(VSHR32(bandE[i + ch * m.nbEBands], shift));
      final g = s16(celtRcp(SHL32(e, 3)));
      for (var j = mm * eBands[i]; j < mm * eBands[i + 1]; j++) {
        x[j + ch * n] = MULT16_16_Q15(VSHR32(freq[j + ch * n], shift - 1), g);
      }
    }
  }
}

/// C `denormalise_bands`. Writes N = M*shortMdctSize values of [freq] from
/// [freqOff]; reads [x] from [xOff] and [bandLogE] from [eOff].
void denormaliseBands(
  CeltMode m,
  Int16List x,
  int xOff,
  Int32List freq,
  int freqOff,
  Int16List bandLogE,
  int eOff,
  int start,
  int end,
  int mm,
  int downsample,
  bool silence,
) {
  final eBands = m.eBands;
  final n = mm * m.shortMdctSize;
  var bound = mm * eBands[end];
  if (downsample != 1) bound = imin(bound, n ~/ downsample);
  if (silence) {
    bound = 0;
    start = end = 0;
  }
  var f = freqOff;
  var xp = xOff + mm * eBands[start];
  for (var i = 0; i < mm * eBands[start]; i++) {
    freq[f++] = 0;
  }
  for (var i = start; i < end; i++) {
    var j = mm * eBands[i];
    final bandEnd = mm * eBands[i + 1];
    final lg = SATURATE16(bandLogE[eOff + i] + SHL32(eMeans[i], 6));
    var shift = 16 - (lg >> dbShift);
    int g;
    if (shift > 31) {
      shift = 0;
      g = 0;
    } else {
      g = s16(celtExp2Frac(lg & ((1 << dbShift) - 1)));
    }
    if (shift < 0) {
      if (shift <= -2) {
        g = 16384;
        shift = -2;
      }
      do {
        freq[f++] = SHL32(MULT16_16(x[xp++], g), -shift);
      } while (++j < bandEnd);
    } else {
      do {
        freq[f++] = MULT16_16(x[xp++], g) >> shift;
      } while (++j < bandEnd);
    }
  }
  freq.fillRange(freqOff + bound, freqOff + n, 0);
}

/// C `anti_collapse`. [x] holds C channels of [size] values each.
void antiCollapse(
  CeltMode m,
  Int16List x,
  Uint8List collapseMasks,
  int lm,
  int c,
  int size,
  int start,
  int end,
  Int16List logE,
  Int16List prev1logE,
  Int16List prev2logE,
  Int32List pulses,
  int seed,
) {
  final nb = m.nbEBands;
  for (var i = start; i < end; i++) {
    final n0 = m.eBands[i + 1] - m.eBands[i];
    final depth = ((1 + pulses[i]) ~/ n0) >> lm;
    final thresh32 = celtExp2(s16(-SHL16(depth, 10 - bitRes))) >> 1;
    final thresh = s16(MULT16_32_Q15(16384, imin(32767, thresh32)));
    var t = n0 << lm;
    final shift = celtIlog2(t) >> 1;
    t = SHL32(t, (7 - shift) << 1);
    final sqrt1 = celtRsqrtNorm(t);
    for (var ch = 0; ch < c; ch++) {
      var prev1 = prev1logE[ch * nb + i];
      var prev2 = prev2logE[ch * nb + i];
      if (c == 1) {
        prev1 = imax(prev1, prev1logE[nb + i]);
        prev2 = imax(prev2, prev2logE[nb + i]);
      }
      var ediff = logE[ch * nb + i] - imin(prev1, prev2);
      ediff = imax(0, ediff);
      int r;
      if (ediff < 16384) {
        final r32 = celtExp2(s16(-ediff)) >> 1;
        r = s16(2 * imin(16383, r32));
      } else {
        r = 0;
      }
      if (lm == 3) r = s16(MULT16_16_Q14(23170, imin(23169, r)));
      r = s16(imin(thresh, r) >> 1);
      r = s16(MULT16_16_Q15(sqrt1, r) >> shift);
      final xo = ch * size + (m.eBands[i] << lm);
      var renormalize = false;
      for (var k = 0; k < 1 << lm; k++) {
        if (collapseMasks[i * c + ch] & (1 << k) == 0) {
          for (var j = 0; j < n0; j++) {
            seed = celtLcgRand(seed);
            x[xo + (j << lm) + k] = seed & 0x8000 != 0 ? r : -r;
          }
          renormalize = true;
        }
      }
      if (renormalize) renormaliseVector(x, xo, n0 << lm, q15One);
    }
  }
}

(int, int) _computeChannelWeights(int ex, int ey) {
  final minE = imin(ex, ey);
  ex = ex + minE ~/ 3;
  ey = ey + minE ~/ 3;
  final shift = celtIlog2(epsilon + imax(ex, ey)) - 14;
  return (s16(VSHR32(ex, shift)), s16(VSHR32(ey, shift)));
}

void _intensityStereo(
  CeltMode m,
  Int16List x,
  int xo,
  Int16List y,
  int yo,
  Int32List bandE,
  int bandId,
  int n,
) {
  final i = bandId;
  final shift = celtZlog2(imax(bandE[i], bandE[i + m.nbEBands])) - 13;
  final left = s16(VSHR32(bandE[i], shift));
  final right = s16(VSHR32(bandE[i + m.nbEBands], shift));
  final norm = s16(
    epsilon +
        celtSqrt(epsilon + MULT16_16(left, left) + MULT16_16(right, right)),
  );
  final a1 = DIV32_16(SHL32(left, 14), norm);
  final a2 = DIV32_16(SHL32(right, 14), norm);
  for (var j = 0; j < n; j++) {
    final l = x[xo + j], r = y[yo + j];
    x[xo + j] = MAC16_16(MULT16_16(a1, l), a2, r) >> 14;
  }
}

void _stereoSplit(Int16List x, int xo, Int16List y, int yo, int n) {
  for (var j = 0; j < n; j++) {
    final l = MULT16_16(23170, x[xo + j]);
    final r = MULT16_16(23170, y[yo + j]);
    x[xo + j] = (l + r) >> 15;
    y[yo + j] = (r - l) >> 15;
  }
}

void _stereoMerge(Int16List x, int xo, Int16List y, int yo, int mid, int n) {
  // C: dual_inner_prod(Y, X, Y, N, &xp, &side).
  var xp = 0, side = 0;
  for (var j = 0; j < n; j++) {
    final v = y[yo + j];
    xp += v * x[xo + j];
    side += v * v;
  }
  xp = MULT16_32_Q15(mid, s32(xp));
  side = s32(side);
  final mid2 = mid >> 1;
  final el = MULT16_16(mid2, mid2) + side - 2 * xp;
  final er = MULT16_16(mid2, mid2) + side + 2 * xp;
  if (er < 161061 || el < 161061) {
    y.setRange(yo, yo + n, x, xo);
    return;
  }
  var kl = celtIlog2(el) >> 1;
  var kr = celtIlog2(er) >> 1;
  var t = VSHR32(el, (kl - 7) << 1);
  final lgain = celtRsqrtNorm(t);
  t = VSHR32(er, (kr - 7) << 1);
  final rgain = celtRsqrtNorm(t);
  if (kl < 7) kl = 7;
  if (kr < 7) kr = 7;
  for (var j = 0; j < n; j++) {
    final l = s16(MULT16_16_P15(mid, x[xo + j]));
    final r = y[yo + j];
    x[xo + j] = PSHR32(MULT16_16(lgain, SUB16(l, r)), kl + 1);
    y[yo + j] = PSHR32(MULT16_16(rgain, ADD16(l, r)), kr + 1);
  }
}

/// In/out state of [spreadingDecision] (C `*average`, `*hf_average`,
/// `*tapset_decision`).
class SpreadState {
  int average = 0;
  int hfAverage = 0;
  int tapsetDecision = 0;
}

/// C `spreading_decision`.
int spreadingDecision(
  CeltMode m,
  Int16List x,
  SpreadState st,
  int lastDecision,
  bool updateHf,
  int end,
  int c,
  int mm,
  List<int> spreadWeight,
) {
  final eBands = m.eBands;
  var sum = 0, nbBands = 0, hfSum = 0;
  final n0 = mm * m.shortMdctSize;
  if (mm * (eBands[end] - eBands[end - 1]) <= 8) return spreadNone;
  for (var ch = 0; ch < c; ch++) {
    for (var i = 0; i < end; i++) {
      final xo = mm * eBands[i] + ch * n0;
      final n = mm * (eBands[i + 1] - eBands[i]);
      if (n <= 8) continue;
      var t0 = 0, t1 = 0, t2 = 0;
      for (var j = 0; j < n; j++) {
        final x2n = MULT16_16(MULT16_16_Q15(x[xo + j], x[xo + j]), n);
        if (x2n < 2048) t0++;
        if (x2n < 512) t1++;
        if (x2n < 128) t2++;
      }
      if (i > m.nbEBands - 4) hfSum += (32 * (t1 + t0)) ~/ n;
      final tmp =
          (2 * t2 >= n ? 1 : 0) + (2 * t1 >= n ? 1 : 0) + (2 * t0 >= n ? 1 : 0);
      sum += tmp * spreadWeight[i];
      nbBands += spreadWeight[i];
    }
  }
  if (updateHf) {
    if (hfSum != 0) hfSum = hfSum ~/ (c * (4 - m.nbEBands + end));
    st.hfAverage = (st.hfAverage + hfSum) >> 1;
    hfSum = st.hfAverage;
    if (st.tapsetDecision == 2) {
      hfSum += 4;
    } else if (st.tapsetDecision == 0) {
      hfSum -= 4;
    }
    if (hfSum > 22) {
      st.tapsetDecision = 2;
    } else if (hfSum > 18) {
      st.tapsetDecision = 1;
    } else {
      st.tapsetDecision = 0;
    }
  }
  sum = (sum << 8) ~/ nbBands;
  sum = (sum + st.average) >> 1;
  st.average = sum;
  sum = (3 * sum + (((3 - lastDecision) << 7) + 64) + 2) >> 2;
  if (sum < 80) return spreadAggressive;
  if (sum < 256) return spreadNormal;
  if (sum < 384) return spreadLight;
  return spreadNone;
}

const List<int> _orderyTable = [
  1, 0, //
  3, 0, 2, 1,
  7, 0, 4, 3, 6, 1, 5, 2,
  15, 0, 8, 7, 12, 3, 11, 4, 14, 1, 9, 6, 13, 2, 10, 5,
];

void _deinterleaveHadamard(
  Int16List x,
  int xo,
  int n0,
  int stride,
  bool hadamard,
) {
  final n = n0 * stride;
  final tmp = Int16List(n);
  if (hadamard) {
    final ordery = stride - 2;
    for (var i = 0; i < stride; i++) {
      for (var j = 0; j < n0; j++) {
        tmp[_orderyTable[ordery + i] * n0 + j] = x[xo + j * stride + i];
      }
    }
  } else {
    for (var i = 0; i < stride; i++) {
      for (var j = 0; j < n0; j++) {
        tmp[i * n0 + j] = x[xo + j * stride + i];
      }
    }
  }
  x.setRange(xo, xo + n, tmp);
}

void _interleaveHadamard(
  Int16List x,
  int xo,
  int n0,
  int stride,
  bool hadamard,
) {
  final n = n0 * stride;
  final tmp = Int16List(n);
  if (hadamard) {
    final ordery = stride - 2;
    for (var i = 0; i < stride; i++) {
      for (var j = 0; j < n0; j++) {
        tmp[j * stride + i] = x[xo + _orderyTable[ordery + i] * n0 + j];
      }
    }
  } else {
    for (var i = 0; i < stride; i++) {
      for (var j = 0; j < n0; j++) {
        tmp[j * stride + i] = x[xo + i * n0 + j];
      }
    }
  }
  x.setRange(xo, xo + n, tmp);
}

/// C `haar1`.
void haar1(Int16List x, int xo, int n0, int stride) {
  n0 >>= 1;
  for (var i = 0; i < stride; i++) {
    for (var j = 0; j < n0; j++) {
      final a = xo + stride * 2 * j + i;
      final b = xo + stride * (2 * j + 1) + i;
      final tmp1 = MULT16_16(23170, x[a]);
      final tmp2 = MULT16_16(23170, x[b]);
      x[a] = PSHR32(tmp1 + tmp2, 15);
      x[b] = PSHR32(tmp1 - tmp2, 15);
    }
  }
}

const List<int> _exp2Table8 = [
  16384, 17866, 19483, 21247, 23170, 25267, 27554, 30048, //
];

int _computeQn(int n, int b, int offset, int pulseCap, bool stereo) {
  var n2 = 2 * n - 1;
  if (stereo && n == 2) n2--;
  var qb = celtSudiv(b + n2 * offset, n2);
  qb = imin(b - pulseCap - (4 << bitRes), qb);
  qb = imin(8 << bitRes, qb);
  if (qb < (1 << bitRes >> 1)) return 1;
  var qn = _exp2Table8[qb & 0x7] >> (14 - (qb >> bitRes));
  qn = (qn + 1) >> 1 << 1;
  return qn;
}

/// C `struct band_ctx`.
class _BandCtx {
  _BandCtx();

  _BandCtx.copy(_BandCtx o)
    : encode = o.encode,
      resynth = o.resynth,
      m = o.m,
      i = o.i,
      intensity = o.intensity,
      spread = o.spread,
      tfChange = o.tfChange,
      ec = o.ec,
      remainingBits = o.remainingBits,
      bandE = o.bandE,
      seed = o.seed,
      thetaRound = o.thetaRound,
      disableInv = o.disableInv,
      avoidSplitNoise = o.avoidSplitNoise;

  bool encode = false;
  bool resynth = false;
  late CeltMode m;
  int i = 0;
  int intensity = 0;
  int spread = 0;
  int tfChange = 0;
  late EcCtx ec;
  int remainingBits = 0;
  Int32List? bandE;
  int seed = 0;
  int thetaRound = 0;
  bool disableInv = false;
  bool avoidSplitNoise = false;
}

/// C `struct split_ctx`.
class _SplitCtx {
  int inv = 0;
  int imid = 0;
  int iside = 0;
  int delta = 0;
  int itheta = 0;
  int qalloc = 0;
}

/// Returns the updated `*b`; `fill` is updated through [fillRef][0].
int _computeTheta(
  _BandCtx ctx,
  _SplitCtx sctx,
  Int16List x,
  int xo,
  Int16List? y,
  int yo,
  int n,
  int b,
  int bb,
  int b0,
  int lm,
  bool stereo,
  List<int> fillRef,
) {
  var itheta = 0;
  var inv = 0;
  final encode = ctx.encode;
  final m = ctx.m;
  final i = ctx.i;
  final ec = ctx.ec;
  final pulseCap = m.logN[i] + lm * (1 << bitRes);
  final offset =
      (pulseCap >> 1) -
      (stereo && n == 2 ? qthetaOffsetTwophase : qthetaOffset);
  var qn = _computeQn(n, b, offset, pulseCap, stereo);
  if (stereo && i >= ctx.intensity) qn = 1;
  if (encode) itheta = stereoItheta(x, xo, y!, yo, stereo, n);
  final tell = ec.tellFrac();
  int imid, iside, delta;
  if (qn != 1) {
    if (encode) {
      if (!stereo || ctx.thetaRound == 0) {
        itheta = (itheta * qn + 8192) >> 14;
        if (!stereo && ctx.avoidSplitNoise && itheta > 0 && itheta < qn) {
          final unquantized = (itheta * 16384) ~/ qn;
          imid = bitexactCos(s16(unquantized));
          iside = bitexactCos(s16(16384 - unquantized));
          delta = FRAC_MUL16((n - 1) << 7, bitexactLog2tan(iside, imid));
          if (delta > b) {
            itheta = qn;
          } else if (delta < -b) {
            itheta = 0;
          }
        }
      } else {
        final bias = itheta > 8192 ? 32767 ~/ qn : -32767 ~/ qn;
        final down = imin(qn - 1, imax(0, (itheta * qn + bias) >> 14));
        itheta = ctx.thetaRound < 0 ? down : down + 1;
      }
    }
    if (stereo && n > 2) {
      const p0 = 3;
      var xx = itheta;
      final x0 = qn ~/ 2;
      final ft = p0 * (x0 + 1) + x0;
      if (encode) {
        (ec as EcEnc).encode(
          xx <= x0 ? p0 * xx : (xx - 1 - x0) + (x0 + 1) * p0,
          xx <= x0 ? p0 * (xx + 1) : (xx - x0) + (x0 + 1) * p0,
          ft,
        );
      } else {
        final dec = ec as EcDec;
        final fs = dec.decode(ft);
        if (fs < (x0 + 1) * p0) {
          xx = fs ~/ p0;
        } else {
          xx = x0 + 1 + (fs - (x0 + 1) * p0);
        }
        dec.update(
          xx <= x0 ? p0 * xx : (xx - 1 - x0) + (x0 + 1) * p0,
          xx <= x0 ? p0 * (xx + 1) : (xx - x0) + (x0 + 1) * p0,
          ft,
        );
        itheta = xx;
      }
    } else if (b0 > 1 || stereo) {
      if (encode) {
        (ec as EcEnc).uint(itheta, qn + 1);
      } else {
        itheta = (ec as EcDec).uint(qn + 1);
      }
    } else {
      var fs = 1;
      final ft = ((qn >> 1) + 1) * ((qn >> 1) + 1);
      if (encode) {
        fs = itheta <= (qn >> 1) ? itheta + 1 : qn + 1 - itheta;
        final fl = itheta <= (qn >> 1)
            ? itheta * (itheta + 1) >> 1
            : ft - ((qn + 1 - itheta) * (qn + 2 - itheta) >> 1);
        (ec as EcEnc).encode(fl, fl + fs, ft);
      } else {
        final dec = ec as EcDec;
        var fl = 0;
        final fm = dec.decode(ft);
        if (fm < ((qn >> 1) * ((qn >> 1) + 1) >> 1)) {
          itheta = (isqrt32(8 * fm + 1) - 1) >> 1;
          fs = itheta + 1;
          fl = itheta * (itheta + 1) >> 1;
        } else {
          itheta = (2 * (qn + 1) - isqrt32(8 * (ft - fm - 1) + 1)) >> 1;
          fs = qn + 1 - itheta;
          fl = ft - ((qn + 1 - itheta) * (qn + 2 - itheta) >> 1);
        }
        dec.update(fl, fl + fs, ft);
      }
    }
    itheta = (itheta * 16384) ~/ qn;
    if (encode && stereo) {
      if (itheta == 0) {
        _intensityStereo(m, x, xo, y!, yo, ctx.bandE!, i, n);
      } else {
        _stereoSplit(x, xo, y!, yo, n);
      }
    }
  } else if (stereo) {
    if (encode) {
      inv = itheta > 8192 && !ctx.disableInv ? 1 : 0;
      if (inv != 0) {
        for (var j = 0; j < n; j++) {
          y![yo + j] = -y[yo + j];
        }
      }
      _intensityStereo(m, x, xo, y!, yo, ctx.bandE!, i, n);
    }
    if (b > 2 << bitRes && ctx.remainingBits > 2 << bitRes) {
      if (encode) {
        (ec as EcEnc).bitLogp(inv, 2);
      } else {
        inv = (ec as EcDec).bitLogp(2);
      }
    } else {
      inv = 0;
    }
    if (ctx.disableInv) inv = 0;
    itheta = 0;
  }
  final qalloc = ec.tellFrac() - tell;
  b -= qalloc;
  if (itheta == 0) {
    imid = 32767;
    iside = 0;
    fillRef[0] &= (1 << bb) - 1;
    delta = -16384;
  } else if (itheta == 16384) {
    imid = 0;
    iside = 32767;
    fillRef[0] &= ((1 << bb) - 1) << bb;
    delta = 16384;
  } else {
    imid = bitexactCos(s16(itheta));
    iside = bitexactCos(s16(16384 - itheta));
    delta = FRAC_MUL16((n - 1) << 7, bitexactLog2tan(iside, imid));
  }
  sctx.inv = inv;
  sctx.imid = imid;
  sctx.iside = iside;
  sctx.delta = delta;
  sctx.itheta = itheta;
  sctx.qalloc = qalloc;
  return b;
}

int _quantBandN1(
  _BandCtx ctx,
  Int16List x,
  int xo,
  Int16List? y,
  int yo,
  Int16List? lowbandOut,
  int lowbandOutOff,
) {
  final stereo = y != null;
  var cur = x;
  var co = xo;
  for (var c = 0; c < (stereo ? 2 : 1); c++) {
    var sign = 0;
    if (ctx.remainingBits >= 1 << bitRes) {
      if (ctx.encode) {
        sign = cur[co] < 0 ? 1 : 0;
        (ctx.ec as EcEnc).bits(sign, 1);
      } else {
        sign = (ctx.ec as EcDec).bits(1);
      }
      ctx.remainingBits -= 1 << bitRes;
    }
    if (ctx.resynth) cur[co] = sign != 0 ? -normScaling : normScaling;
    if (stereo) {
      cur = y;
      co = yo;
    }
  }
  if (lowbandOut != null) lowbandOut[lowbandOutOff] = x[xo] >> 4;
  return 1;
}

int _quantPartition(
  _BandCtx ctx,
  Int16List x,
  int xo,
  int n,
  int b,
  int bb,
  Int16List? lowband,
  int lowbandOff,
  int lm,
  int gain,
  int fill,
) {
  final b0 = bb;
  var cm = 0;
  final m = ctx.m;
  final i = ctx.i;
  final cache = m.cache.index[(lm + 1) * m.nbEBands + i];
  final cb = m.cache.bits;
  if (lm != -1 && b > cb[cache + cb[cache]] + 12 && n > 2) {
    final sctx = _SplitCtx();
    n >>= 1;
    final yo = xo + n;
    lm -= 1;
    if (bb == 1) fill = (fill & 1) | (fill << 1);
    bb = (bb + 1) >> 1;
    final fillRef = [fill];
    b = _computeTheta(
      ctx,
      sctx,
      x,
      xo,
      x,
      yo,
      n,
      b,
      bb,
      b0,
      lm,
      false,
      fillRef,
    );
    fill = fillRef[0];
    final mid = sctx.imid;
    final side = sctx.iside;
    var delta = sctx.delta;
    final itheta = sctx.itheta;
    final qalloc = sctx.qalloc;
    if (b0 > 1 && (itheta & 0x3fff) != 0) {
      if (itheta > 8192) {
        delta -= delta >> (4 - lm);
      } else {
        delta = imin(0, delta + (n << bitRes >> (5 - lm)));
      }
    }
    var mbits = imax(0, imin(b, (b - delta) ~/ 2));
    var sbits = b - mbits;
    ctx.remainingBits -= qalloc;
    final nextLowband2Off = lowbandOff + n;
    var rebalance = ctx.remainingBits;
    if (mbits >= sbits) {
      cm = _quantPartition(
        ctx,
        x,
        xo,
        n,
        mbits,
        bb,
        lowband,
        lowbandOff,
        lm,
        s16(MULT16_16_P15(gain, mid)),
        fill,
      );
      rebalance = mbits - (rebalance - ctx.remainingBits);
      if (rebalance > 3 << bitRes && itheta != 0) {
        sbits += rebalance - (3 << bitRes);
      }
      cm |=
          _quantPartition(
            ctx,
            x,
            yo,
            n,
            sbits,
            bb,
            lowband,
            nextLowband2Off,
            lm,
            s16(MULT16_16_P15(gain, side)),
            fill >> bb,
          ) <<
          (b0 >> 1);
    } else {
      cm =
          _quantPartition(
            ctx,
            x,
            yo,
            n,
            sbits,
            bb,
            lowband,
            nextLowband2Off,
            lm,
            s16(MULT16_16_P15(gain, side)),
            fill >> bb,
          ) <<
          (b0 >> 1);
      rebalance = sbits - (rebalance - ctx.remainingBits);
      if (rebalance > 3 << bitRes && itheta != 16384) {
        mbits += rebalance - (3 << bitRes);
      }
      cm |= _quantPartition(
        ctx,
        x,
        xo,
        n,
        mbits,
        bb,
        lowband,
        lowbandOff,
        lm,
        s16(MULT16_16_P15(gain, mid)),
        fill,
      );
    }
  } else {
    var q = bits2pulses(m, i, lm, b);
    var currBits = pulses2bits(m, i, lm, q);
    ctx.remainingBits -= currBits;
    while (ctx.remainingBits < 0 && q > 0) {
      ctx.remainingBits += currBits;
      q--;
      currBits = pulses2bits(m, i, lm, q);
      ctx.remainingBits -= currBits;
    }
    if (q != 0) {
      final k = getPulses(q);
      if (ctx.encode) {
        cm = algQuant(
          x,
          xo,
          n,
          k,
          ctx.spread,
          bb,
          ctx.ec as EcEnc,
          gain,
          ctx.resynth,
        );
      } else {
        cm = algUnquant(x, xo, n, k, ctx.spread, bb, ctx.ec as EcDec, gain);
      }
    } else if (ctx.resynth) {
      final cmMask = (1 << bb) - 1;
      fill &= cmMask;
      if (fill == 0) {
        x.fillRange(xo, xo + n, 0);
      } else {
        if (lowband == null) {
          for (var j = 0; j < n; j++) {
            ctx.seed = celtLcgRand(ctx.seed);
            x[xo + j] = s32(ctx.seed) >> 20;
          }
          cm = cmMask;
        } else {
          for (var j = 0; j < n; j++) {
            ctx.seed = celtLcgRand(ctx.seed);
            const tmp = 4; // QCONST16(1.0f/256, 10)
            x[xo + j] =
                lowband[lowbandOff + j] + (ctx.seed & 0x8000 != 0 ? tmp : -tmp);
          }
          cm = fill;
        }
        renormaliseVector(x, xo, n, gain);
      }
    }
  }
  return cm;
}

const List<int> _bitInterleaveTable = [
  0, 1, 1, 1, 2, 3, 3, 3, 2, 3, 3, 3, 2, 3, 3, 3, //
];
const List<int> _bitDeinterleaveTable = [
  0x00, 0x03, 0x0C, 0x0F, 0x30, 0x33, 0x3C, 0x3F, //
  0xC0, 0xC3, 0xCC, 0xCF, 0xF0, 0xF3, 0xFC, 0xFF,
];

int _quantBand(
  _BandCtx ctx,
  Int16List x,
  int xo,
  int n,
  int b,
  int bb,
  Int16List? lowband,
  int lowbandOff,
  int lm,
  Int16List? lowbandOut,
  int lowbandOutOff,
  int gain,
  Int16List? lowbandScratch,
  int scratchOff,
  int fill,
) {
  final n0 = n;
  var nB = n;
  var b0 = bb;
  var timeDivide = 0;
  var recombine = 0;
  final longBlocks = b0 == 1;
  var cm = 0;
  final encode = ctx.encode;
  var tfChange = ctx.tfChange;
  nB = nB ~/ bb;
  if (n == 1) {
    return _quantBandN1(ctx, x, xo, null, 0, lowbandOut, lowbandOutOff);
  }
  if (tfChange > 0) recombine = tfChange;
  if (lowbandScratch != null &&
      lowband != null &&
      (recombine != 0 || ((nB & 1) == 0 && tfChange < 0) || b0 > 1)) {
    lowbandScratch.setRange(scratchOff, scratchOff + n, lowband, lowbandOff);
    lowband = lowbandScratch;
    lowbandOff = scratchOff;
  }
  for (var k = 0; k < recombine; k++) {
    if (encode) haar1(x, xo, n >> k, 1 << k);
    if (lowband != null) haar1(lowband, lowbandOff, n >> k, 1 << k);
    fill =
        _bitInterleaveTable[fill & 0xF] | _bitInterleaveTable[fill >> 4] << 2;
  }
  bb >>= recombine;
  nB <<= recombine;
  while ((nB & 1) == 0 && tfChange < 0) {
    if (encode) haar1(x, xo, nB, bb);
    if (lowband != null) haar1(lowband, lowbandOff, nB, bb);
    fill |= fill << bb;
    bb <<= 1;
    nB >>= 1;
    timeDivide++;
    tfChange++;
  }
  b0 = bb;
  final nB0 = nB;
  if (b0 > 1) {
    if (encode) {
      _deinterleaveHadamard(
        x,
        xo,
        nB >> recombine,
        b0 << recombine,
        longBlocks,
      );
    }
    if (lowband != null) {
      _deinterleaveHadamard(
        lowband,
        lowbandOff,
        nB >> recombine,
        b0 << recombine,
        longBlocks,
      );
    }
  }
  cm = _quantPartition(
    ctx,
    x,
    xo,
    n,
    b,
    bb,
    lowband,
    lowbandOff,
    lm,
    gain,
    fill,
  );
  if (ctx.resynth) {
    if (b0 > 1) {
      _interleaveHadamard(x, xo, nB >> recombine, b0 << recombine, longBlocks);
    }
    nB = nB0;
    bb = b0;
    for (var k = 0; k < timeDivide; k++) {
      bb >>= 1;
      nB <<= 1;
      cm |= cm >> bb;
      haar1(x, xo, nB, bb);
    }
    for (var k = 0; k < recombine; k++) {
      cm = _bitDeinterleaveTable[cm];
      haar1(x, xo, n0 >> k, 1 << k);
    }
    bb <<= recombine;
    if (lowbandOut != null) {
      final nn = s16(celtSqrt(SHL32(n0, 22)));
      for (var j = 0; j < n0; j++) {
        lowbandOut[lowbandOutOff + j] = MULT16_16_Q15(nn, x[xo + j]);
      }
    }
    cm &= (1 << bb) - 1;
  }
  return cm;
}

int _quantBandStereo(
  _BandCtx ctx,
  Int16List x,
  int xo,
  Int16List y,
  int yo,
  int n,
  int b,
  int bb,
  Int16List? lowband,
  int lowbandOff,
  int lm,
  Int16List? lowbandOut,
  int lowbandOutOff,
  Int16List? lowbandScratch,
  int scratchOff,
  int fill,
) {
  var cm = 0;
  final encode = ctx.encode;
  final ec = ctx.ec;
  if (n == 1) return _quantBandN1(ctx, x, xo, y, yo, lowbandOut, lowbandOutOff);
  final origFill = fill;
  final sctx = _SplitCtx();
  final fillRef = [fill];
  b = _computeTheta(ctx, sctx, x, xo, y, yo, n, b, bb, bb, lm, true, fillRef);
  fill = fillRef[0];
  final inv = sctx.inv;
  final mid = sctx.imid;
  final side = sctx.iside;
  final delta = sctx.delta;
  final itheta = sctx.itheta;
  final qalloc = sctx.qalloc;
  int mbits, sbits;
  if (n == 2) {
    var sign = 0;
    mbits = b;
    sbits = 0;
    if (itheta != 0 && itheta != 16384) sbits = 1 << bitRes;
    mbits -= sbits;
    final c = itheta > 8192;
    ctx.remainingBits -= qalloc + sbits;
    final x2 = c ? y : x, x2o = c ? yo : xo;
    final y2 = c ? x : y, y2o = c ? xo : yo;
    if (sbits != 0) {
      if (encode) {
        sign = x2[x2o] * y2[y2o + 1] - x2[x2o + 1] * y2[y2o] < 0 ? 1 : 0;
        (ec as EcEnc).bits(sign, 1);
      } else {
        sign = (ec as EcDec).bits(1);
      }
    }
    sign = 1 - 2 * sign;
    cm = _quantBand(
      ctx,
      x2,
      x2o,
      n,
      mbits,
      bb,
      lowband,
      lowbandOff,
      lm,
      lowbandOut,
      lowbandOutOff,
      q15One,
      lowbandScratch,
      scratchOff,
      origFill,
    );
    y2[y2o] = -sign * x2[x2o + 1];
    y2[y2o + 1] = sign * x2[x2o];
    if (ctx.resynth) {
      x[xo] = MULT16_16_Q15(mid, x[xo]);
      x[xo + 1] = MULT16_16_Q15(mid, x[xo + 1]);
      y[yo] = MULT16_16_Q15(side, y[yo]);
      y[yo + 1] = MULT16_16_Q15(side, y[yo + 1]);
      var tmp = x[xo];
      x[xo] = SUB16(tmp, y[yo]);
      y[yo] = ADD16(tmp, y[yo]);
      tmp = x[xo + 1];
      x[xo + 1] = SUB16(tmp, y[yo + 1]);
      y[yo + 1] = ADD16(tmp, y[yo + 1]);
    }
  } else {
    mbits = imax(0, imin(b, (b - delta) ~/ 2));
    sbits = b - mbits;
    ctx.remainingBits -= qalloc;
    var rebalance = ctx.remainingBits;
    if (mbits >= sbits) {
      cm = _quantBand(
        ctx,
        x,
        xo,
        n,
        mbits,
        bb,
        lowband,
        lowbandOff,
        lm,
        lowbandOut,
        lowbandOutOff,
        q15One,
        lowbandScratch,
        scratchOff,
        fill,
      );
      rebalance = mbits - (rebalance - ctx.remainingBits);
      if (rebalance > 3 << bitRes && itheta != 0) {
        sbits += rebalance - (3 << bitRes);
      }
      cm |= _quantBand(
        ctx,
        y,
        yo,
        n,
        sbits,
        bb,
        null,
        0,
        lm,
        null,
        0,
        side,
        null,
        0,
        fill >> bb,
      );
    } else {
      cm = _quantBand(
        ctx,
        y,
        yo,
        n,
        sbits,
        bb,
        null,
        0,
        lm,
        null,
        0,
        side,
        null,
        0,
        fill >> bb,
      );
      rebalance = sbits - (rebalance - ctx.remainingBits);
      if (rebalance > 3 << bitRes && itheta != 16384) {
        mbits += rebalance - (3 << bitRes);
      }
      cm |= _quantBand(
        ctx,
        x,
        xo,
        n,
        mbits,
        bb,
        lowband,
        lowbandOff,
        lm,
        lowbandOut,
        lowbandOutOff,
        q15One,
        lowbandScratch,
        scratchOff,
        fill,
      );
    }
  }
  if (ctx.resynth) {
    if (n != 2) _stereoMerge(x, xo, y, yo, mid, n);
    if (inv != 0) {
      for (var j = 0; j < n; j++) {
        y[yo + j] = -y[yo + j];
      }
    }
  }
  return cm;
}

void _specialHybridFolding(
  CeltMode m,
  Int16List norm,
  int normOff,
  Int16List norm2,
  int norm2Off,
  int start,
  int mm,
  bool dualStereo,
) {
  final eBands = m.eBands;
  final n1 = mm * (eBands[start + 1] - eBands[start]);
  final n2 = mm * (eBands[start + 2] - eBands[start + 1]);
  norm.setRange(normOff + n1, normOff + n2, norm, normOff + 2 * n1 - n2);
  if (dualStereo) {
    norm2.setRange(norm2Off + n1, norm2Off + n2, norm2, norm2Off + 2 * n1 - n2);
  }
}

/// C `quant_all_bands`. [y] is null for mono. Returns the updated `*seed`.
int quantAllBands(
  bool encode,
  CeltMode m,
  int start,
  int end,
  Int16List x,
  Int16List? y,
  Uint8List collapseMasks,
  Int32List? bandE,
  Int32List pulses,
  bool shortBlocks,
  int spread,
  bool dualStereo,
  int intensity,
  Int32List tfRes,
  int totalBits,
  int balance,
  EcCtx ec,
  int lm,
  int codedBands,
  int seed,
  int complexity,
  bool disableInv,
) {
  final eBands = m.eBands;
  final mm = 1 << lm;
  final bb = shortBlocks ? mm : 1;
  final c = y != null ? 2 : 1;
  final thetaRdo = encode && y != null && !dualStereo && complexity >= 8;
  final resynth = !encode || thetaRdo;
  final normOffset = mm * eBands[start];
  final normLen = mm * eBands[m.nbEBands - 1] - normOffset;
  // C `_norm`: norm at 0, norm2 at normLen.
  final normBuf = Int16List(c * normLen);
  const norm = 0;
  final norm2 = normLen;
  final resynthAlloc = encode && resynth
      ? mm * (eBands[m.nbEBands] - eBands[m.nbEBands - 1])
      : 0;
  Int16List? lowbandScratch;
  var scratchOff = 0;
  if (encode && resynth) {
    lowbandScratch = Int16List(resynthAlloc);
  } else {
    lowbandScratch = x;
    scratchOff = mm * eBands[m.effEBands - 1];
  }
  final xSave = Int16List(resynthAlloc);
  final ySave = Int16List(resynthAlloc);
  final xSave2 = Int16List(resynthAlloc);
  final ySave2 = Int16List(resynthAlloc);
  final normSave2 = Int16List(resynthAlloc);
  var lowbandOffset = 0;
  var updateLowband = true;
  var ctx = _BandCtx()
    ..bandE = bandE
    ..ec = ec
    ..encode = encode
    ..intensity = intensity
    ..m = m
    ..seed = seed
    ..spread = spread
    ..disableInv = disableInv
    ..resynth = resynth
    ..thetaRound = 0
    ..avoidSplitNoise = bb > 1;

  for (var i = start; i < end; i++) {
    var effectiveLowband = -1;
    ctx.i = i;
    final last = i == end - 1;
    Int16List xb = x;
    var xo = mm * eBands[i];
    Int16List? yb = y;
    var yo = mm * eBands[i];
    final n = mm * eBands[i + 1] - mm * eBands[i];
    final tell = ec.tellFrac();
    if (i != start) balance -= tell;
    final remainingBits = totalBits - tell - 1;
    ctx.remainingBits = remainingBits;
    int b;
    if (i <= codedBands - 1) {
      final currBalance = celtSudiv(balance, imin(3, codedBands - i));
      b = imax(
        0,
        imin(16383, imin(remainingBits + 1, pulses[i] + currBalance)),
      );
    } else {
      b = 0;
    }
    if (resynth &&
        (mm * eBands[i] - n >= mm * eBands[start] || i == start + 1) &&
        (updateLowband || lowbandOffset == 0)) {
      lowbandOffset = i;
    }
    if (i == start + 1) {
      _specialHybridFolding(
        m,
        normBuf,
        norm,
        normBuf,
        norm2,
        start,
        mm,
        dualStereo,
      );
    }
    final tfChange = tfRes[i];
    ctx.tfChange = tfChange;
    if (i >= m.effEBands) {
      xb = normBuf;
      xo = norm;
      if (y != null) {
        yb = normBuf;
        yo = norm;
      }
      lowbandScratch = null;
    }
    if (last && !thetaRdo) lowbandScratch = null;
    int xCm, yCm;
    if (lowbandOffset != 0 &&
        (spread != spreadAggressive || bb > 1 || tfChange < 0)) {
      effectiveLowband = imax(0, mm * eBands[lowbandOffset] - normOffset - n);
      var foldStart = lowbandOffset;
      while (mm * eBands[--foldStart] > effectiveLowband + normOffset) {}
      var foldEnd = lowbandOffset - 1;
      while (++foldEnd < i &&
          mm * eBands[foldEnd] < effectiveLowband + normOffset + n) {}
      xCm = yCm = 0;
      var foldI = foldStart;
      do {
        xCm |= collapseMasks[foldI * c + 0];
        yCm |= collapseMasks[foldI * c + c - 1];
      } while (++foldI < foldEnd);
    } else {
      xCm = yCm = (1 << bb) - 1;
    }
    if (dualStereo && i == intensity) {
      dualStereo = false;
      if (resynth) {
        for (var j = 0; j < mm * eBands[i] - normOffset; j++) {
          normBuf[norm + j] = (normBuf[norm + j] + normBuf[norm2 + j]) >> 1;
        }
      }
    }
    final Int16List? lb = effectiveLowband != -1 ? normBuf : null;
    final lowOut = mm * eBands[i] - normOffset;
    if (dualStereo) {
      xCm = _quantBand(
        ctx,
        xb,
        xo,
        n,
        b ~/ 2,
        bb,
        lb,
        norm + effectiveLowband,
        lm,
        last ? null : normBuf,
        norm + lowOut,
        q15One,
        lowbandScratch,
        scratchOff,
        xCm,
      );
      yCm = _quantBand(
        ctx,
        yb!,
        yo,
        n,
        b ~/ 2,
        bb,
        lb,
        norm2 + effectiveLowband,
        lm,
        last ? null : normBuf,
        norm2 + lowOut,
        q15One,
        lowbandScratch,
        scratchOff,
        yCm,
      );
    } else {
      if (yb != null) {
        if (thetaRdo && i < intensity) {
          final enc = ec as EcEnc;
          final (w0, w1) = _computeChannelWeights(
            bandE![i],
            bandE[i + m.nbEBands],
          );
          final cm = xCm | yCm;
          final ecSave = enc.snapshot();
          final ctxSave = _BandCtx.copy(ctx);
          xSave.setRange(0, n, xb, xo);
          ySave.setRange(0, n, yb, yo);
          ctx.thetaRound = -1;
          xCm = _quantBandStereo(
            ctx,
            xb,
            xo,
            yb,
            yo,
            n,
            b,
            bb,
            lb,
            norm + effectiveLowband,
            lm,
            last ? null : normBuf,
            norm + lowOut,
            lowbandScratch,
            scratchOff,
            cm,
          );
          final dist0 =
              MULT16_32_Q15(w0, celtInnerProd(xSave, 0, xb, xo, n)) +
              MULT16_32_Q15(w1, celtInnerProd(ySave, 0, yb, yo, n));
          final cm2 = xCm;
          final ecSave2 = enc.snapshot();
          final ctxSave2 = _BandCtx.copy(ctx);
          xSave2.setRange(0, n, xb, xo);
          ySave2.setRange(0, n, yb, yo);
          if (!last) normSave2.setRange(0, n, normBuf, norm + lowOut);
          final nstartBytes = ecSave.offs;
          final nendBytes = ecSave.storage;
          final bytesBuf = ecSave.bufOffset + nstartBytes;
          final bytesSave = enc.buf.sublist(
            bytesBuf,
            bytesBuf + nendBytes - nstartBytes,
          );
          enc.restore(ecSave);
          ctx = _BandCtx.copy(ctxSave);
          xb.setRange(xo, xo + n, xSave);
          yb.setRange(yo, yo + n, ySave);
          if (i == start + 1) {
            _specialHybridFolding(
              m,
              normBuf,
              norm,
              normBuf,
              norm2,
              start,
              mm,
              dualStereo,
            );
          }
          ctx.thetaRound = 1;
          xCm = _quantBandStereo(
            ctx,
            xb,
            xo,
            yb,
            yo,
            n,
            b,
            bb,
            lb,
            norm + effectiveLowband,
            lm,
            last ? null : normBuf,
            norm + lowOut,
            lowbandScratch,
            scratchOff,
            cm,
          );
          final dist1 =
              MULT16_32_Q15(w0, celtInnerProd(xSave, 0, xb, xo, n)) +
              MULT16_32_Q15(w1, celtInnerProd(ySave, 0, yb, yo, n));
          if (dist0 >= dist1) {
            xCm = cm2;
            enc.restore(ecSave2);
            ctx = _BandCtx.copy(ctxSave2);
            xb.setRange(xo, xo + n, xSave2);
            yb.setRange(yo, yo + n, ySave2);
            if (!last) {
              normBuf.setRange(norm + lowOut, norm + lowOut + n, normSave2);
            }
            enc.buf.setRange(bytesBuf, bytesBuf + bytesSave.length, bytesSave);
          }
        } else {
          ctx.thetaRound = 0;
          xCm = _quantBandStereo(
            ctx,
            xb,
            xo,
            yb,
            yo,
            n,
            b,
            bb,
            lb,
            norm + effectiveLowband,
            lm,
            last ? null : normBuf,
            norm + lowOut,
            lowbandScratch,
            scratchOff,
            xCm | yCm,
          );
        }
      } else {
        xCm = _quantBand(
          ctx,
          xb,
          xo,
          n,
          b,
          bb,
          lb,
          norm + effectiveLowband,
          lm,
          last ? null : normBuf,
          norm + lowOut,
          q15One,
          lowbandScratch,
          scratchOff,
          xCm | yCm,
        );
      }
      yCm = xCm;
    }
    collapseMasks[i * c + 0] = xCm;
    collapseMasks[i * c + c - 1] = yCm;
    balance += pulses[i] + tell;
    updateLowband = b > (n << bitRes);
    ctx.avoidSplitNoise = false;
  }
  return ctx.seed;
}
