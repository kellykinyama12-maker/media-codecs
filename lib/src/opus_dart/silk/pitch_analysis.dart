// Pure-Dart port of libopus silk/fixed/pitch_analysis_core_FIX.c (v1.5.2,
// FIXED_POINT, generic C). The codebook tables of pitch_est_tables.c live in
// tables.dart.
//
// Copyright (c) 2006-2011 Skype Limited. BSD 3-clause licence:
// LICENSES/opus.txt.

import 'dart:typed_data';

import '../celt/pitch.dart' show celtInnerProd, celtPitchXcorr;
import 'enc_dsp.dart';
import 'sigproc.dart';
import 'tables.dart';

const int _peMaxNbSubfr = 4;
const int _peSubfrLengthMs = 5;
const int _peLtpMemLengthMs = 4 * _peSubfrLengthMs;
const int _peMaxLagMs = 18;
const int _peMinLagMs = 2;
const int _peNbStage3Lags = 5;
const int _peNbCbksStage2 = 3;
const int _peNbCbksStage2Ext = 11;
const int _peNbCbksStage3Max = 34;
const int _peNbCbksStage3_10ms = 12;
const int _peNbCbksStage2_10ms = 3;
const int _peShortlagBiasQ13 = 1638; // SILK_FIX_CONST(PE_SHORTLAG_BIAS, 13)
const int _pePrevlagBiasQ13 = 1638; // SILK_FIX_CONST(PE_PREVLAG_BIAS, 13)
const int _peFlatcontourBiasQ15 =
    1638; // SILK_FIX_CONST(PE_FLATCONTOUR_BIAS, 15)
const int _silkPeMinComplex = 0;

const int _scratchSize = 22;
const int _sfLength4kHz = _peSubfrLengthMs * 4;
const int _sfLength8kHz = _peSubfrLengthMs * 8;
const int _minLag4kHz = _peMinLagMs * 4;
const int _minLag8kHz = _peMinLagMs * 8;
const int _maxLag4kHz = _peMaxLagMs * 4;
const int _maxLag8kHz = _peMaxLagMs * 8 - 1;
const int _cstride4kHz = _maxLag4kHz + 1 - _minLag4kHz;
const int _cstride8kHz = _maxLag8kHz + 3 - (_minLag8kHz - 2);
const int _dCompMin = _minLag8kHz - 3;
const int _dCompMax = _maxLag8kHz + 4;
const int _dCompStride = _dCompMax - _dCompMin;

/// In/out scalars of [silkPitchAnalysisCore] (C `lagIndex`,
/// `contourIndex`, `LTPCorr_Q15`). [ltpCorrQ15] is also an input (the
/// previous frame's value, used for the previous-lag bias).
class SilkPitchOutputs {
  int lagIndex = 0;
  int contourIndex = 0;
  int ltpCorrQ15 = 0;
}

@pragma('vm:prefer-inline')
int _addSat16(int a, int b) => silk_SAT16(a + b);

