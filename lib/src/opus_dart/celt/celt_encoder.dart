// Pure-Dart port of libopus celt/celt_encoder.c (v1.5.2, FIXED_POINT,
// DISABLE_FLOAT_API, so no tonality analysis input; no custom modes, no
// multistream surround energy mask or LFE).
//
// Copyright (c) 2007-2008 CSIRO, 2007-2010 Xiph.Org Foundation,
// 2008 Gregory Maxwell. Written by Jean-Marc Valin and Gregory Maxwell.
// BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'bands.dart';
import 'celt.dart';
import 'celt_decoder.dart' show opusBadArg, opusInternalError;
import 'entcode.dart';
import 'fixed.dart';
import 'mathops.dart';
import 'mdct.dart';
import 'modes.dart';
import 'pitch.dart';
import 'quant_bands.dart';
import 'rate.dart';
import 'vq.dart';

/// C `OPUS_BITRATE_MAX`.
const int opusBitrateMax = -1;

const List<int> _invTable = [
  255, 255, 156, 110, 86, 70, 59, 51, 45, 40, 37, 33, 31, 28, 26, 25, //
  23, 22, 21, 20, 19, 18, 17, 16, 16, 15, 15, 14, 13, 13, 12, 12,
  12, 12, 11, 11, 11, 10, 10, 10, 9, 9, 9, 9, 9, 9, 8, 8,
  8, 8, 8, 7, 7, 7, 7, 7, 7, 6, 6, 6, 6, 6, 6, 6,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 3, 3,
  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 2,
];

const List<int> _intensityThresholds = [
  1, 2, 3, 4, 5, 6, 7, 8, 16, 24, 36, 44, 50, 56, 62, 67, 72, 79, 88, 106, //
  134,
];
const List<int> _intensityHysteresis = [
  1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 3, 3, 4, 5, 6, 8, 8, //
];

/// C `celt_preemphasis` (fixed point, `clip` unused). Reads [n]/[upsample]
/// samples of channel-interleaved [pcm] (stride [cc]) from [pcmOff]; writes
/// [n] samples to [inp] from [inOff]. Returns the new filter memory.
int celtPreemphasis(Int16List pcm, int pcmOff, Int32List inp, int inOff, int n,
    int cc, int upsample, List<int> coef, int mem) {
  final coef0 = coef[0];
  var m = mem;
  if (coef[1] == 0 && upsample == 1) {
    for (var i = 0; i < n; i++) {
      final x = pcm[pcmOff + cc * i];
      inp[inOff + i] = SHL32(x, sigShift) - m;
      m = MULT16_16(coef0, x) >> (15 - sigShift);
    }
    return m;
  }
  final nu = n ~/ upsample;
  if (upsample != 1) inp.fillRange(inOff, inOff + n, 0);
  for (var i = 0; i < nu; i++) {
    inp[inOff + i * upsample] = pcm[pcmOff + cc * i];
  }
  for (var i = 0; i < n; i++) {
    final x = s16(inp[inOff + i]);
    inp[inOff + i] = SHL32(x, sigShift) - m;
    m = MULT16_16(coef0, x) >> (15 - sigShift);
  }
  return m;
}

/// C `OpusCustomEncoder` / `CELTEncoder`.
class CeltEncoder {
  /// C `celt_encoder_init`: [samplingRate] is the input rate (8/12/16/24/48
  /// kHz); [channels] 1 or 2.
  CeltEncoder(int samplingRate, this.channels)
      : mode = mode48000_960_120,
        _inMem = Int32List(channels * mode48000_960_120.overlap),
        _prefilterMem = Int32List(channels * combFilterMaxPeriod),
        _oldBandE = Int16List(channels * mode48000_960_120.nbEBands),
        _oldLogE = Int16List(channels * mode48000_960_120.nbEBands),
        _oldLogE2 = Int16List(channels * mode48000_960_120.nbEBands),
        _energyError = Int16List(channels * mode48000_960_120.nbEBands) {
    if (channels < 1 || channels > 2) {
      throw ArgumentError.value(channels, 'channels');
    }
    upsample = resamplingFactor(samplingRate);
    if (upsample == 0) throw ArgumentError.value(samplingRate, 'samplingRate');
    streamChannels = channels;
    end = mode.effEBands;
    reset();
  }

  final CeltMode mode;
  final int channels;
  int streamChannels = 1;
  bool forceIntra = false;
  bool disablePf = false;
  int complexity = 5;
  int upsample = 1;
  int start = 0;
  int end = 0;
  int bitrate = opusBitrateMax;
  bool vbr = false;
  bool constrainedVbr = true;
  int lossRate = 0;
  int lsbDepth = 24;
  bool disableInv = false;

  /// C `CELT_SET_SILK_INFO` (hybrid mode): SILK signal type and offset.
  int silkSignalType = 0;
  int silkOffset = 0;

  // ---- reset on OPUS_RESET_STATE ----
  /// Final range of the last encoded frame (C `OPUS_GET_FINAL_RANGE`).
  int rng = 0;
  int spreadDecision = spreadNormal;
  int delayedIntra = 1;
  final SpreadState _spread = SpreadState();
  int lastCodedBands = 0;
  int prefilterPeriod = 0;
  int prefilterGain = 0;
  int prefilterTapset = 0;
  int consecTransient = 0;
  final Int32List _preemphMemE = Int32List(2);
  int vbrReservoir = 0;
  int vbrDrift = 0;
  int vbrOffset = 0;
  int vbrCount = 0;
  int overlapMax = 0;
  int stereoSaving = 0;
  int intensity = 0;
  int specAvg = 0;
  final Int32List _inMem;
  final Int32List _prefilterMem;
  final Int16List _oldBandE;
  final Int16List _oldLogE;
  final Int16List _oldLogE2;
  final Int16List _energyError;

  /// C `OPUS_RESET_STATE`.
  void reset() {
    rng = 0;
    delayedIntra = 1;
    spreadDecision = spreadNormal;
    _spread
      ..average = 256
      ..hfAverage = 0
      ..tapsetDecision = 0;
    lastCodedBands = 0;
    prefilterPeriod = prefilterGain = prefilterTapset = 0;
    consecTransient = 0;
    silkSignalType = silkOffset = 0;
    _preemphMemE.fillRange(0, 2, 0);
    vbrReservoir = vbrDrift = vbrOffset = vbrCount = 0;
    overlapMax = stereoSaving = intensity = specAvg = 0;
    _inMem.fillRange(0, _inMem.length, 0);
    _prefilterMem.fillRange(0, _prefilterMem.length, 0);
    _oldBandE.fillRange(0, _oldBandE.length, 0);
    _oldLogE.fillRange(0, _oldLogE.length, -28672);
    _oldLogE2.fillRange(0, _oldLogE2.length, -28672);
    _energyError.fillRange(0, _energyError.length, 0);
  }

  /// C `CELT_SET_PREDICTION`.
  set prediction(int value) {
    disablePf = value <= 1;
    forceIntra = value == 0;
  }

