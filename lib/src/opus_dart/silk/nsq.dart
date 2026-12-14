// Pure-Dart port of the libopus SILK noise shaping quantisers (v1.5.2,
// FIXED_POINT, generic C): NSQ.c, NSQ_del_dec.c and the NSQ.h inlines.
//
// Copyright (c) 2006-2011 Skype Limited. BSD 3-clause licence:
// LICENSES/opus.txt.

import 'dart:typed_data';

import 'decoder.dart' show SilkIndices, typeVoiced;
import 'nlsf.dart' show maxLpcOrder, silkLpcAnalysisFilter;
import 'sigproc.dart';
import 'tables.dart' show silk_Quantization_Offsets_Q10;

const int _maxFrameLength = 320;
const int _maxSubFrameLength = 80;
const int _nsqLpcBufLength = maxLpcOrder;
const int _maxShapeLpcOrder = 24;
const int _ltpOrder = 5;
const int _harmShapeFirTaps = 3;
const int _decisionDelay = 40;
const int _quantLevelAdjustQ10 = 80;

/// C `silk_nsq_state`.
class SilkNsqState {
  final Int16List xq = Int16List(2 * _maxFrameLength);
  final Int32List sLtpShpQ14 = Int32List(2 * _maxFrameLength);
  final Int32List sLpcQ14 = Int32List(_maxSubFrameLength + _nsqLpcBufLength);
  final Int32List sAr2Q14 = Int32List(_maxShapeLpcOrder);
  int sLfArShpQ14 = 0;
  int sDiffShpQ14 = 0;
  int lagPrev = 0;
  int sLtpBufIdx = 0;
  int sLtpShpBufIdx = 0;
  int randSeed = 0;
  int prevGainQ16 = 0;
  int rewhiteFlag = 0;

  /// Zeroes everything (C `silk_memset`); the encoder then sets
  /// [prevGainQ16] to 65536.
  void reset() {
    xq.fillRange(0, xq.length, 0);
    sLtpShpQ14.fillRange(0, sLtpShpQ14.length, 0);
    sLpcQ14.fillRange(0, sLpcQ14.length, 0);
    sAr2Q14.fillRange(0, sAr2Q14.length, 0);
    sLfArShpQ14 = sDiffShpQ14 = lagPrev = sLtpBufIdx = 0;
    sLtpShpBufIdx = randSeed = prevGainQ16 = rewhiteFlag = 0;
  }

  /// Struct copy (`*this = *o`).
  void copyFrom(SilkNsqState o) {
    xq.setAll(0, o.xq);
    sLtpShpQ14.setAll(0, o.sLtpShpQ14);
    sLpcQ14.setAll(0, o.sLpcQ14);
    sAr2Q14.setAll(0, o.sAr2Q14);
    sLfArShpQ14 = o.sLfArShpQ14;
    sDiffShpQ14 = o.sDiffShpQ14;
    lagPrev = o.lagPrev;
    sLtpBufIdx = o.sLtpBufIdx;
    sLtpShpBufIdx = o.sLtpShpBufIdx;
    randSeed = o.randSeed;
    prevGainQ16 = o.prevGainQ16;
    rewhiteFlag = o.rewhiteFlag;
  }
}

/// The `silk_encoder_state` fields read by the noise shaping quantisers.
class SilkNsqParams {
  int fsKHz;
  int nbSubfr;
  int frameLength;
  int subfrLength;
  int ltpMemLength;
  int predictLPCOrder;
  int shapingLPCOrder;
  int warpingQ16;
  int nStatesDelayedDecision;

  SilkNsqParams({
    this.fsKHz = 16,
    this.nbSubfr = 4,
    this.frameLength = 320,
    this.subfrLength = 80,
    this.ltpMemLength = 320,
    this.predictLPCOrder = 16,
    this.shapingLPCOrder = 24,
    this.warpingQ16 = 0,
    this.nStatesDelayedDecision = 1,
  });
}

/// C `silk_noise_shape_quantizer_short_prediction_c`; `buf[bo]` is the
/// newest sample.
@pragma('vm:prefer-inline')
int _shortPrediction(Int32List buf, int bo, Int16List coef, int co, int order) {
  var out = order >> 1;
  for (var j = 0; j < order; j++) {
    out = silk_SMLAWB(out, buf[bo - j], coef[co + j]);
  }
  return out;
}

int _offsetQ10(SilkIndices idx) =>
    silk_Quantization_Offsets_Q10[(idx.signalType >> 1) * 2 +
        idx.quantOffsetType];