/// C `silk_pitch_analysis_core`: returns 0 for voiced, 1 for unvoiced.
/// [frameUnscaled] (from [frameOff]) holds
/// `(20 + nbSubfr * 5) * fsKHz` samples; [pitchOut] gets [nbSubfr] lags.
int silkPitchAnalysisCore(
  Int16List frameUnscaled,
  int frameOff,
  Int32List pitchOut,
  SilkPitchOutputs out,
  int prevLag,
  int searchThres1Q16,
  int searchThres2Q13,
  int fsKHz,
  int complexity,
  int nbSubfr,
) {
  final frameLength = (_peLtpMemLengthMs + nbSubfr * _peSubfrLengthMs) * fsKHz;
  final frameLength4kHz = (_peLtpMemLengthMs + nbSubfr * _peSubfrLengthMs) * 4;
  final frameLength8kHz = (_peLtpMemLengthMs + nbSubfr * _peSubfrLengthMs) * 8;
  final sfLength = _peSubfrLengthMs * fsKHz;
  final minLag = _peMinLagMs * fsKHz;
  final maxLag = _peMaxLagMs * fsKHz - 1;

  var (energy, shift) = silk_sum_sqr_shift(
    frameUnscaled,
    frameOff,
    frameLength,
  );
  shift += 3 - silk_CLZ32(energy);
  final frame = Int16List(frameLength);
  if (shift > 0) {
    shift = (shift + 1) >> 1;
    for (var i = 0; i < frameLength; i++) {
      frame[i] = frameUnscaled[frameOff + i] >> shift;
    }
  } else {
    frame.setRange(0, frameLength, frameUnscaled, frameOff);
  }

  final filtState = Int32List(6);
  Int16List frame8kHz;
  if (fsKHz == 16) {
    frame8kHz = Int16List(frameLength8kHz);
    silkResamplerDown2(filtState, frame8kHz, 0, frame, 0, frameLength);
  } else if (fsKHz == 12) {
    frame8kHz = Int16List(frameLength8kHz);
    silkResamplerDown2_3(filtState, frame8kHz, 0, frame, 0, frameLength);
  } else {
    frame8kHz = frame;
  }

  filtState[0] = filtState[1] = 0;
  final frame4kHz = Int16List(frameLength4kHz);
  silkResamplerDown2(filtState, frame4kHz, 0, frame8kHz, 0, frameLength8kHz);
  for (var i = frameLength4kHz - 1; i > 0; i--) {
    frame4kHz[i] = _addSat16(frame4kHz[i], frame4kHz[i - 1]);
  }

  // First stage, 4 kHz.
  final c = Int16List(nbSubfr * _cstride8kHz);
  final xcorr32 = Int32List(_maxLag4kHz - _minLag4kHz + 1);
  var targetPtr = _sfLength4kHz << 2;
  for (var k = 0; k < nbSubfr >> 1; k++) {
    var basisPtr = targetPtr - _minLag4kHz;
    celtPitchXcorr(
      frame4kHz,
      targetPtr,
      frame4kHz,
      targetPtr - _maxLag4kHz,
      xcorr32,
      _sfLength8kHz,
      _maxLag4kHz - _minLag4kHz + 1,
    );
    var crossCorr = xcorr32[_maxLag4kHz - _minLag4kHz];
    var normalizer = celtInnerProd(
      frame4kHz,
      targetPtr,
      frame4kHz,
      targetPtr,
      _sfLength8kHz,
    );
    normalizer = s32(
      normalizer +
          celtInnerProd(
            frame4kHz,
            basisPtr,
            frame4kHz,
            basisPtr,
            _sfLength8kHz,
          ),
    );
    normalizer = s32(normalizer + silk_SMULBB(_sfLength8kHz, 4000));
    c[k * _cstride4kHz] = silk_DIV32_varQ(crossCorr, normalizer, 13 + 1);
    for (var d = _minLag4kHz + 1; d <= _maxLag4kHz; d++) {
      basisPtr--;
      crossCorr = xcorr32[_maxLag4kHz - d];
      final b0 = frame4kHz[basisPtr];
      final bL = frame4kHz[basisPtr + _sfLength8kHz];
      normalizer = s32(
        normalizer + (silk_SMULBB(b0, b0) - silk_SMULBB(bL, bL)),
      );
      c[k * _cstride4kHz + d - _minLag4kHz] = silk_DIV32_varQ(
        crossCorr,
        normalizer,
        13 + 1,
      );
    }
    targetPtr += _sfLength8kHz;
  }

  if (nbSubfr == _peMaxNbSubfr) {
    for (var i = _maxLag4kHz; i >= _minLag4kHz; i--) {
      var sum = c[i - _minLag4kHz] + c[_cstride4kHz + i - _minLag4kHz];
      sum = silk_SMLAWB(sum, sum, silk_LSHIFT(-i, 4));
      c[i - _minLag4kHz] = sum;
    }
  } else {
    for (var i = _maxLag4kHz; i >= _minLag4kHz; i--) {
      var sum = c[i - _minLag4kHz] << 1;
      sum = silk_SMLAWB(sum, sum, silk_LSHIFT(-i, 4));
      c[i - _minLag4kHz] = sum;
    }
  }

  var lengthDSrch = 4 + (complexity << 1);
  final dSrch = Int32List(24); // PE_D_SRCH_LENGTH
  silkInsertionSortDecreasingInt16(c, dSrch, _cstride4kHz, lengthDSrch);

  final cmax = c[0];
  if (cmax < 3277) {
    // SILK_FIX_CONST(0.2, 14)
    pitchOut.fillRange(0, nbSubfr, 0);
    out.ltpCorrQ15 = 0;
    out.lagIndex = 0;
    out.contourIndex = 0;
    return 1;
  }

  final threshold = silk_SMULWB(searchThres1Q16, cmax);
  for (var i = 0; i < lengthDSrch; i++) {
    if (c[i] > threshold) {
      dSrch[i] = (dSrch[i] + _minLag4kHz) << 1;
    } else {
      lengthDSrch = i;
      break;
    }
  }

  final dComp = Int16List(_dCompStride);
  for (var i = 0; i < lengthDSrch; i++) {
    dComp[dSrch[i] - _dCompMin] = 1;
  }
  for (var i = _dCompMax - 1; i >= _minLag8kHz; i--) {
    dComp[i - _dCompMin] += dComp[i - 1 - _dCompMin] + dComp[i - 2 - _dCompMin];
  }
  lengthDSrch = 0;
  for (var i = _minLag8kHz; i < _maxLag8kHz + 1; i++) {
    if (dComp[i + 1 - _dCompMin] > 0) {
      dSrch[lengthDSrch] = i;
      lengthDSrch++;
    }
  }
  for (var i = _dCompMax - 1; i >= _minLag8kHz; i--) {
    dComp[i - _dCompMin] +=
        dComp[i - 1 - _dCompMin] +
        dComp[i - 2 - _dCompMin] +
        dComp[i - 3 - _dCompMin];
  }
  var lengthDComp = 0;
  for (var i = _minLag8kHz; i < _dCompMax; i++) {
    if (dComp[i - _dCompMin] > 0) {
      dComp[lengthDComp] = i - 2;
      lengthDComp++;
    }
  }

  // Second stage, 8 kHz.
  c.fillRange(0, nbSubfr * _cstride8kHz, 0);
  targetPtr = _peLtpMemLengthMs * 8;
  for (var k = 0; k < nbSubfr; k++) {
    final energyTarget = s32(
      celtInnerProd(frame8kHz, targetPtr, frame8kHz, targetPtr, _sfLength8kHz) +
          1,
    );
    for (var j = 0; j < lengthDComp; j++) {
      final d = dComp[j];
      final basisPtr = targetPtr - d;
      final crossCorr = celtInnerProd(
        frame8kHz,
        targetPtr,
        frame8kHz,
        basisPtr,
        _sfLength8kHz,
      );
      final idx = k * _cstride8kHz + d - (_minLag8kHz - 2);
      if (crossCorr > 0) {
        final energyBasis = celtInnerProd(
          frame8kHz,
          basisPtr,
          frame8kHz,
          basisPtr,
          _sfLength8kHz,
        );
        c[idx] = silk_DIV32_varQ(
          crossCorr,
          s32(energyTarget + energyBasis),
          13 + 1,
        );
      } else {
        c[idx] = 0;
      }
    }
    targetPtr += _sfLength8kHz;
  }

  var ccmax = silk_int32_MIN;
  var ccmaxB = silk_int32_MIN;
  var cbimax = 0;
  var lag = -1;
  int prevLagLog2Q7;
  if (prevLag > 0) {
    if (fsKHz == 12) {
      prevLag = silk_DIV32(prevLag << 1, 3);
    } else if (fsKHz == 16) {
      prevLag = prevLag >> 1;
    }
    prevLagLog2Q7 = silk_lin2log(prevLag);
  } else {
    prevLagLog2Q7 = 0;
  }

  int cbkSize, nbCbkSearch;
  List<int> lagCb;
  if (nbSubfr == _peMaxNbSubfr) {
    cbkSize = _peNbCbksStage2Ext;
    lagCb = silk_CB_lags_stage2;
    if (fsKHz == 8 && complexity > _silkPeMinComplex) {
      nbCbkSearch = _peNbCbksStage2Ext;
    } else {
      nbCbkSearch = _peNbCbksStage2;
    }
  } else {
    cbkSize = _peNbCbksStage2_10ms;
    lagCb = silk_CB_lags_stage2_10_ms;
    nbCbkSearch = _peNbCbksStage2_10ms;
  }

  final cc = Int32List(_peNbCbksStage2Ext);
  for (var k = 0; k < lengthDSrch; k++) {
    final d = dSrch[k];
    for (var j = 0; j < nbCbkSearch; j++) {
      var sum = 0;
      for (var i = 0; i < nbSubfr; i++) {
        final dSubfr = d + lagCb[i * cbkSize + j];
        sum += c[i * _cstride8kHz + dSubfr - (_minLag8kHz - 2)];
      }
      cc[j] = sum;
    }
    var ccmaxNew = silk_int32_MIN;
    var cbimaxNew = 0;
    for (var i = 0; i < nbCbkSearch; i++) {
      if (cc[i] > ccmaxNew) {
        ccmaxNew = cc[i];
        cbimaxNew = i;
      }
    }
    final lagLog2Q7 = silk_lin2log(d);
    var ccmaxNewB =
        ccmaxNew - (silk_SMULBB(nbSubfr * _peShortlagBiasQ13, lagLog2Q7) >> 7);
    if (prevLag > 0) {
      var deltaLagLog2SqrQ7 = lagLog2Q7 - prevLagLog2Q7;
      deltaLagLog2SqrQ7 =
          silk_SMULBB(deltaLagLog2SqrQ7, deltaLagLog2SqrQ7) >> 7;
      var prevLagBiasQ13 =
          silk_SMULBB(nbSubfr * _pePrevlagBiasQ13, out.ltpCorrQ15) >> 15;
      prevLagBiasQ13 = silk_DIV32(
        silk_MUL(prevLagBiasQ13, deltaLagLog2SqrQ7),
        deltaLagLog2SqrQ7 + 64, // SILK_FIX_CONST(0.5, 7)
      );
      ccmaxNewB -= prevLagBiasQ13;
    }
    if (ccmaxNewB > ccmaxB &&
        ccmaxNew > silk_SMULBB(nbSubfr, searchThres2Q13) &&
        silk_CB_lags_stage2[cbimaxNew] <= _minLag8kHz) {
      ccmaxB = ccmaxNewB;
      ccmax = ccmaxNew;
      lag = d;
      cbimax = cbimaxNew;
    }
  }

  if (lag == -1) {
    pitchOut.fillRange(0, nbSubfr, 0);
    out.ltpCorrQ15 = 0;
    out.lagIndex = 0;
    out.contourIndex = 0;
    return 1;
  }

  out.ltpCorrQ15 = silk_LSHIFT(silk_DIV32(ccmax, nbSubfr), 2);

  if (fsKHz > 8) {
    final cbimaxOld = cbimax;
    if (fsKHz == 12) {
      lag = silk_SMULBB(lag, 3) >> 1;
    } else if (fsKHz == 16) {
      lag = lag << 1;
    } else {
      lag = silk_SMULBB(lag, 3);
    }
    lag = silk_LIMIT(lag, minLag, maxLag);
    final startLag = silk_max(lag - 2, minLag);
    final endLag = silk_min(lag + 2, maxLag);
    var lagNew = lag;
    cbimax = 0;
    ccmax = silk_int32_MIN;
    for (var k = 0; k < nbSubfr; k++) {
      pitchOut[k] =
          lag + 2 * silk_CB_lags_stage2[k * _peNbCbksStage2Ext + cbimaxOld];
    }

    if (nbSubfr == _peMaxNbSubfr) {
      nbCbkSearch = silk_nb_cbk_searchs_stage3[complexity];
      cbkSize = _peNbCbksStage3Max;
      lagCb = silk_CB_lags_stage3;
    } else {
      nbCbkSearch = _peNbCbksStage3_10ms;
      cbkSize = _peNbCbksStage3_10ms;
      lagCb = silk_CB_lags_stage3_10_ms;
    }

    final energiesSt3 = Int32List(nbSubfr * nbCbkSearch * _peNbStage3Lags);
    final crossCorrSt3 = Int32List(nbSubfr * nbCbkSearch * _peNbStage3Lags);
    _pAnaCalcCorrSt3(
      crossCorrSt3,
      frame,
      startLag,
      sfLength,
      nbSubfr,
      complexity,
    );
    _pAnaCalcEnergySt3(
      energiesSt3,
      frame,
      startLag,
      sfLength,
      nbSubfr,
      complexity,
    );

    var lagCounter = 0;
    final contourBiasQ15 = silk_DIV32(_peFlatcontourBiasQ15, lag);
    final target = _peLtpMemLengthMs * fsKHz;
    final energyTarget = s32(
      celtInnerProd(frame, target, frame, target, nbSubfr * sfLength) + 1,
    );
    for (var d = startLag; d <= endLag; d++) {
      for (var j = 0; j < nbCbkSearch; j++) {
        var crossCorr = 0;
        var energy = energyTarget;
        for (var k = 0; k < nbSubfr; k++) {
          final idx = (k * nbCbkSearch + j) * _peNbStage3Lags + lagCounter;
          crossCorr = s32(crossCorr + crossCorrSt3[idx]);
          energy = s32(energy + energiesSt3[idx]);
        }
        int ccmaxNew;
        if (crossCorr > 0) {
          ccmaxNew = silk_DIV32_varQ(crossCorr, energy, 13 + 1);
          final diff = silk_int16_MAX - silk_MUL(contourBiasQ15, j);
          ccmaxNew = silk_SMULWB(ccmaxNew, diff);
        } else {
          ccmaxNew = 0;
        }
        if (ccmaxNew > ccmax && (d + silk_CB_lags_stage3[j]) <= maxLag) {
          ccmax = ccmaxNew;
          lagNew = d;
          cbimax = j;
        }
      }
      lagCounter++;
    }

    for (var k = 0; k < nbSubfr; k++) {
      pitchOut[k] = silk_LIMIT(
        lagNew + lagCb[k * cbkSize + cbimax],
        minLag,
        _peMaxLagMs * fsKHz,
      );
    }
    out.lagIndex = s16(lagNew - minLag);
    out.contourIndex = cbimax.toSigned(8);
  } else {
    for (var k = 0; k < nbSubfr; k++) {
      pitchOut[k] = silk_LIMIT(
        lag + lagCb[k * cbkSize + cbimax],
        _minLag8kHz,
        _peMaxLagMs * 8,
      );
    }
    out.lagIndex = s16(lag - _minLag8kHz);
    out.contourIndex = cbimax.toSigned(8);
  }
  return 0;
}