  /// C `OPUS_SET_BITRATE` (CELT): -1 means maximum.
  void setBitrate(int value) {
    if (value <= 500 && value != opusBitrateMax) {
      throw ArgumentError.value(value, 'bitrate');
    }
    bitrate = value == opusBitrateMax ? value : imin(value, 260000 * channels);
  }

  // --------------------------------------------------------- analysis

  /// C `transient_analysis`. Returns (isTransient, tfEstimate, tfChan,
  /// weakTransient).
  static (bool, int, int, bool) _transientAnalysis(
      Int32List inp, int len, int c, bool allowWeakTransients, int tfChan) {
    final tmp = Int16List(len);
    var weakTransient = false;
    final forwardShift = allowWeakTransients ? 5 : 4;
    final len2 = len ~/ 2;
    var maskMetric = 0;
    for (var ch = 0; ch < c; ch++) {
      var mem0 = 0, mem1 = 0;
      for (var i = 0; i < len; i++) {
        final x = inp[i + ch * len] >> sigShift;
        final y = s32(mem0 + x);
        mem0 = s32(mem1 + y - SHL32(x, 1));
        mem1 = s32(x - (y >> 1));
        tmp[i] = SROUND16(y, 2);
      }
      tmp.fillRange(0, 12, 0);
      final shift = 14 - celtIlog2(imax(1, celtMaxabs16(tmp, 0, len)));
      if (shift != 0) {
        for (var i = 0; i < len; i++) {
          tmp[i] = SHL16(tmp[i], shift);
        }
      }
      var mean = 0;
      mem0 = 0;
      for (var i = 0; i < len2; i++) {
        final x2 = s16(PSHR32(
            MULT16_16(tmp[2 * i], tmp[2 * i]) +
                MULT16_16(tmp[2 * i + 1], tmp[2 * i + 1]),
            16));
        mean += x2;
        tmp[i] = mem0 + PSHR32(x2 - mem0, forwardShift);
        mem0 = tmp[i];
      }
      mean = s32(mean);
      mem0 = 0;
      var maxE = 0;
      for (var i = len2 - 1; i >= 0; i--) {
        tmp[i] = mem0 + PSHR32(tmp[i] - mem0, 3);
        mem0 = tmp[i];
        maxE = imax(maxE, mem0);
      }
      mean = MULT16_16(celtSqrt(mean), celtSqrt(MULT16_16(maxE, len2 >> 1)));
      final norm = SHL32(len2, 6 + 14) ~/ (epsilon + (mean >> 1));
      var unmask = 0;
      for (var i = 12; i < len2 - 5; i += 4) {
        final id = imax(0, imin(127, MULT16_32_Q15(tmp[i] + epsilon, norm)));
        unmask += _invTable[id];
      }
      unmask = 64 * unmask * 4 ~/ (6 * (len2 - 17));
      if (unmask > maskMetric) {
        tfChan = ch;
        maskMetric = unmask;
      }
    }
    var isTransient = maskMetric > 200;
    if (allowWeakTransients && isTransient && maskMetric < 600) {
      isTransient = false;
      weakTransient = true;
    }
    final tfMax = imax(0, celtSqrt(27 * maskMetric) - 42);
    final tfEstimate = celtSqrt(imax(
        0, SHL32(MULT16_16(113, imin(163, tfMax)), 14) - 37312528));
    return (isTransient, tfEstimate, tfChan, weakTransient);
  }

  static bool _patchTransientDecision(Int16List newE, Int16List oldE,
      int nbEBands, int start, int end, int c) {
    final spreadOld = Int16List(26);
    if (c == 1) {
      spreadOld[start] = oldE[start];
      for (var i = start + 1; i < end; i++) {
        spreadOld[i] = imax(spreadOld[i - 1] - 1024, oldE[i]);
      }
    } else {
      spreadOld[start] = imax(oldE[start], oldE[start + nbEBands]);
      for (var i = start + 1; i < end; i++) {
        spreadOld[i] = imax(
            spreadOld[i - 1] - 1024, imax(oldE[i], oldE[i + nbEBands]));
      }
    }
    for (var i = end - 2; i >= start; i--) {
      spreadOld[i] = imax(spreadOld[i], spreadOld[i + 1] - 1024);
    }
    var meanDiff = 0;
    for (var ch = 0; ch < c; ch++) {
      for (var i = imax(2, start); i < end - 1; i++) {
        final x1 = imax(0, newE[i + ch * nbEBands]);
        final x2 = imax(0, spreadOld[i]);
        meanDiff += imax(0, SUB16(x1, x2));
      }
    }
    meanDiff = meanDiff ~/ (c * (end - 1 - imax(2, start)));
    return meanDiff > 1024;
  }

  void _computeMdcts(int shortBlocks, Int32List inp, Int32List out, int c,
      int cc, int lm) {
    final overlap = mode.overlap;
    final int b, n, shift;
    if (shortBlocks != 0) {
      b = shortBlocks;
      n = mode.shortMdctSize;
      shift = mode.maxLM;
    } else {
      b = 1;
      n = mode.shortMdctSize << lm;
      shift = mode.maxLM - lm;
    }
    for (var ch = 0; ch < cc; ch++) {
      for (var i = 0; i < b; i++) {
        cltMdctForward(mode.mdct, inp, ch * (b * n + overlap) + i * n, out,
            i + ch * n * b, mode.window, overlap, shift, b);
      }
    }
    if (cc == 2 && c == 1) {
      for (var i = 0; i < b * n; i++) {
        out[i] = (out[i] >> 1) + (out[b * n + i] >> 1);
      }
    }
    if (upsample != 1) {
      for (var ch = 0; ch < c; ch++) {
        final bound = b * n ~/ upsample;
        for (var i = 0; i < bound; i++) {
          out[ch * b * n + i] = s32(out[ch * b * n + i] * upsample);
        }
        out.fillRange(ch * b * n + bound, (ch + 1) * b * n, 0);
      }
    }
  }

  static int _l1Metric(Int16List tmp, int n, int lm, int bias) {
    var l1 = 0;
    for (var i = 0; i < n; i++) {
      l1 += tmp[i].abs();
    }
    return MAC16_32_Q15(l1, lm * bias, l1);
  }