/// C `silk_NSQ_c`.
void silkNsq(
  SilkNsqParams p,
  SilkNsqState nsq,
  SilkIndices psIndices,
  Int16List x16,
  int x16Off,
  Int8List pulses,
  int pulsesOff,
  Int16List predCoefQ12,
  Int16List ltpCoefQ14,
  Int16List arQ13,
  List<int> harmShapeGainQ14,
  List<int> tiltQ14,
  List<int> lfShpQ14,
  List<int> gainsQ16,
  List<int> pitchL,
  int lambdaQ10,
  int ltpScaleQ14,
) {
  nsq.randSeed = psIndices.seed;
  var lag = nsq.lagPrev;
  final offsetQ10 = _offsetQ10(psIndices);
  final lsfInterpolationFlag = psIndices.nlsfInterpCoefQ2 == 4 ? 0 : 1;
  final sLTPQ15 = Int32List(p.ltpMemLength + p.frameLength);
  final sLTP = Int16List(p.ltpMemLength + p.frameLength);
  final xScQ10 = Int32List(p.subfrLength);
  nsq.sLtpShpBufIdx = p.ltpMemLength;
  nsq.sLtpBufIdx = p.ltpMemLength;
  var pxq = p.ltpMemLength;
  for (var k = 0; k < p.nbSubfr; k++) {
    final aOff = ((k >> 1) | (1 - lsfInterpolationFlag)) * maxLpcOrder;
    final bOff = k * _ltpOrder;
    final arOff = k * _maxShapeLpcOrder;
    var harmShapeFirPackedQ14 = harmShapeGainQ14[k] >> 2;
    harmShapeFirPackedQ14 |= silk_LSHIFT(harmShapeGainQ14[k] >> 1, 16);
    nsq.rewhiteFlag = 0;
    if (psIndices.signalType == typeVoiced) {
      lag = pitchL[k];
      if ((k & (3 - (lsfInterpolationFlag << 1))) == 0) {
        final startIdx =
            p.ltpMemLength - lag - p.predictLPCOrder - _ltpOrder ~/ 2;
        silkLpcAnalysisFilter(
          sLTP,
          startIdx,
          nsq.xq,
          startIdx + k * p.subfrLength,
          predCoefQ12,
          aOff,
          p.ltpMemLength - startIdx,
          p.predictLPCOrder,
        );
        nsq.rewhiteFlag = 1;
        nsq.sLtpBufIdx = p.ltpMemLength;
      }
    }
    _nsqScaleStates(
      p,
      nsq,
      x16,
      x16Off,
      xScQ10,
      sLTP,
      sLTPQ15,
      k,
      ltpScaleQ14,
      gainsQ16,
      pitchL,
      psIndices.signalType,
    );
    _noiseShapeQuantizer(
      nsq,
      psIndices.signalType,
      xScQ10,
      pulses,
      pulsesOff,
      pxq,
      sLTPQ15,
      predCoefQ12,
      aOff,
      ltpCoefQ14,
      bOff,
      arQ13,
      arOff,
      lag,
      harmShapeFirPackedQ14,
      tiltQ14[k],
      lfShpQ14[k],
      gainsQ16[k],
      lambdaQ10,
      offsetQ10,
      p.subfrLength,
      p.shapingLPCOrder,
      p.predictLPCOrder,
    );
    x16Off += p.subfrLength;
    pulsesOff += p.subfrLength;
    pxq += p.subfrLength;
  }
  nsq.lagPrev = pitchL[p.nbSubfr - 1];
  nsq.xq.setRange(0, p.ltpMemLength, nsq.xq, p.frameLength);
  nsq.sLtpShpQ14.setRange(0, p.ltpMemLength, nsq.sLtpShpQ14, p.frameLength);
}