(List<int>, List<int>, int, int) _st3Tables(int nbSubfr, int complexity) {
  if (nbSubfr == _peMaxNbSubfr) {
    return (
      silk_Lag_range_stage3,
      silk_CB_lags_stage3,
      silk_nb_cbk_searchs_stage3[complexity],
      _peNbCbksStage3Max,
    );
  }
  return (
    silk_Lag_range_stage3_10_ms,
    silk_CB_lags_stage3_10_ms,
    _peNbCbksStage3_10ms,
    _peNbCbksStage3_10ms,
  );
}

void _pAnaCalcCorrSt3(
  Int32List crossCorrSt3,
  Int16List frame,
  int startLag,
  int sfLength,
  int nbSubfr,
  int complexity,
) {
  final (lagRange, lagCb, nbCbkSearch, cbkSize) = _st3Tables(
    nbSubfr,
    complexity,
  );
  final rangeOff = nbSubfr == _peMaxNbSubfr
      ? complexity * _peMaxNbSubfr * 2
      : 0;
  final scratchMem = Int32List(_scratchSize);
  final xcorr32 = Int32List(_scratchSize);
  var targetPtr = sfLength << 2;
  for (var k = 0; k < nbSubfr; k++) {
    var lagCounter = 0;
    final lagLow = lagRange[rangeOff + k * 2];
    final lagHigh = lagRange[rangeOff + k * 2 + 1];
    celtPitchXcorr(
      frame,
      targetPtr,
      frame,
      targetPtr - startLag - lagHigh,
      xcorr32,
      sfLength,
      lagHigh - lagLow + 1,
    );
    for (var j = lagLow; j <= lagHigh; j++) {
      scratchMem[lagCounter] = xcorr32[lagHigh - j];
      lagCounter++;
    }
    final delta = lagLow;
    for (var i = 0; i < nbCbkSearch; i++) {
      final idx = lagCb[k * cbkSize + i] - delta;
      for (var j = 0; j < _peNbStage3Lags; j++) {
        crossCorrSt3[(k * nbCbkSearch + i) * _peNbStage3Lags + j] =
            scratchMem[idx + j];
      }
    }
    targetPtr += sfLength;
  }
}