  int _tfAnalysis(int len, bool isTransient, Int32List tfRes, int lambda,
      Int16List x, int n0, int lm, int tfEstimate, int tfChan,
      Int32List importance) {
    final m = mode;
    final bias = MULT16_16_Q14(1311, imax(-4096, 8192 - tfEstimate));
    final metric = Int32List(len);
    final w = (m.eBands[len] - m.eBands[len - 1]) << lm;
    final tmp = Int16List(w);
    final tmp1 = Int16List(w);
    final path0 = Int32List(len);
    final path1 = Int32List(len);
    final t = isTransient ? 1 : 0;
    for (var i = 0; i < len; i++) {
      final n = (m.eBands[i + 1] - m.eBands[i]) << lm;
      final narrow = (m.eBands[i + 1] - m.eBands[i]) == 1;
      tmp.setRange(0, n, x, tfChan * n0 + (m.eBands[i] << lm));
      var l1 = _l1Metric(tmp, n, isTransient ? lm : 0, bias);
      var bestL1 = l1;
      var bestLevel = 0;
      if (isTransient && !narrow) {
        tmp1.setRange(0, n, tmp);
        haar1(tmp1, 0, n >> lm, 1 << lm);
        l1 = _l1Metric(tmp1, n, lm + 1, bias);
        if (l1 < bestL1) {
          bestL1 = l1;
          bestLevel = -1;
        }
      }
      for (var k = 0; k < lm + (isTransient || narrow ? 0 : 1); k++) {
        final b = isTransient ? lm - k - 1 : k + 1;
        haar1(tmp, 0, n >> k, 1 << k);
        l1 = _l1Metric(tmp, n, b, bias);
        if (l1 < bestL1) {
          bestL1 = l1;
          bestLevel = k + 1;
        }
      }
      metric[i] = isTransient ? 2 * bestLevel : -2 * bestLevel;
      if (narrow && (metric[i] == 0 || metric[i] == -2 * lm)) metric[i] -= 1;
    }
    int tab(int sel, int k) => tfSelectTable[lm * 8 + 4 * t + 2 * sel + k];
    final selcost = [0, 0];
    for (var sel = 0; sel < 2; sel++) {
      var cost0 = importance[0] * (metric[0] - 2 * tab(sel, 0)).abs();
      var cost1 = importance[0] * (metric[0] - 2 * tab(sel, 1)).abs() +
          (isTransient ? 0 : lambda);
      for (var i = 1; i < len; i++) {
        final curr0 = imin(cost0, cost1 + lambda);
        final curr1 = imin(cost0 + lambda, cost1);
        cost0 = curr0 + importance[i] * (metric[i] - 2 * tab(sel, 0)).abs();
        cost1 = curr1 + importance[i] * (metric[i] - 2 * tab(sel, 1)).abs();
      }
      selcost[sel] = imin(cost0, cost1);
    }
    final tfSelect = selcost[1] < selcost[0] && isTransient ? 1 : 0;
    var cost0 = importance[0] * (metric[0] - 2 * tab(tfSelect, 0)).abs();
    var cost1 = importance[0] * (metric[0] - 2 * tab(tfSelect, 1)).abs() +
        (isTransient ? 0 : lambda);
    for (var i = 1; i < len; i++) {
      int curr0, curr1;
      var from0 = cost0;
      var from1 = cost1 + lambda;
      if (from0 < from1) {
        curr0 = from0;
        path0[i] = 0;
      } else {
        curr0 = from1;
        path0[i] = 1;
      }
      from0 = cost0 + lambda;
      from1 = cost1;
      if (from0 < from1) {
        curr1 = from0;
        path1[i] = 0;
      } else {
        curr1 = from1;
        path1[i] = 1;
      }
      cost0 = curr0 + importance[i] * (metric[i] - 2 * tab(tfSelect, 0)).abs();
      cost1 = curr1 + importance[i] * (metric[i] - 2 * tab(tfSelect, 1)).abs();
    }
    tfRes[len - 1] = cost0 < cost1 ? 0 : 1;
    for (var i = len - 2; i >= 0; i--) {
      tfRes[i] = tfRes[i + 1] == 1 ? path1[i + 1] : path0[i + 1];
    }
    return tfSelect;
  }

  static void _tfEncode(int start, int end, bool isTransient, Int32List tfRes,
      int lm, int tfSelect, EcEnc enc) {
    var budget = enc.storage * 8;
    var tell = enc.tell();
    var logp = isTransient ? 2 : 4;
    final tfSelectRsv = lm > 0 && tell + logp + 1 <= budget ? 1 : 0;
    budget -= tfSelectRsv;
    var curr = 0, tfChanged = 0;
    for (var i = start; i < end; i++) {
      if (tell + logp <= budget) {
        enc.bitLogp(tfRes[i] ^ curr, logp);
        tell = enc.tell();
        curr = tfRes[i];
        tfChanged |= curr;
      } else {
        tfRes[i] = curr;
      }
      logp = isTransient ? 4 : 5;
    }
    final t = isTransient ? 1 : 0;
    if (tfSelectRsv != 0 &&
        tfSelectTable[lm * 8 + 4 * t + 0 + tfChanged] !=
            tfSelectTable[lm * 8 + 4 * t + 2 + tfChanged]) {
      enc.bitLogp(tfSelect, 1);
    } else {
      tfSelect = 0;
    }
    for (var i = start; i < end; i++) {
      tfRes[i] = tfSelectTable[lm * 8 + 4 * t + 2 * tfSelect + tfRes[i]];
    }
  }

  int _allocTrimAnalysis(Int16List x, Int16List bandLogE, int end, int lm,
      int c, int n0, int tfEstimate, int intensity, int equivRate) {
    final m = mode;
    var trim = 1280; // QCONST16(5.f, 8)
    if (equivRate < 64000) {
      trim = 1024;
    } else if (equivRate < 80000) {
      final frac = (equivRate - 64000) >> 10;
      trim = s16(1024 + 16 * frac);
    }
    if (c == 2) {
      var sum = 0;
      for (var i = 0; i < 8; i++) {
        final partial = celtInnerProd(x, m.eBands[i] << lm, x,
            n0 + (m.eBands[i] << lm), (m.eBands[i + 1] - m.eBands[i]) << lm);
        sum = ADD16(sum, s16(partial >> 18));
      }
      sum = s16(MULT16_16_Q15(4096, sum));
      sum = imin(1024, sum.abs());
      var minXC = sum;
      for (var i = 8; i < intensity; i++) {
        final partial = celtInnerProd(x, m.eBands[i] << lm, x,
            n0 + (m.eBands[i] << lm), (m.eBands[i + 1] - m.eBands[i]) << lm);
        minXC = imin(minXC, s16(partial >> 18).abs());
      }
      minXC = imin(1024, minXC.abs());
      var logXC = celtLog2(1049625 - MULT16_16(sum, sum));
      var logXC2 = imax(logXC >> 1, celtLog2(1049625 - MULT16_16(minXC, minXC)));
      logXC = s16(PSHR32(logXC - 6144, dbShift - 8));
      logXC2 = s16(PSHR32(logXC2 - 6144, dbShift - 8));
      trim = s16(trim + imax(-1024, MULT16_16_Q15(24576, logXC)));
      stereoSaving = s16(imin(stereoSaving + 64, -(logXC2 >> 1)));
    }
    var diff = 0;
    for (var ch = 0; ch < c; ch++) {
      for (var i = 0; i < end - 1; i++) {
        diff += bandLogE[i + ch * m.nbEBands] * (2 + 2 * i - end);
      }
    }
    diff = s32(diff) ~/ (c * (end - 1));
    trim = s16(trim - imax(-512, imin(512, ((diff + 1024) >> (dbShift - 8)) ~/ 6)));
    trim = s16(trim - 2 * (tfEstimate >> (14 - 8)));
    var trimIndex = PSHR32(trim, 8);
    return imax(0, imin(10, trimIndex));
  }