/// C `silk_noise_shape_quantizer` (NSQ.c).
void _noiseShapeQuantizer(
  SilkNsqState nsq,
  int signalType,
  Int32List xScQ10,
  Int8List pulses,
  int pulsesOff,
  int xqOff,
  Int32List sLTPQ15,
  Int16List aQ12,
  int aOff,
  Int16List bQ14,
  int bOff,
  Int16List arShpQ13,
  int arOff,
  int lag,
  int harmShapeFirPackedQ14,
  int tiltQ14,
  int lfShpQ14,
  int gainQ16,
  int lambdaQ10,
  int offsetQ10,
  int length,
  int shapingLPCOrder,
  int predictLPCOrder,
) {
  final xq = nsq.xq;
  final sLTPShp = nsq.sLtpShpQ14;
  final sLPC = nsq.sLpcQ14;
  final sAR2 = nsq.sAr2Q14;
  var shpLag = nsq.sLtpShpBufIdx - lag + _harmShapeFirTaps ~/ 2;
  var predLag = nsq.sLtpBufIdx - lag + _ltpOrder ~/ 2;
  final gainQ10 = gainQ16 >> 6;
  var psLPC = _nsqLpcBufLength - 1;
  for (var i = 0; i < length; i++) {
    nsq.randSeed = silk_RAND(nsq.randSeed);
    final lpcPredQ10 = _shortPrediction(
      sLPC,
      psLPC,
      aQ12,
      aOff,
      predictLPCOrder,
    );
    int ltpPredQ13;
    if (signalType == typeVoiced) {
      ltpPredQ13 = 2;
      for (var j = 0; j < _ltpOrder; j++) {
        ltpPredQ13 = silk_SMLAWB(
          ltpPredQ13,
          sLTPQ15[predLag - j],
          bQ14[bOff + j],
        );
      }
      predLag++;
    } else {
      ltpPredQ13 = 0;
    }

    // C `silk_NSQ_noise_shape_feedback_loop_c`.
    var tmp2 = nsq.sDiffShpQ14;
    var tmp1 = sAR2[0];
    sAR2[0] = tmp2;
    var nARQ12 = shapingLPCOrder >> 1;
    nARQ12 = silk_SMLAWB(nARQ12, tmp2, arShpQ13[arOff]);
    for (var j = 2; j < shapingLPCOrder; j += 2) {
      tmp2 = sAR2[j - 1];
      sAR2[j - 1] = tmp1;
      nARQ12 = silk_SMLAWB(nARQ12, tmp1, arShpQ13[arOff + j - 1]);
      tmp1 = sAR2[j];
      sAR2[j] = tmp2;
      nARQ12 = silk_SMLAWB(nARQ12, tmp2, arShpQ13[arOff + j]);
    }
    sAR2[shapingLPCOrder - 1] = tmp1;
    nARQ12 = silk_SMLAWB(nARQ12, tmp1, arShpQ13[arOff + shapingLPCOrder - 1]);
    nARQ12 = silk_LSHIFT(nARQ12, 1);

    nARQ12 = silk_SMLAWB(nARQ12, nsq.sLfArShpQ14, tiltQ14);
    var nLFQ12 = silk_SMULWB(sLTPShp[nsq.sLtpShpBufIdx - 1], lfShpQ14);
    nLFQ12 = silk_SMLAWT(nLFQ12, nsq.sLfArShpQ14, lfShpQ14);

    tmp1 = silk_SUB32_ovflw(silk_LSHIFT(lpcPredQ10, 2), nARQ12);
    tmp1 = silk_SUB32_ovflw(tmp1, nLFQ12);
    if (lag > 0) {
      var nLTPQ13 = silk_SMULWB(
        silk_ADD_SAT32(sLTPShp[shpLag], sLTPShp[shpLag - 2]),
        harmShapeFirPackedQ14,
      );
      nLTPQ13 = silk_SMLAWT(
        nLTPQ13,
        sLTPShp[shpLag - 1],
        harmShapeFirPackedQ14,
      );
      nLTPQ13 = silk_LSHIFT(nLTPQ13, 1);
      shpLag++;
      tmp2 = s32(ltpPredQ13 - nLTPQ13);
      tmp1 = silk_ADD32_ovflw(tmp2, silk_LSHIFT(tmp1, 1));
      tmp1 = silk_RSHIFT_ROUND(tmp1, 3);
    } else {
      tmp1 = silk_RSHIFT_ROUND(tmp1, 2);
    }

    var rQ10 = s32(xScQ10[i] - tmp1);
    if (nsq.randSeed < 0) rQ10 = -rQ10;
    rQ10 = silk_LIMIT(rQ10, -(31 << 10), 30 << 10);

    var q1Q10 = rQ10 - offsetQ10;
    var q1Q0 = q1Q10 >> 10;
    if (lambdaQ10 > 2048) {
      final rdoOffset = lambdaQ10 ~/ 2 - 512;
      if (q1Q10 > rdoOffset) {
        q1Q0 = (q1Q10 - rdoOffset) >> 10;
      } else if (q1Q10 < -rdoOffset) {
        q1Q0 = (q1Q10 + rdoOffset) >> 10;
      } else if (q1Q10 < 0) {
        q1Q0 = -1;
      } else {
        q1Q0 = 0;
      }
    }
    int q2Q10, rd1Q20, rd2Q20;
    if (q1Q0 > 0) {
      q1Q10 = (q1Q0 << 10) - _quantLevelAdjustQ10 + offsetQ10;
      q2Q10 = q1Q10 + 1024;
      rd1Q20 = silk_SMULBB(q1Q10, lambdaQ10);
      rd2Q20 = silk_SMULBB(q2Q10, lambdaQ10);
    } else if (q1Q0 == 0) {
      q1Q10 = offsetQ10;
      q2Q10 = q1Q10 + 1024 - _quantLevelAdjustQ10;
      rd1Q20 = silk_SMULBB(q1Q10, lambdaQ10);
      rd2Q20 = silk_SMULBB(q2Q10, lambdaQ10);
    } else if (q1Q0 == -1) {
      q2Q10 = offsetQ10;
      q1Q10 = q2Q10 - (1024 - _quantLevelAdjustQ10);
      rd1Q20 = silk_SMULBB(-q1Q10, lambdaQ10);
      rd2Q20 = silk_SMULBB(q2Q10, lambdaQ10);
    } else {
      q1Q10 = (q1Q0 << 10) + _quantLevelAdjustQ10 + offsetQ10;
      q2Q10 = q1Q10 + 1024;
      rd1Q20 = silk_SMULBB(-q1Q10, lambdaQ10);
      rd2Q20 = silk_SMULBB(-q2Q10, lambdaQ10);
    }
    var rrQ10 = rQ10 - q1Q10;
    rd1Q20 = silk_SMLABB(rd1Q20, rrQ10, rrQ10);
    rrQ10 = rQ10 - q2Q10;
    rd2Q20 = silk_SMLABB(rd2Q20, rrQ10, rrQ10);
    if (rd2Q20 < rd1Q20) q1Q10 = q2Q10;

    pulses[pulsesOff + i] = silk_RSHIFT_ROUND(q1Q10, 10);

    var excQ14 = q1Q10 << 4;
    if (nsq.randSeed < 0) excQ14 = -excQ14;

    final lpcExcQ14 = silk_ADD_LSHIFT32(excQ14, ltpPredQ13, 1);
    final xqQ14 = silk_ADD32_ovflw(lpcExcQ14, silk_LSHIFT(lpcPredQ10, 4));

    xq[xqOff + i] = silk_SAT16(
      silk_RSHIFT_ROUND(silk_SMULWW(xqQ14, gainQ10), 8),
    );

    psLPC++;
    sLPC[psLPC] = xqQ14;
    nsq.sDiffShpQ14 = silk_SUB_LSHIFT32(xqQ14, xScQ10[i], 4);
    final sLFARShpQ14 = silk_SUB32_ovflw(
      nsq.sDiffShpQ14,
      silk_LSHIFT(nARQ12, 2),
    );
    nsq.sLfArShpQ14 = sLFARShpQ14;

    sLTPShp[nsq.sLtpShpBufIdx] = silk_SUB32_ovflw(
      sLFARShpQ14,
      silk_LSHIFT(nLFQ12, 2),
    );
    sLTPQ15[nsq.sLtpBufIdx] = silk_LSHIFT(lpcExcQ14, 1);
    nsq.sLtpShpBufIdx++;
    nsq.sLtpBufIdx++;

    nsq.randSeed = silk_ADD32_ovflw(nsq.randSeed, pulses[pulsesOff + i]);
  }
  sLPC.setRange(0, _nsqLpcBufLength, sLPC, length);
}