void _pAnaCalcEnergySt3(
  Int32List energiesSt3,
  Int16List frame,
  int startLag,
  int sfLength,
  int nbSubfr,
  int complexity,
) {
  final (lagRange, lagCb, nbCbkSearch, cbkSize) = _st3Tables(
    nbSubfr,
    complexity,
  );
  final rangeOff = nbSubfr == _peMaxNbSubfr
      ? complexity * _peMaxNbSubfr * 2
      : 0;
  final scratchMem = Int32List(_scratchSize);
  var targetPtr = sfLength << 2;
  for (var k = 0; k < nbSubfr; k++) {
    var lagCounter = 0;
    final lagLow = lagRange[rangeOff + k * 2];
    final lagHigh = lagRange[rangeOff + k * 2 + 1];
    final basisPtr = targetPtr - (startLag + lagLow);
    var energy = celtInnerProd(frame, basisPtr, frame, basisPtr, sfLength);
    scratchMem[lagCounter] = energy;
    lagCounter++;
    final lagDiff = lagHigh - lagLow + 1;
    for (var i = 1; i < lagDiff; i++) {
      final a = frame[basisPtr + sfLength - i];
      final b = frame[basisPtr - i];
      energy = s32(energy - silk_SMULBB(a, a));
      energy = silk_ADD_SAT32(energy, silk_SMULBB(b, b));
      scratchMem[lagCounter] = energy;
      lagCounter++;
    }
    final delta = lagLow;
    for (var i = 0; i < nbCbkSearch; i++) {
      final idx = lagCb[k * cbkSize + i] - delta;
      for (var j = 0; j < _peNbStage3Lags; j++) {
        energiesSt3[(k * nbCbkSearch + i) * _peNbStage3Lags + j] =
            scratchMem[idx + j];
      }
    }
    targetPtr += sfLength;
  }
}