  bool _stereoAnalysis(Int16List x, int lm, int n0) {
    final m = mode;
    var sumLR = epsilon, sumMS = epsilon;
    for (var i = 0; i < 13; i++) {
      for (var j = m.eBands[i] << lm; j < m.eBands[i + 1] << lm; j++) {
        final l = x[j], r = x[n0 + j];
        sumLR += l.abs() + r.abs();
        sumMS += (l + r).abs() + (l - r).abs();
      }
    }
    sumMS = MULT16_32_Q15(23170, s32(sumMS));
    sumLR = s32(sumLR);
    var thetas = 13;
    if (lm <= 1) thetas -= 8;
    return MULT16_32_Q15((m.eBands[13] << (lm + 1)) + thetas, sumMS) >
        MULT16_32_Q15(m.eBands[13] << (lm + 1), sumLR);
  }

  static int _medianOf5(Int16List x, int o) {
    int t0, t1, t3, t4;
    final t2 = x[o + 2];
    if (x[o] > x[o + 1]) {
      t0 = x[o + 1];
      t1 = x[o];
    } else {
      t0 = x[o];
      t1 = x[o + 1];
    }
    if (x[o + 3] > x[o + 4]) {
      t3 = x[o + 4];
      t4 = x[o + 3];
    } else {
      t3 = x[o + 3];
      t4 = x[o + 4];
    }
    if (t0 > t3) {
      var tmp = t0;
      t0 = t3;
      t3 = tmp;
      tmp = t1;
      t1 = t4;
      t4 = tmp;
    }
    if (t2 > t1) {
      return t1 < t3 ? imin(t2, t3) : imin(t4, t1);
    }
    return t2 < t3 ? imin(t1, t3) : imin(t2, t4);
  }

  static int _medianOf3(Int16List x, int o) {
    int t0, t1;
    if (x[o] > x[o + 1]) {
      t0 = x[o + 1];
      t1 = x[o];
    } else {
      t0 = x[o];
      t1 = x[o + 1];
    }
    final t2 = x[o + 2];
    if (t1 < t2) return t1;
    if (t0 < t2) return t2;
    return t0;
  }

  /// C `dynalloc_analysis`. Returns (maxDepth, totBoost).
  (int, int) _dynallocAnalysis(
      Int16List bandLogE,
      Int16List bandLogE2,
      int start,
      int end,
      int c,
      Int32List offsets,
      bool isTransient,
      int lm,
      int effectiveBytes,
      Int32List importance,
      Int32List spreadWeight) {
    final nb = mode.nbEBands;
    final eBands = mode.eBands;
    final logN = mode.logN;
    var totBoost = 0;
    final follower = Int16List(c * nb);
    final noiseFloor = Int16List(c * nb);
    final bandLogE3 = Int16List(nb);
    offsets.fillRange(0, nb, 0);
    var maxDepth = -32666;
    for (var i = 0; i < end; i++) {
      noiseFloor[i] = MULT16_16(64, logN[i]) +
          512 +
          SHL16(9 - lsbDepth, dbShift) -
          SHL16(eMeans[i], 6) +
          MULT16_16(6, (i + 5) * (i + 5));
    }
    for (var ch = 0; ch < c; ch++) {
      for (var i = 0; i < end; i++) {
        maxDepth = s16(imax(maxDepth, bandLogE[ch * nb + i] - noiseFloor[i]));
      }
    }
    {
      final mask = Int16List(nb);
      final sig = Int16List(nb);
      for (var i = 0; i < end; i++) {
        mask[i] = bandLogE[i] - noiseFloor[i];
      }
      if (c == 2) {
        for (var i = 0; i < end; i++) {
          mask[i] = imax(mask[i], bandLogE[nb + i] - noiseFloor[i]);
        }
      }
      sig.setRange(0, end, mask);
      for (var i = 1; i < end; i++) {
        mask[i] = imax(mask[i], mask[i - 1] - 2048);
      }
      for (var i = end - 2; i >= 0; i--) {
        mask[i] = imax(mask[i], mask[i + 1] - 3072);
      }
      for (var i = 0; i < end; i++) {
        final smr = s16(sig[i] - imax(imax(0, maxDepth - 12288), mask[i]));
        final shift = -PSHR32(imax(-5120, imin(0, smr)), dbShift);
        spreadWeight[i] = 32 >> shift;
      }
    }
    if (effectiveBytes >= (30 + 5 * lm)) {
      var last = 0;
      for (var ch = 0; ch < c; ch++) {
        bandLogE3.setRange(0, end, bandLogE2, ch * nb);
        if (lm == 0) {
          for (var i = 0; i < imin(8, end); i++) {
            bandLogE3[i] = imax(bandLogE2[ch * nb + i], _oldBandE[ch * nb + i]);
          }
        }
        final f = ch * nb;
        follower[f] = bandLogE3[0];
        for (var i = 1; i < end; i++) {
          if (bandLogE3[i] > bandLogE3[i - 1] + 512) last = i;
          follower[f + i] = imin(follower[f + i - 1] + 1536, bandLogE3[i]);
        }
        for (var i = last - 1; i >= 0; i--) {
          follower[f + i] = imin(follower[f + i],
              imin(follower[f + i + 1] + 2048, bandLogE3[i]));
        }
        const offset = 1024;
        for (var i = 2; i < end - 2; i++) {
          follower[f + i] =
              imax(follower[f + i], _medianOf5(bandLogE3, i - 2) - offset);
        }
        var tmp = s16(_medianOf3(bandLogE3, 0) - offset);
        follower[f] = imax(follower[f], tmp);
        follower[f + 1] = imax(follower[f + 1], tmp);
        tmp = s16(_medianOf3(bandLogE3, end - 3) - offset);
        follower[f + end - 2] = imax(follower[f + end - 2], tmp);
        follower[f + end - 1] = imax(follower[f + end - 1], tmp);
        for (var i = 0; i < end; i++) {
          follower[f + i] = imax(follower[f + i], noiseFloor[i]);
        }
      }
      if (c == 2) {
        for (var i = start; i < end; i++) {
          follower[nb + i] = imax(follower[nb + i], follower[i] - 4096);
          follower[i] = imax(follower[i], follower[nb + i] - 4096);
          follower[i] = (imax(0, bandLogE[i] - follower[i]) +
                  imax(0, bandLogE[nb + i] - follower[nb + i])) >>
              1;
        }
      } else {
        for (var i = start; i < end; i++) {
          follower[i] = imax(0, bandLogE[i] - follower[i]);
        }
      }
      // follower = max(follower, surround_dynalloc) with no surround mask.
      for (var i = start; i < end; i++) {
        follower[i] = imax(follower[i], 0);
      }
      for (var i = start; i < end; i++) {
        importance[i] = PSHR32(13 * celtExp2(imin(follower[i], 4096)), 16);
      }
      if ((!vbr || constrainedVbr) && !isTransient) {
        for (var i = start; i < end; i++) {
          follower[i] = follower[i] >> 1;
        }
      }
      for (var i = start; i < end; i++) {
        if (i < 8) follower[i] *= 2;
        if (i >= 12) follower[i] = follower[i] >> 1;
      }
      for (var i = start; i < end; i++) {
        follower[i] = imin(follower[i], 4096);
        final width = c * (eBands[i + 1] - eBands[i]) << lm;
        int boost, boostBits;
        if (width < 6) {
          boost = follower[i] >> dbShift;
          boostBits = boost * width << bitRes;
        } else if (width > 48) {
          boost = (follower[i] * 8) >> dbShift;
          boostBits = (boost * width << bitRes) ~/ 8;
        } else {
          boost = (follower[i] * width ~/ 6) >> dbShift;
          boostBits = boost * 6 << bitRes;
        }
        if ((!vbr || (constrainedVbr && !isTransient)) &&
            (totBoost + boostBits) >> bitRes >> 3 > 2 * effectiveBytes ~/ 3) {
          final cap = (2 * effectiveBytes ~/ 3) << bitRes << 3;
          offsets[i] = cap - totBoost;
          totBoost = cap;
          break;
        } else {
          offsets[i] = boost;
          totBoost += boostBits;
        }
      }
    } else {
      for (var i = start; i < end; i++) {
        importance[i] = 13;
      }
    }
    return (maxDepth, totBoost);
  }