/// C `silk_nsq_scale_states`.
void _nsqScaleStates(
  SilkNsqParams p,
  SilkNsqState nsq,
  Int16List x16,
  int x16Off,
  Int32List xScQ10,
  Int16List sLTP,
  Int32List sLTPQ15,
  int subfr,
  int ltpScaleQ14,
  List<int> gainsQ16,
  List<int> pitchL,
  int signalType,
) {
  final lag = pitchL[subfr];
  var invGainQ31 = silk_INVERSE32_varQ(silk_max(gainsQ16[subfr], 1), 47);
  final invGainQ26 = silk_RSHIFT_ROUND(invGainQ31, 5);
  for (var i = 0; i < p.subfrLength; i++) {
    xScQ10[i] = silk_SMULWW(x16[x16Off + i], invGainQ26);
  }
  if (nsq.rewhiteFlag != 0) {
    if (subfr == 0) {
      invGainQ31 = silk_LSHIFT(silk_SMULWB(invGainQ31, ltpScaleQ14), 2);
    }
    for (
      var i = nsq.sLtpBufIdx - lag - _ltpOrder ~/ 2;
      i < nsq.sLtpBufIdx;
      i++
    ) {
      sLTPQ15[i] = silk_SMULWB(invGainQ31, sLTP[i]);
    }
  }
  if (gainsQ16[subfr] != nsq.prevGainQ16) {
    final gainAdjQ16 = silk_DIV32_varQ(nsq.prevGainQ16, gainsQ16[subfr], 16);
    final shp = nsq.sLtpShpQ14;
    for (
      var i = nsq.sLtpShpBufIdx - p.ltpMemLength;
      i < nsq.sLtpShpBufIdx;
      i++
    ) {
      shp[i] = silk_SMULWW(gainAdjQ16, shp[i]);
    }
    if (signalType == typeVoiced && nsq.rewhiteFlag == 0) {
      for (
        var i = nsq.sLtpBufIdx - lag - _ltpOrder ~/ 2;
        i < nsq.sLtpBufIdx;
        i++
      ) {
        sLTPQ15[i] = silk_SMULWW(gainAdjQ16, sLTPQ15[i]);
      }
    }
    nsq.sLfArShpQ14 = silk_SMULWW(gainAdjQ16, nsq.sLfArShpQ14);
    nsq.sDiffShpQ14 = silk_SMULWW(gainAdjQ16, nsq.sDiffShpQ14);
    for (var i = 0; i < _nsqLpcBufLength; i++) {
      nsq.sLpcQ14[i] = silk_SMULWW(gainAdjQ16, nsq.sLpcQ14[i]);
    }
    for (var i = 0; i < _maxShapeLpcOrder; i++) {
      nsq.sAr2Q14[i] = silk_SMULWW(gainAdjQ16, nsq.sAr2Q14[i]);
    }
    nsq.prevGainQ16 = gainsQ16[subfr];
  }
}

// C `NSQ_del_dec_struct`, flattened into one Int32List per state in C field
// order so the partial struct copy (`memcpy` from word i) maps directly.
const int _ddSLPC = 0;
const int _ddRandState = _ddSLPC + _maxSubFrameLength + _nsqLpcBufLength;
const int _ddQ = _ddRandState + _decisionDelay;
const int _ddXq = _ddQ + _decisionDelay;
const int _ddPred = _ddXq + _decisionDelay;
const int _ddShape = _ddPred + _decisionDelay;
const int _ddSAR2 = _ddShape + _decisionDelay;
const int _ddLFAR = _ddSAR2 + _maxShapeLpcOrder;
const int _ddDiff = _ddLFAR + 1;
const int _ddSeed = _ddDiff + 1;
const int _ddSeedInit = _ddSeed + 1;
const int _ddRD = _ddSeedInit + 1;
const int _ddSize = _ddRD + 1;

// C `NSQ_sample_struct` (7 words; a pair per state).
const int _ssQ = 0;
const int _ssRD = 1;
const int _ssXq = 2;
const int _ssLFAR = 3;
const int _ssDiff = 4;
const int _ssShp = 5;
const int _ssLpcExc = 6;
const int _ssSize = 7;

/// C `silk_NSQ_del_dec_c`. Writes the winning seed to `psIndices.seed`.
void silkNsqDelDec(
  SilkNsqParams p,
  SilkNsqState nsq,
  SilkIndices psIndices,
  Int16List x16,
  int x16Off,
  Int8List pulses,
  int pulsesOff,
  Int16List predCoefQ12,
  Int16List ltpCoefQ14,
  Int16List arQ13,
  List<int> harmShapeGainQ14,
  List<int> tiltQ14,
  List<int> lfShpQ14,
  List<int> gainsQ16,
  List<int> pitchL,
  int lambdaQ10,
  int ltpScaleQ14,
) {
  final nStates = p.nStatesDelayedDecision;
  var lag = nsq.lagPrev;
  final delDec = List<Int32List>.generate(nStates, (_) => Int32List(_ddSize));
  for (var k = 0; k < nStates; k++) {
    final dd = delDec[k];
    dd[_ddSeed] = (k + psIndices.seed) & 3;
    dd[_ddSeedInit] = dd[_ddSeed];
    dd[_ddRD] = 0;
    dd[_ddLFAR] = nsq.sLfArShpQ14;
    dd[_ddDiff] = nsq.sDiffShpQ14;
    dd[_ddShape] = nsq.sLtpShpQ14[p.ltpMemLength - 1];
    dd.setRange(_ddSLPC, _ddSLPC + _nsqLpcBufLength, nsq.sLpcQ14);
    dd.setRange(_ddSAR2, _ddSAR2 + _maxShapeLpcOrder, nsq.sAr2Q14);
  }
  final offsetQ10 = _offsetQ10(psIndices);
  final smplBufIdx = [0];
  var decisionDelay = silk_min(_decisionDelay, p.subfrLength);
  if (psIndices.signalType == typeVoiced) {
    for (var k = 0; k < p.nbSubfr; k++) {
      decisionDelay = silk_min(decisionDelay, pitchL[k] - _ltpOrder ~/ 2 - 1);
    }
  } else if (lag > 0) {
    decisionDelay = silk_min(decisionDelay, lag - _ltpOrder ~/ 2 - 1);
  }
  final lsfInterpolationFlag = psIndices.nlsfInterpCoefQ2 == 4 ? 0 : 1;
  final sLTPQ15 = Int32List(p.ltpMemLength + p.frameLength);
  final sLTP = Int16List(p.ltpMemLength + p.frameLength);
  final xScQ10 = Int32List(p.subfrLength);
  final delayedGainQ10 = Int32List(_decisionDelay);
  final sampleState = Int32List(nStates * 2 * _ssSize);

  var pxq = p.ltpMemLength;
  nsq.sLtpShpBufIdx = p.ltpMemLength;
  nsq.sLtpBufIdx = p.ltpMemLength;
  var subfr = 0;
  for (var k = 0; k < p.nbSubfr; k++) {
    final aOff = ((k >> 1) | (1 - lsfInterpolationFlag)) * maxLpcOrder;
    final bOff = k * _ltpOrder;
    final arOff = k * _maxShapeLpcOrder;
    var harmShapeFirPackedQ14 = harmShapeGainQ14[k] >> 2;
    harmShapeFirPackedQ14 |= silk_LSHIFT(harmShapeGainQ14[k] >> 1, 16);
    nsq.rewhiteFlag = 0;
    if (psIndices.signalType == typeVoiced) {
      lag = pitchL[k];
      if ((k & (3 - (lsfInterpolationFlag << 1))) == 0) {
        if (k == 2) {
          var rdMinQ10 = delDec[0][_ddRD];
          var winnerInd = 0;
          for (var i = 1; i < nStates; i++) {
            if (delDec[i][_ddRD] < rdMinQ10) {
              rdMinQ10 = delDec[i][_ddRD];
              winnerInd = i;
            }
          }
          for (var i = 0; i < nStates; i++) {
            if (i != winnerInd) {
              delDec[i][_ddRD] = s32(delDec[i][_ddRD] + (silk_int32_MAX >> 4));
            }
          }
          final dd = delDec[winnerInd];
          var lastSmpleIdx = smplBufIdx[0] + decisionDelay;
          for (var i = 0; i < decisionDelay; i++) {
            lastSmpleIdx = (lastSmpleIdx - 1) % _decisionDelay;
            pulses[pulsesOff + i - decisionDelay] = silk_RSHIFT_ROUND(
              dd[_ddQ + lastSmpleIdx],
              10,
            );
            nsq.xq[pxq + i - decisionDelay] = silk_SAT16(
              silk_RSHIFT_ROUND(
                silk_SMULWW(dd[_ddXq + lastSmpleIdx], gainsQ16[1]),
                14,
              ),
            );
            nsq.sLtpShpQ14[nsq.sLtpShpBufIdx - decisionDelay + i] =
                dd[_ddShape + lastSmpleIdx];
          }
          subfr = 0;
        }
        final startIdx =
            p.ltpMemLength - lag - p.predictLPCOrder - _ltpOrder ~/ 2;
        silkLpcAnalysisFilter(
          sLTP,
          startIdx,
          nsq.xq,
          startIdx + k * p.subfrLength,
          predCoefQ12,
          aOff,
          p.ltpMemLength - startIdx,
          p.predictLPCOrder,
        );
        nsq.sLtpBufIdx = p.ltpMemLength;
        nsq.rewhiteFlag = 1;
      }
    }
    _nsqDelDecScaleStates(
      p,
      nsq,
      delDec,
      x16,
      x16Off,
      xScQ10,
      sLTP,
      sLTPQ15,
      k,
      ltpScaleQ14,
      gainsQ16,
      pitchL,
      psIndices.signalType,
      decisionDelay,
    );
    _noiseShapeQuantizerDelDec(
      nsq,
      delDec,
      sampleState,
      psIndices.signalType,
      xScQ10,
      pulses,
      pulsesOff,
      pxq,
      sLTPQ15,
      delayedGainQ10,
      predCoefQ12,
      aOff,
      ltpCoefQ14,
      bOff,
      arQ13,
      arOff,
      lag,
      harmShapeFirPackedQ14,
      tiltQ14[k],
      lfShpQ14[k],
      gainsQ16[k],
      lambdaQ10,
      offsetQ10,
      p.subfrLength,
      subfr++,
      p.shapingLPCOrder,
      p.predictLPCOrder,
      p.warpingQ16,
      nStates,
      smplBufIdx,
      decisionDelay,
    );
    x16Off += p.subfrLength;
    pulsesOff += p.subfrLength;
    pxq += p.subfrLength;
  }

  var rdMinQ10 = delDec[0][_ddRD];
  var winnerInd = 0;
  for (var k = 1; k < nStates; k++) {
    if (delDec[k][_ddRD] < rdMinQ10) {
      rdMinQ10 = delDec[k][_ddRD];
      winnerInd = k;
    }
  }
  final dd = delDec[winnerInd];
  psIndices.seed = dd[_ddSeedInit];
  var lastSmpleIdx = smplBufIdx[0] + decisionDelay;
  final gainQ10 = gainsQ16[p.nbSubfr - 1] >> 6;
  for (var i = 0; i < decisionDelay; i++) {
    lastSmpleIdx = (lastSmpleIdx - 1) % _decisionDelay;
    pulses[pulsesOff + i - decisionDelay] = silk_RSHIFT_ROUND(
      dd[_ddQ + lastSmpleIdx],
      10,
    );
    nsq.xq[pxq + i - decisionDelay] = silk_SAT16(
      silk_RSHIFT_ROUND(silk_SMULWW(dd[_ddXq + lastSmpleIdx], gainQ10), 8),
    );
    nsq.sLtpShpQ14[nsq.sLtpShpBufIdx - decisionDelay + i] =
        dd[_ddShape + lastSmpleIdx];
  }
  nsq.sLpcQ14.setRange(0, _nsqLpcBufLength, dd, _ddSLPC + p.subfrLength);
  nsq.sAr2Q14.setRange(0, _maxShapeLpcOrder, dd, _ddSAR2);
  nsq.sLfArShpQ14 = dd[_ddLFAR];
  nsq.sDiffShpQ14 = dd[_ddDiff];
  nsq.lagPrev = pitchL[p.nbSubfr - 1];
  nsq.xq.setRange(0, p.ltpMemLength, nsq.xq, p.frameLength);
  nsq.sLtpShpQ14.setRange(0, p.ltpMemLength, nsq.sLtpShpQ14, p.frameLength);
}