  /// C `run_prefilter`. Returns (pfOn, pitch, gain, qgain).
  (bool, int, int, int) _runPrefilter(Int32List inp, int cc, int n,
      int prefilterTapsetNew, bool enabled, int nbAvailableBytes) {
    final overlap = mode.overlap;
    const maxP = combFilterMaxPeriod;
    final pre = [for (var ch = 0; ch < cc; ch++) Int32List(n + maxP)];
    for (var ch = 0; ch < cc; ch++) {
      pre[ch].setRange(0, maxP, _prefilterMem, ch * maxP);
      pre[ch].setRange(maxP, maxP + n, inp, ch * (n + overlap) + overlap);
    }
    int pitchIndex, gain1;
    if (enabled) {
      final pitchBuf = Int16List((maxP + n) >> 1);
      pitchDownsample(pre, const [0, 0], pitchBuf, maxP + n, cc);
      pitchIndex = pitchSearch(pitchBuf, maxP >> 1, pitchBuf, 0, n,
          maxP - 3 * combFilterMinPeriod);
      pitchIndex = maxP - pitchIndex;
      (gain1, pitchIndex) = removeDoubling(pitchBuf, 0, maxP,
          combFilterMinPeriod, n, pitchIndex, prefilterPeriod, prefilterGain);
      if (pitchIndex > maxP - 2) pitchIndex = maxP - 2;
      gain1 = s16(MULT16_16_Q15(22938, gain1));
      if (lossRate > 2) gain1 >>= 1;
      if (lossRate > 4) gain1 >>= 1;
      if (lossRate > 8) gain1 = 0;
    } else {
      gain1 = 0;
      pitchIndex = combFilterMinPeriod;
    }
    var pfThreshold = 6554;
    if ((pitchIndex - prefilterPeriod).abs() * 10 > pitchIndex) {
      pfThreshold += 6554;
    }
    if (nbAvailableBytes < 25) pfThreshold += 3277;
    if (nbAvailableBytes < 35) pfThreshold += 3277;
    if (prefilterGain > 13107) pfThreshold -= 3277;
    if (prefilterGain > 18022) pfThreshold -= 3277;
    pfThreshold = imax(pfThreshold, 6554);
    bool pfOn;
    int qg;
    if (gain1 < pfThreshold) {
      gain1 = 0;
      pfOn = false;
      qg = 0;
    } else {
      if ((gain1 - prefilterGain).abs() < 3277) gain1 = prefilterGain;
      qg = ((gain1 + 1536) >> 10) ~/ 3 - 1;
      qg = imax(0, imin(7, qg));
      gain1 = 3072 * (qg + 1);
      pfOn = true;
    }
    for (var ch = 0; ch < cc; ch++) {
      final offset = mode.shortMdctSize - overlap;
      prefilterPeriod = imax(prefilterPeriod, combFilterMinPeriod);
      final o = ch * (n + overlap);
      inp.setRange(o, o + overlap, _inMem, ch * overlap);
      if (offset != 0) {
        combFilter(inp, o + overlap, pre[ch], maxP, prefilterPeriod,
            prefilterPeriod, offset, s16(-prefilterGain), s16(-prefilterGain),
            prefilterTapset, prefilterTapset, const [], 0);
      }
      combFilter(
          inp,
          o + overlap + offset,
          pre[ch],
          maxP + offset,
          prefilterPeriod,
          pitchIndex,
          n - offset,
          s16(-prefilterGain),
          s16(-gain1),
          prefilterTapset,
          prefilterTapsetNew,
          mode.window,
          overlap);
      _inMem.setRange(ch * overlap, (ch + 1) * overlap, inp, o + n);
      final pm = ch * maxP;
      if (n > maxP) {
        _prefilterMem.setRange(pm, pm + maxP, pre[ch], n);
      } else {
        _prefilterMem.setRange(pm, pm + maxP - n, _prefilterMem, pm + n);
        _prefilterMem.setRange(pm + maxP - n, pm + maxP, pre[ch], maxP);
      }
    }
    return (pfOn, pitchIndex, gain1, qg);
  }

  int _computeVbr(
      int baseTarget,
      int lm,
      int bitrate,
      int lastCodedBands,
      int c,
      int intensity,
      bool constrainedVbr,
      int stereoSaving,
      int totBoost,
      int tfEstimate,
      int maxDepth,
      int temporalVbr) {
    final nb = mode.nbEBands;
    final eBands = mode.eBands;
    final codedBands = lastCodedBands != 0 ? lastCodedBands : nb;
    var codedBins = eBands[codedBands] << lm;
    if (c == 2) codedBins += eBands[imin(intensity, codedBands)] << lm;
    var target = baseTarget;
    if (c == 2) {
      final codedStereoBands = imin(intensity, codedBands);
      final codedStereoDof =
          (eBands[codedStereoBands] << lm) - codedStereoBands;
      final maxFrac =
          DIV32_16(MULT16_16(26214, codedStereoDof), codedBins);
      stereoSaving = imin(stereoSaving, 256);
      target -= imin(
          MULT16_32_Q15(maxFrac, target),
          MULT16_16(stereoSaving - 26, codedStereoDof << bitRes) >> 8);
    }
    target += totBoost - (19 << lm);
    target += SHL32(MULT16_32_Q15(tfEstimate - 721, target), 1);
    {
      final bins = eBands[nb - 2] << lm;
      var floorDepth = MULT16_16(c * bins << bitRes, maxDepth) >> dbShift;
      floorDepth = imax(floorDepth, target >> 2);
      target = imin(target, floorDepth);
    }
    if (constrainedVbr) {
      target = baseTarget + MULT16_32_Q15(21955, target - baseTarget);
    }
    if (tfEstimate < 3277) {
      final amount =
          MULT16_16_Q15(3329, imax(0, imin(32000, 96000 - bitrate)));
      final tvbrFactor = MULT16_16(temporalVbr, amount) >> dbShift;
      target += MULT16_32_Q15(tvbrFactor, target);
    }
    return imin(2 * baseTarget, target);
  }