/// C `silk_noise_shape_quantizer_del_dec`.
void _noiseShapeQuantizerDelDec(
  SilkNsqState nsq,
  List<Int32List> delDec,
  Int32List ss,
  int signalType,
  Int32List xQ10,
  Int8List pulses,
  int pulsesOff,
  int xqOff,
  Int32List sLTPQ15,
  Int32List delayedGainQ10,
  Int16List aQ12,
  int aOff,
  Int16List bQ14,
  int bOff,
  Int16List arShpQ13,
  int arOff,
  int lag,
  int harmShapeFirPackedQ14,
  int tiltQ14,
  int lfShpQ14,
  int gainQ16,
  int lambdaQ10,
  int offsetQ10,
  int length,
  int subfr,
  int shapingLPCOrder,
  int predictLPCOrder,
  int warpingQ16,
  int nStates,
  List<int> smplBufIdx,
  int decisionDelay,
) {
  final sLTPShp = nsq.sLtpShpQ14;
  var shpLag = nsq.sLtpShpBufIdx - lag + _harmShapeFirTaps ~/ 2;
  var predLag = nsq.sLtpBufIdx - lag + _ltpOrder ~/ 2;
  final gainQ10 = gainQ16 >> 6;
  const pair = 2 * _ssSize;

  for (var i = 0; i < length; i++) {
    int ltpPredQ14;
    if (signalType == typeVoiced) {
      ltpPredQ14 = 2;
      for (var j = 0; j < _ltpOrder; j++) {
        ltpPredQ14 = silk_SMLAWB(
          ltpPredQ14,
          sLTPQ15[predLag - j],
          bQ14[bOff + j],
        );
      }
      ltpPredQ14 = silk_LSHIFT(ltpPredQ14, 1);
      predLag++;
    } else {
      ltpPredQ14 = 0;
    }

    int nLTPQ14;
    if (lag > 0) {
      nLTPQ14 = silk_SMULWB(
        silk_ADD_SAT32(sLTPShp[shpLag], sLTPShp[shpLag - 2]),
        harmShapeFirPackedQ14,
      );
      nLTPQ14 = silk_SMLAWT(
        nLTPQ14,
        sLTPShp[shpLag - 1],
        harmShapeFirPackedQ14,
      );
      nLTPQ14 = silk_SUB_LSHIFT32(ltpPredQ14, nLTPQ14, 2);
      shpLag++;
    } else {
      nLTPQ14 = 0;
    }

    for (var k = 0; k < nStates; k++) {
      final dd = delDec[k];
      final s0 = k * pair;
      final s1 = s0 + _ssSize;
      dd[_ddSeed] = silk_RAND(dd[_ddSeed]);

      var lpcPredQ14 = _shortPrediction(
        dd,
        _ddSLPC + _nsqLpcBufLength - 1 + i,
        aQ12,
        aOff,
        predictLPCOrder,
      );
      lpcPredQ14 = silk_LSHIFT(lpcPredQ14, 4);

      var tmp2 = silk_SMLAWB(dd[_ddDiff], dd[_ddSAR2], warpingQ16);
      var tmp1 = silk_SMLAWB(
        dd[_ddSAR2],
        silk_SUB32_ovflw(dd[_ddSAR2 + 1], tmp2),
        warpingQ16,
      );
      dd[_ddSAR2] = tmp2;
      var nARQ14 = shapingLPCOrder >> 1;
      nARQ14 = silk_SMLAWB(nARQ14, tmp2, arShpQ13[arOff]);
      for (var j = 2; j < shapingLPCOrder; j += 2) {
        tmp2 = silk_SMLAWB(
          dd[_ddSAR2 + j - 1],
          silk_SUB32_ovflw(dd[_ddSAR2 + j], tmp1),
          warpingQ16,
        );
        dd[_ddSAR2 + j - 1] = tmp1;
        nARQ14 = silk_SMLAWB(nARQ14, tmp1, arShpQ13[arOff + j - 1]);
        tmp1 = silk_SMLAWB(
          dd[_ddSAR2 + j],
          silk_SUB32_ovflw(dd[_ddSAR2 + j + 1], tmp2),
          warpingQ16,
        );
        dd[_ddSAR2 + j] = tmp2;
        nARQ14 = silk_SMLAWB(nARQ14, tmp2, arShpQ13[arOff + j]);
      }
      dd[_ddSAR2 + shapingLPCOrder - 1] = tmp1;
      nARQ14 = silk_SMLAWB(nARQ14, tmp1, arShpQ13[arOff + shapingLPCOrder - 1]);
      nARQ14 = silk_LSHIFT(nARQ14, 1);
      nARQ14 = silk_SMLAWB(nARQ14, dd[_ddLFAR], tiltQ14);
      nARQ14 = silk_LSHIFT(nARQ14, 2);

      var nLFQ14 = silk_SMULWB(dd[_ddShape + smplBufIdx[0]], lfShpQ14);
      nLFQ14 = silk_SMLAWT(nLFQ14, dd[_ddLFAR], lfShpQ14);
      nLFQ14 = silk_LSHIFT(nLFQ14, 2);

      tmp1 = silk_ADD_SAT32(nARQ14, nLFQ14);
      tmp2 = silk_ADD32_ovflw(nLTPQ14, lpcPredQ14);
      tmp1 = silk_SUB_SAT32(tmp2, tmp1);
      tmp1 = silk_RSHIFT_ROUND(tmp1, 4);

      var rQ10 = s32(xQ10[i] - tmp1);
      if (dd[_ddSeed] < 0) rQ10 = -rQ10;
      rQ10 = silk_LIMIT(rQ10, -(31 << 10), 30 << 10);

      var q1Q10 = rQ10 - offsetQ10;
      var q1Q0 = q1Q10 >> 10;
      if (lambdaQ10 > 2048) {
        final rdoOffset = lambdaQ10 ~/ 2 - 512;
        if (q1Q10 > rdoOffset) {
          q1Q0 = (q1Q10 - rdoOffset) >> 10;
        } else if (q1Q10 < -rdoOffset) {
          q1Q0 = (q1Q10 + rdoOffset) >> 10;
        } else if (q1Q10 < 0) {
          q1Q0 = -1;
        } else {
          q1Q0 = 0;
        }
      }
      int q2Q10, rd1Q10, rd2Q10;
      if (q1Q0 > 0) {
        q1Q10 = (q1Q0 << 10) - _quantLevelAdjustQ10 + offsetQ10;
        q2Q10 = q1Q10 + 1024;
        rd1Q10 = silk_SMULBB(q1Q10, lambdaQ10);
        rd2Q10 = silk_SMULBB(q2Q10, lambdaQ10);
      } else if (q1Q0 == 0) {
        q1Q10 = offsetQ10;
        q2Q10 = q1Q10 + 1024 - _quantLevelAdjustQ10;
        rd1Q10 = silk_SMULBB(q1Q10, lambdaQ10);
        rd2Q10 = silk_SMULBB(q2Q10, lambdaQ10);
      } else if (q1Q0 == -1) {
        q2Q10 = offsetQ10;
        q1Q10 = q2Q10 - (1024 - _quantLevelAdjustQ10);
        rd1Q10 = silk_SMULBB(-q1Q10, lambdaQ10);
        rd2Q10 = silk_SMULBB(q2Q10, lambdaQ10);
      } else {
        q1Q10 = (q1Q0 << 10) + _quantLevelAdjustQ10 + offsetQ10;
        q2Q10 = q1Q10 + 1024;
        rd1Q10 = silk_SMULBB(-q1Q10, lambdaQ10);
        rd2Q10 = silk_SMULBB(-q2Q10, lambdaQ10);
      }
      var rrQ10 = rQ10 - q1Q10;
      rd1Q10 = silk_SMLABB(rd1Q10, rrQ10, rrQ10) >> 10;
      rrQ10 = rQ10 - q2Q10;
      rd2Q10 = silk_SMLABB(rd2Q10, rrQ10, rrQ10) >> 10;

      final rd = dd[_ddRD];
      if (rd1Q10 < rd2Q10) {
        ss[s0 + _ssRD] = rd + rd1Q10;
        ss[s1 + _ssRD] = rd + rd2Q10;
        ss[s0 + _ssQ] = q1Q10;
        ss[s1 + _ssQ] = q2Q10;
      } else {
        ss[s0 + _ssRD] = rd + rd2Q10;
        ss[s1 + _ssRD] = rd + rd1Q10;
        ss[s0 + _ssQ] = q2Q10;
        ss[s1 + _ssQ] = q1Q10;
      }

      for (final s in [s0, s1]) {
        var excQ14 = silk_LSHIFT(ss[s + _ssQ], 4);
        if (dd[_ddSeed] < 0) excQ14 = -excQ14;
        final lpcExcQ14 = s32(excQ14 + ltpPredQ14);
        final xqQ14 = silk_ADD32_ovflw(lpcExcQ14, lpcPredQ14);
        final diff = silk_SUB32_ovflw(xqQ14, silk_LSHIFT(xQ10[i], 4));
        ss[s + _ssDiff] = diff;
        final sLFARShpQ14 = silk_SUB32_ovflw(diff, nARQ14);
        ss[s + _ssShp] = silk_SUB_SAT32(sLFARShpQ14, nLFQ14);
        ss[s + _ssLFAR] = sLFARShpQ14;
        ss[s + _ssLpcExc] = lpcExcQ14;
        ss[s + _ssXq] = xqQ14;
      }
    }

    smplBufIdx[0] = (smplBufIdx[0] - 1) % _decisionDelay;
    final lastSmpleIdx = (smplBufIdx[0] + decisionDelay) % _decisionDelay;

    var rdMinQ10 = ss[_ssRD];
    var winnerInd = 0;
    for (var k = 1; k < nStates; k++) {
      if (ss[k * pair + _ssRD] < rdMinQ10) {
        rdMinQ10 = ss[k * pair + _ssRD];
        winnerInd = k;
      }
    }

    final winnerRandState = delDec[winnerInd][_ddRandState + lastSmpleIdx];
    for (var k = 0; k < nStates; k++) {
      if (delDec[k][_ddRandState + lastSmpleIdx] != winnerRandState) {
        final s0 = k * pair;
        ss[s0 + _ssRD] = s32(ss[s0 + _ssRD] + (silk_int32_MAX >> 4));
        ss[s0 + _ssSize + _ssRD] = s32(
          ss[s0 + _ssSize + _ssRD] + (silk_int32_MAX >> 4),
        );
      }
    }

    var rdMaxQ10 = ss[_ssRD];
    rdMinQ10 = ss[_ssSize + _ssRD];
    var rdMaxInd = 0;
    var rdMinInd = 0;
    for (var k = 1; k < nStates; k++) {
      if (ss[k * pair + _ssRD] > rdMaxQ10) {
        rdMaxQ10 = ss[k * pair + _ssRD];
        rdMaxInd = k;
      }
      if (ss[k * pair + _ssSize + _ssRD] < rdMinQ10) {
        rdMinQ10 = ss[k * pair + _ssSize + _ssRD];
        rdMinInd = k;
      }
    }

    if (rdMinQ10 < rdMaxQ10) {
      delDec[rdMaxInd].setRange(i, _ddSize, delDec[rdMinInd], i);
      ss.setRange(
        rdMaxInd * pair,
        rdMaxInd * pair + _ssSize,
        ss,
        rdMinInd * pair + _ssSize,
      );
    }

    final dd = delDec[winnerInd];
    if (subfr > 0 || i >= decisionDelay) {
      pulses[pulsesOff + i - decisionDelay] = silk_RSHIFT_ROUND(
        dd[_ddQ + lastSmpleIdx],
        10,
      );
      nsq.xq[xqOff + i - decisionDelay] = silk_SAT16(
        silk_RSHIFT_ROUND(
          silk_SMULWW(dd[_ddXq + lastSmpleIdx], delayedGainQ10[lastSmpleIdx]),
          8,
        ),
      );
      sLTPShp[nsq.sLtpShpBufIdx - decisionDelay] = dd[_ddShape + lastSmpleIdx];
      sLTPQ15[nsq.sLtpBufIdx - decisionDelay] = dd[_ddPred + lastSmpleIdx];
    }
    nsq.sLtpShpBufIdx++;
    nsq.sLtpBufIdx++;

    final sb = smplBufIdx[0];
    for (var k = 0; k < nStates; k++) {
      final dd = delDec[k];
      final s = k * pair;
      dd[_ddLFAR] = ss[s + _ssLFAR];
      dd[_ddDiff] = ss[s + _ssDiff];
      dd[_ddSLPC + _nsqLpcBufLength + i] = ss[s + _ssXq];
      dd[_ddXq + sb] = ss[s + _ssXq];
      dd[_ddQ + sb] = ss[s + _ssQ];
      dd[_ddPred + sb] = silk_LSHIFT(ss[s + _ssLpcExc], 1);
      dd[_ddShape + sb] = ss[s + _ssShp];
      dd[_ddSeed] = silk_ADD32_ovflw(
        dd[_ddSeed],
        silk_RSHIFT_ROUND(ss[s + _ssQ], 10),
      );
      dd[_ddRandState + sb] = dd[_ddSeed];
      dd[_ddRD] = ss[s + _ssRD];
    }
    delayedGainQ10[sb] = gainQ10;
  }
  for (var k = 0; k < nStates; k++) {
    final dd = delDec[k];
    dd.setRange(_ddSLPC, _ddSLPC + _nsqLpcBufLength, dd, _ddSLPC + length);
  }
}