  // ----------------------------------------------------------- encode

  /// C `celt_encode_with_ec`. Encodes [frameSize] samples per channel of
  /// interleaved [pcm] (from [pcmOff]) into at most [nbCompressedBytes]
  /// bytes of [compressed] (from [outOff]); or continues the range coder
  /// [enc] (hybrid mode). Returns the packet length or a negative error.
  int encode(Int16List pcm, int pcmOff, int frameSize, Uint8List compressed,
      int outOff, int nbCompressedBytes,
      {EcEnc? enc}) {
    final nb = mode.nbEBands;
    final overlap = mode.overlap;
    final eBands = mode.eBands;
    final cc = channels;
    final c = streamChannels;
    final hybrid = start != 0;
    var tfEstimate = 0;
    if (nbCompressedBytes < 2) return opusBadArg;
    frameSize *= upsample;
    var lm = 0;
    for (; lm <= mode.maxLM; lm++) {
      if (mode.shortMdctSize << lm == frameSize) break;
    }
    if (lm > mode.maxLM) return opusBadArg;
    final m = 1 << lm;
    final n = m * mode.shortMdctSize;
    int tell, tell0Frac, nbFilledBytes;
    if (enc == null) {
      tell0Frac = tell = 1;
      nbFilledBytes = 0;
    } else {
      tell0Frac = enc.tellFrac();
      tell = enc.tell();
      nbFilledBytes = (tell + 4) >> 3;
    }
    nbCompressedBytes = imin(nbCompressedBytes, 1275);
    var nbAvailableBytes = nbCompressedBytes - nbFilledBytes;
    int vbrRate, effectiveBytes;
    if (vbr && bitrate != opusBitrateMax) {
      final den = mode.fs >> bitRes;
      vbrRate = (bitrate * frameSize + (den >> 1)) ~/ den;
      effectiveBytes = vbrRate >> (3 + bitRes);
    } else {
      vbrRate = 0;
      var tmp = bitrate * frameSize;
      if (tell > 1) tmp += tell * mode.fs;
      if (bitrate != opusBitrateMax) {
        nbCompressedBytes = imax(
            2, imin(nbCompressedBytes, (tmp + 4 * mode.fs) ~/ (8 * mode.fs)));
        enc?.shrink(nbCompressedBytes);
      }
      effectiveBytes = nbCompressedBytes - nbFilledBytes;
    }
    var equivRate = ((nbCompressedBytes * 8 * 50) << (3 - lm)) -
        (40 * c + 20) * ((400 >> lm) - 50);
    if (bitrate != opusBitrateMax) {
      equivRate =
          imin(equivRate, bitrate - (40 * c + 20) * ((400 >> lm) - 50));
    }
    enc ??= EcEnc(compressed, nbCompressedBytes, outOff);
    if (vbrRate > 0 && constrainedVbr) {
      final vbrBound = vbrRate;
      final maxAllowed = imin(
          imax(tell == 1 ? 2 : 0,
              (vbrRate + vbrBound - vbrReservoir) >> (bitRes + 3)),
          nbAvailableBytes);
      if (maxAllowed < nbAvailableBytes) {
        nbCompressedBytes = nbFilledBytes + maxAllowed;
        nbAvailableBytes = maxAllowed;
        enc.shrink(nbCompressedBytes);
      }
    }
    var totalBits = nbCompressedBytes * 8;
    var effEnd = end;
    if (effEnd > mode.effEBands) effEnd = mode.effEBands;
    final inp = Int32List(cc * (n + overlap));
    var sampleMax = imax(
        overlapMax, celtMaxabs16(pcm, pcmOff, c * (n - overlap) ~/ upsample));
    overlapMax = celtMaxabs16(
        pcm, pcmOff + c * (n - overlap) ~/ upsample, c * overlap ~/ upsample);
    sampleMax = imax(sampleMax, overlapMax);
    var silence = sampleMax == 0;
    if (tell == 1) {
      enc.bitLogp(silence ? 1 : 0, 15);
    } else {
      silence = false;
    }
    if (silence) {
      if (vbrRate > 0) {
        effectiveBytes = nbCompressedBytes =
            imin(nbCompressedBytes, nbFilledBytes + 2);
        totalBits = nbCompressedBytes * 8;
        nbAvailableBytes = 2;
        enc.shrink(nbCompressedBytes);
      }
      tell = nbCompressedBytes * 8;
      enc.nbitsTotal += tell - enc.tell();
    }
    for (var ch = 0; ch < cc; ch++) {
      _preemphMemE[ch] = celtPreemphasis(pcm, pcmOff + ch, inp,
          ch * (n + overlap) + overlap, n, cc, upsample, mode.preemph,
          _preemphMemE[ch]);
    }

    // Pitch pre-filter.
    var pitchIndex = combFilterMinPeriod;
    var gain1 = 0;
    final prefilterTapsetNew = _spread.tapsetDecision;
    final bool pfOn;
    {
      final enabled = nbAvailableBytes > 12 * c &&
          !hybrid &&
          !silence &&
          !disablePf &&
          complexity >= 5;
      final int qg;
      (pfOn, pitchIndex, gain1, qg) = _runPrefilter(
          inp, cc, n, prefilterTapsetNew, enabled, nbAvailableBytes);
      if (!pfOn) {
        if (!hybrid && tell + 16 <= totalBits) enc.bitLogp(0, 1);
      } else {
        enc.bitLogp(1, 1);
        pitchIndex += 1;
        final octave = ecIlog(pitchIndex) - 5;
        enc.uint(octave, 6);
        enc.bits(pitchIndex - (16 << octave), 4 + octave);
        pitchIndex -= 1;
        enc.bits(qg, 3);
        enc.icdf(prefilterTapsetNew, tapsetIcdf, 2);
      }
    }

    var isTransient = false;
    var shortBlocks = 0;
    var tfChan = 0;
    var weakTransient = false;
    if (complexity >= 1) {
      final allowWeak = hybrid && effectiveBytes < 15 && silkSignalType != 2;
      (isTransient, tfEstimate, tfChan, weakTransient) =
          _transientAnalysis(inp, n + overlap, cc, allowWeak, tfChan);
    }
    var transientGotDisabled = false;
    if (lm > 0 && enc.tell() + 3 <= totalBits) {
      if (isTransient) shortBlocks = m;
    } else {
      isTransient = false;
      transientGotDisabled = true;
    }
    final freq = Int32List(cc * n);
    final bandE = Int32List(nb * cc);
    final bandLogE = Int16List(nb * cc);
    final secondMdct = shortBlocks != 0 && complexity >= 8;
    final bandLogE2 = Int16List(c * nb);
    if (secondMdct) {
      _computeMdcts(0, inp, freq, c, cc, lm);
      computeBandEnergies(mode, freq, bandE, effEnd, c, lm);
      amp2Log2(mode, effEnd, end, bandE, bandLogE2, c);
      for (var ch = 0; ch < c; ch++) {
        for (var i = 0; i < end; i++) {
          bandLogE2[nb * ch + i] += SHL16(lm, dbShift) >> 1;
        }
      }
    }
    _computeMdcts(shortBlocks, inp, freq, c, cc, lm);
    if (cc == 2 && c == 1) tfChan = 0;
    computeBandEnergies(mode, freq, bandE, effEnd, c, lm);
    amp2Log2(mode, effEnd, end, bandE, bandLogE, c);

    var temporalVbr = 0;
    {
      var follow = -10240;
      var frameAvg = 0;
      final offset = shortBlocks != 0 ? SHL16(lm, dbShift) >> 1 : 0;
      for (var i = start; i < end; i++) {
        follow = s16(imax(follow - 1024, bandLogE[i] - offset));
        if (c == 2) follow = s16(imax(follow, bandLogE[i + nb] - offset));
        frameAvg += follow;
      }
      frameAvg = frameAvg ~/ (end - start);
      temporalVbr = SUB16(frameAvg, specAvg);
      temporalVbr = imin(3072, imax(-1536, temporalVbr));
      specAvg = s16(specAvg + MULT16_16_Q15(655, temporalVbr));
    }
    if (!secondMdct) bandLogE2.setRange(0, c * nb, bandLogE);
    if (lm > 0 &&
        enc.tell() + 3 <= totalBits &&
        !isTransient &&
        complexity >= 5 &&
        !hybrid) {
      if (_patchTransientDecision(bandLogE, _oldBandE, nb, start, end, c)) {
        isTransient = true;
        shortBlocks = m;
        _computeMdcts(shortBlocks, inp, freq, c, cc, lm);
        computeBandEnergies(mode, freq, bandE, effEnd, c, lm);
        amp2Log2(mode, effEnd, end, bandE, bandLogE, c);
        for (var ch = 0; ch < c; ch++) {
          for (var i = 0; i < end; i++) {
            bandLogE2[nb * ch + i] += SHL16(lm, dbShift) >> 1;
          }
        }
        tfEstimate = 3277;
      }
    }
    if (lm > 0 && enc.tell() + 3 <= totalBits) {
      enc.bitLogp(isTransient ? 1 : 0, 3);
    }
    final x = Int16List(c * n);
    normaliseBands(mode, freq, x, bandE, effEnd, c, m);
    final enableTfAnalysis =
        effectiveBytes >= 15 * c && !hybrid && complexity >= 2;
    final offsets = Int32List(nb);
    final importance = Int32List(nb);
    final spreadWeight = Int32List(nb);
    final (maxDepth, totBoost) = _dynallocAnalysis(bandLogE, bandLogE2, start,
        end, c, offsets, isTransient, lm, effectiveBytes, importance,
        spreadWeight);
    final tfRes = Int32List(nb);
    int tfSelect;
    if (enableTfAnalysis) {
      final lambda = imax(80, 20480 ~/ effectiveBytes + 2);
      tfSelect = _tfAnalysis(effEnd, isTransient, tfRes, lambda, x, n, lm,
          tfEstimate, tfChan, importance);
      for (var i = effEnd; i < end; i++) {
        tfRes[i] = tfRes[effEnd - 1];
      }
    } else if (hybrid && weakTransient) {
      tfRes.fillRange(0, end, 1);
      tfSelect = 0;
    } else if (hybrid && effectiveBytes < 15 && silkSignalType != 2) {
      tfRes.fillRange(0, end, 0);
      tfSelect = isTransient ? 1 : 0;
    } else {
      tfRes.fillRange(0, end, isTransient ? 1 : 0);
      tfSelect = 0;
    }
    final error = Int16List(c * nb);
    for (var ch = 0; ch < c; ch++) {
      for (var i = start; i < end; i++) {
        final k = i + ch * nb;
        if ((bandLogE[k] - _oldBandE[k]).abs() < 2048) {
          bandLogE[k] -= MULT16_16_Q15(_energyError[k], 8192);
        }
      }
    }
    delayedIntra = quantCoarseEnergy(
        mode,
        start,
        end,
        effEnd,
        bandLogE,
        _oldBandE,
        totalBits,
        error,
        enc,
        c,
        lm,
        nbAvailableBytes,
        forceIntra,
        delayedIntra,
        complexity >= 4,
        lossRate,
        false);
    _tfEncode(start, end, isTransient, tfRes, lm, tfSelect, enc);
    if (enc.tell() + 4 <= totalBits) {
      if (hybrid) {
        if (complexity == 0) {
          spreadDecision = spreadNone;
        } else if (isTransient) {
          spreadDecision = spreadNormal;
        } else {
          spreadDecision = spreadAggressive;
        }
      } else if (shortBlocks != 0 || complexity < 3 || nbAvailableBytes < 10 * c) {
        spreadDecision = complexity == 0 ? spreadNone : spreadNormal;
      } else {
        spreadDecision = spreadingDecision(mode, x, _spread, spreadDecision,
            pfOn && shortBlocks == 0, effEnd, c, m, spreadWeight);
      }
      enc.icdf(spreadDecision, spreadIcdf, 5);
    }
    final cap = Int32List(nb);
    initCaps(mode, cap, lm, c);
    var dynallocLogp = 6;
    totalBits <<= bitRes;
    var totalBoost = 0;
    tell = enc.tellFrac();
    for (var i = start; i < end; i++) {
      final width = c * (eBands[i + 1] - eBands[i]) << lm;
      final quanta = imin(width << bitRes, imax(6 << bitRes, width));
      var dynallocLoopLogp = dynallocLogp;
      var boost = 0;
      var j = 0;
      for (;
          tell + (dynallocLoopLogp << bitRes) < totalBits - totalBoost &&
              boost < cap[i];
          j++) {
        final flag = j < offsets[i];
        enc.bitLogp(flag ? 1 : 0, dynallocLoopLogp);
        tell = enc.tellFrac();
        if (!flag) break;
        boost += quanta;
        totalBoost += quanta;
        dynallocLoopLogp = 1;
      }
      if (j != 0) dynallocLogp = imax(2, dynallocLogp - 1);
      offsets[i] = boost;
    }
    var dualStereo = false;
    if (c == 2) {
      if (lm != 0) dualStereo = _stereoAnalysis(x, lm, n);
      intensity = hysteresisDecision(s16(equivRate ~/ 1000),
          _intensityThresholds, _intensityHysteresis, 21, intensity);
      intensity = imin(end, imax(start, intensity));
    }
    var allocTrim = 5;
    if (tell + (6 << bitRes) <= totalBits - totalBoost) {
      if (start > 0) {
        stereoSaving = 0;
        allocTrim = 5;
      } else {
        allocTrim = _allocTrimAnalysis(
            x, bandLogE, end, lm, c, n, tfEstimate, intensity, equivRate);
      }
      enc.icdf(allocTrim, trimIcdf, 7);
      tell = enc.tellFrac();
    }
    if (vbrRate > 0) {
      final lmDiff = mode.maxLM - lm;
      nbCompressedBytes = imin(nbCompressedBytes, 1275 >> (3 - lm));
      int baseTarget;
      if (!hybrid) {
        baseTarget = vbrRate - ((40 * c + 20) << bitRes);
      } else {
        baseTarget = imax(0, vbrRate - ((9 * c + 4) << bitRes));
      }
      if (constrainedVbr) baseTarget += vbrOffset >> lmDiff;
      int target;
      if (!hybrid) {
        target = _computeVbr(baseTarget, lm, equivRate, lastCodedBands, c,
            intensity, constrainedVbr, stereoSaving, totBoost, tfEstimate,
            maxDepth, temporalVbr);
      } else {
        target = baseTarget;
        if (silkOffset < 100) target += 12 << bitRes >> (3 - lm);
        if (silkOffset > 100) target -= 18 << bitRes >> (3 - lm);
        target += MULT16_16_Q14(tfEstimate - 4096, 50 << bitRes);
        if (tfEstimate > 11469) target = imax(target, 50 << bitRes);
      }
      target = target + tell;
      var minAllowed =
          ((tell + totalBoost + (1 << (bitRes + 3)) - 1) >> (bitRes + 3)) + 2;
      if (hybrid) {
        minAllowed = imax(
            minAllowed,
            (tell0Frac + (37 << bitRes) + totalBoost + (1 << (bitRes + 3)) - 1) >>
                (bitRes + 3));
      }
      nbAvailableBytes = (target + (1 << (bitRes + 2))) >> (bitRes + 3);
      nbAvailableBytes = imax(minAllowed, nbAvailableBytes);
      nbAvailableBytes = imin(nbCompressedBytes, nbAvailableBytes);
      var delta = target - vbrRate;
      target = nbAvailableBytes << (bitRes + 3);
      if (silence) {
        nbAvailableBytes = 2;
        target = 2 * 8 << bitRes;
        delta = 0;
      }
      int alpha;
      if (vbrCount < 970) {
        vbrCount++;
        alpha = s16(celtRcp(SHL32(vbrCount + 20, 16)));
      } else {
        alpha = 33; // QCONST16(.001f, 15)
      }
      if (constrainedVbr) vbrReservoir += target - vbrRate;
      if (constrainedVbr) {
        vbrDrift = s32(vbrDrift +
            MULT16_32_Q15(
                alpha, s32((delta * (1 << lmDiff)) - vbrOffset - vbrDrift)));
        vbrOffset = -vbrDrift;
      }
      if (constrainedVbr && vbrReservoir < 0) {
        final adjust = (-vbrReservoir) ~/ (8 << bitRes);
        nbAvailableBytes += silence ? 0 : adjust;
        vbrReservoir = 0;
      }
      nbCompressedBytes = imin(nbCompressedBytes, nbAvailableBytes);
      enc.shrink(nbCompressedBytes);
    }
    final fineQuant = Int32List(nb);
    final pulses = Int32List(nb);
    final finePriority = Int32List(nb);
    var bits = ((nbCompressedBytes * 8) << bitRes) - enc.tellFrac() - 1;
    final antiCollapseRsv =
        isTransient && lm >= 2 && bits >= ((lm + 2) << bitRes) ? 1 << bitRes : 0;
    bits -= antiCollapseRsv;
    final signalBandwidth = end - 1;
    final alloc = AllocResult()
      ..intensity = intensity
      ..dualStereo = dualStereo ? 1 : 0;
    final codedBands = cltComputeAllocation(mode, start, end, offsets, cap,
        allocTrim, alloc, bits, pulses, fineQuant, finePriority, c, lm, enc,
        true, lastCodedBands, signalBandwidth);
    intensity = alloc.intensity;
    if (lastCodedBands != 0) {
      lastCodedBands =
          imin(lastCodedBands + 1, imax(lastCodedBands - 1, codedBands));
    } else {
      lastCodedBands = codedBands;
    }
    quantFineEnergy(mode, start, end, _oldBandE, error, fineQuant, enc, c);
    final collapseMasks = Uint8List(c * nb);
    rng = quantAllBands(
        true,
        mode,
        start,
        end,
        x,
        c == 2 ? Int16List.sublistView(x, n) : null,
        collapseMasks,
        bandE,
        pulses,
        shortBlocks != 0,
        spreadDecision,
        alloc.dualStereo != 0,
        intensity,
        tfRes,
        nbCompressedBytes * (8 << bitRes) - antiCollapseRsv,
        alloc.balance,
        enc,
        lm,
        codedBands,
        rng,
        complexity,
        disableInv);
    if (antiCollapseRsv > 0) {
      enc.bits(consecTransient < 2 ? 1 : 0, 1);
    }
    quantEnergyFinalise(mode, start, end, _oldBandE, error, fineQuant,
        finePriority, nbCompressedBytes * 8 - enc.tell(), enc, c);
    _energyError.fillRange(0, _energyError.length, 0);
    for (var ch = 0; ch < c; ch++) {
      for (var i = start; i < end; i++) {
        _energyError[i + ch * nb] = imax(-16384, imin(16384, error[i + ch * nb]));
      }
    }
    if (silence) _oldBandE.fillRange(0, c * nb, -28672);
    prefilterPeriod = pitchIndex;
    prefilterGain = gain1;
    prefilterTapset = prefilterTapsetNew;
    if (cc == 2 && c == 1) _oldBandE.setRange(nb, 2 * nb, _oldBandE);
    if (!isTransient) {
      _oldLogE2.setRange(0, cc * nb, _oldLogE);
      _oldLogE.setRange(0, cc * nb, _oldBandE);
    } else {
      for (var i = 0; i < cc * nb; i++) {
        _oldLogE[i] = imin(_oldLogE[i], _oldBandE[i]);
      }
    }
    for (var ch = 0; ch < cc; ch++) {
      for (var i = 0; i < start; i++) {
        _oldBandE[ch * nb + i] = 0;
        _oldLogE[ch * nb + i] = _oldLogE2[ch * nb + i] = -28672;
      }
      for (var i = end; i < nb; i++) {
        _oldBandE[ch * nb + i] = 0;
        _oldLogE[ch * nb + i] = _oldLogE2[ch * nb + i] = -28672;
      }
    }
    if (isTransient || transientGotDisabled) {
      consecTransient++;
    } else {
      consecTransient = 0;
    }
    rng = enc.rng;
    enc.done();
    if (enc.error != 0) return opusInternalError;
    return nbCompressedBytes;
  }
}