/// C `silk_nsq_del_dec_scale_states`.
void _nsqDelDecScaleStates(
  SilkNsqParams p,
  SilkNsqState nsq,
  List<Int32List> delDec,
  Int16List x16,
  int x16Off,
  Int32List xScQ10,
  Int16List sLTP,
  Int32List sLTPQ15,
  int subfr,
  int ltpScaleQ14,
  List<int> gainsQ16,
  List<int> pitchL,
  int signalType,
  int decisionDelay,
) {
  final lag = pitchL[subfr];
  var invGainQ31 = silk_INVERSE32_varQ(silk_max(gainsQ16[subfr], 1), 47);
  final invGainQ26 = silk_RSHIFT_ROUND(invGainQ31, 5);
  for (var i = 0; i < p.subfrLength; i++) {
    xScQ10[i] = silk_SMULWW(x16[x16Off + i], invGainQ26);
  }
  if (nsq.rewhiteFlag != 0) {
    if (subfr == 0) {
      invGainQ31 = silk_LSHIFT(silk_SMULWB(invGainQ31, ltpScaleQ14), 2);
    }
    for (
      var i = nsq.sLtpBufIdx - lag - _ltpOrder ~/ 2;
      i < nsq.sLtpBufIdx;
      i++
    ) {
      sLTPQ15[i] = silk_SMULWB(invGainQ31, sLTP[i]);
    }
  }
  if (gainsQ16[subfr] != nsq.prevGainQ16) {
    final g = silk_DIV32_varQ(nsq.prevGainQ16, gainsQ16[subfr], 16);
    final shp = nsq.sLtpShpQ14;
    for (
      var i = nsq.sLtpShpBufIdx - p.ltpMemLength;
      i < nsq.sLtpShpBufIdx;
      i++
    ) {
      shp[i] = silk_SMULWW(g, shp[i]);
    }
    if (signalType == typeVoiced && nsq.rewhiteFlag == 0) {
      for (
        var i = nsq.sLtpBufIdx - lag - _ltpOrder ~/ 2;
        i < nsq.sLtpBufIdx - decisionDelay;
        i++
      ) {
        sLTPQ15[i] = silk_SMULWW(g, sLTPQ15[i]);
      }
    }
    for (final dd in delDec) {
      dd[_ddLFAR] = silk_SMULWW(g, dd[_ddLFAR]);
      dd[_ddDiff] = silk_SMULWW(g, dd[_ddDiff]);
      for (var i = 0; i < _nsqLpcBufLength; i++) {
        dd[_ddSLPC + i] = silk_SMULWW(g, dd[_ddSLPC + i]);
      }
      for (var i = 0; i < _maxShapeLpcOrder; i++) {
        dd[_ddSAR2 + i] = silk_SMULWW(g, dd[_ddSAR2 + i]);
      }
      for (var i = 0; i < _decisionDelay; i++) {
        dd[_ddPred + i] = silk_SMULWW(g, dd[_ddPred + i]);
        dd[_ddShape + i] = silk_SMULWW(g, dd[_ddShape + i]);
      }
    }
    nsq.prevGainQ16 = gainsQ16[subfr];
  }
}
