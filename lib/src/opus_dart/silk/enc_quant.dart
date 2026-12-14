// Pure-Dart port of the libopus SILK encoder quantisers and entropy coders
// (v1.5.2, FIXED_POINT): NLSF_VQ_weights_laroia.c, NLSF_VQ.c,
// NLSF_del_dec_quant.c, NLSF_encode.c, gain_quant.c (quant + ID),
// VQ_WMat_EC.c, quant_LTP_gains.c, shell_coder.c (encode), code_signs.c
// (encode), encode_pulses.c, stereo_find_predictor.c, stereo_quant_pred.c,
// stereo_encode_pred.c.
//
// Copyright (c) 2006-2011 Skype Limited. BSD 3-clause licence:
// LICENSES/opus.txt.

import 'dart:typed_data';

import '../celt/entcode.dart';
import 'nlsf.dart';
import 'sigproc.dart';
import 'tables.dart';

const int _nlsfWQ = 2;
const int _nlsfQuantMaxAmplitudeExt = 10;
const int _nlsfQuantLevelAdjQ10 = 102; // SILK_FIX_CONST(0.1, 10)
const int _delDecStatesLog2 = 2;
const int _delDecStates = 1 << _delDecStatesLog2;

const int _nLevelsQGain = 64;
const int _maxDeltaGainQuant = 36;
const int _minDeltaGainQuant = -4;
const int _gainOffset = (2 * 128) ~/ 6 + 16 * 128;
const int _gainScaleQ16 =
    (65536 * (_nLevelsQGain - 1)) ~/ (((88 - 2) * 128) ~/ 6);
const int _gainInvScaleQ16 =
    (65536 * (((88 - 2) * 128) ~/ 6)) ~/ (_nLevelsQGain - 1);

const int _ltpOrder = 5;
const int _shellFrameLength = 16;
const int _log2ShellFrameLength = 4;
const int _nRateLevels = 10;
const int _silkMaxPulses = 16;

const int _stereoQuantTabSize = 16;
const int _stereoQuantSubSteps = 5;

@pragma('vm:prefer-inline')
int _s8(int x) => x.toSigned(8);

/// C `silk_insertion_sort_increasing` (private copy).
void _insertionSortIncreasing(Int32List a, List<int> idx, int l, int k) {
  for (var i = 0; i < k; i++) {
    idx[i] = i;
  }
  for (var i = 1; i < k; i++) {
    final value = a[i];
    var j = i - 1;
    for (; j >= 0 && value < a[j]; j--) {
      a[j + 1] = a[j];
      idx[j + 1] = idx[j];
    }
    a[j + 1] = value;
    idx[j + 1] = i;
  }
  for (var i = k; i < l; i++) {
    final value = a[i];
    if (value < a[k - 1]) {
      var j = k - 2;
      for (; j >= 0 && value < a[j]; j--) {
        a[j + 1] = a[j];
        idx[j + 1] = idx[j];
      }
      a[j + 1] = value;
      idx[j + 1] = i;
    }
  }
}

/// C `silk_NLSF_VQ_weights_laroia`.
void silkNlsfVqWeightsLaroia(Int16List nlsfWQOut, Int16List nlsfQ15, int d) {
  const one = 1 << (15 + _nlsfWQ);
  var tmp1 = one ~/ silk_max(nlsfQ15[0], 1);
  var tmp2 = one ~/ silk_max(nlsfQ15[1] - nlsfQ15[0], 1);
  nlsfWQOut[0] = silk_min(tmp1 + tmp2, silk_int16_MAX);
  for (var k = 1; k < d - 1; k += 2) {
    tmp1 = one ~/ silk_max(nlsfQ15[k + 1] - nlsfQ15[k], 1);
    nlsfWQOut[k] = silk_min(tmp1 + tmp2, silk_int16_MAX);
    tmp2 = one ~/ silk_max(nlsfQ15[k + 2] - nlsfQ15[k + 1], 1);
    nlsfWQOut[k + 1] = silk_min(tmp1 + tmp2, silk_int16_MAX);
  }
  tmp1 = one ~/ silk_max((1 << 15) - nlsfQ15[d - 1], 1);
  nlsfWQOut[d - 1] = silk_min(tmp1 + tmp2, silk_int16_MAX);
}

/// C `silk_NLSF_VQ`: weighted errors of [inQ15] against [k] codebook vectors.
void silkNlsfVq(
  Int32List errQ24,
  Int16List inQ15,
  List<int> cbQ8,
  List<int> wghtQ9,
  int k,
  int lpcOrder,
) {
  var cb = 0;
  for (var i = 0; i < k; i++) {
    var sumErrorQ24 = 0;
    var predQ24 = 0;
    for (var m = lpcOrder - 2; m >= 0; m -= 2) {
      var diffQ15 = s32(inQ15[m + 1] - (cbQ8[cb + m + 1] << 7));
      var diffwQ24 = silk_SMULBB(diffQ15, wghtQ9[cb + m + 1]);
      sumErrorQ24 = s32(sumErrorQ24 + silk_abs(s32(diffwQ24 - (predQ24 >> 1))));
      predQ24 = diffwQ24;
      diffQ15 = s32(inQ15[m] - (cbQ8[cb + m] << 7));
      diffwQ24 = silk_SMULBB(diffQ15, wghtQ9[cb + m]);
      sumErrorQ24 = s32(sumErrorQ24 + silk_abs(s32(diffwQ24 - (predQ24 >> 1))));
      predQ24 = diffwQ24;
    }
    errQ24[i] = sumErrorQ24;
    cb += lpcOrder;
  }
}

/// C `silk_NLSF_del_dec_quant`: writes [order] indices to [indices] from
/// [indOff]; returns the RD value in Q25.
int silkNlsfDelDecQuant(
  Int8List indices,
  int indOff,
  Int16List xQ10,
  Int16List wQ5,
  Uint8List predCoefQ8,
  Int16List ecIx,
  List<int> ecRatesQ5,
  int quantStepSizeQ16,
  int invQuantStepSizeQ6,
  int muQ20,
  int order,
) {
  const ext = _nlsfQuantMaxAmplitudeExt;
  const maxAmp = nlsfQuantMaxAmplitude;
  final indSort = Int32List(_delDecStates);
  final ind = Int8List(_delDecStates * maxLpcOrder);
  final prevOutQ10 = Int16List(2 * _delDecStates);
  final rdQ25 = Int32List(2 * _delDecStates);
  final rdMinQ25 = Int32List(_delDecStates);
  final rdMaxQ25 = Int32List(_delDecStates);
  final out0Table = Int32List(2 * ext);
  final out1Table = Int32List(2 * ext);

  for (var i = -ext; i <= ext - 1; i++) {
    var out0 = s16(silk_LSHIFT(i, 10));
    var out1 = s16(out0 + 1024);
    if (i > 0) {
      out0 = s16(out0 - _nlsfQuantLevelAdjQ10);
      out1 = s16(out1 - _nlsfQuantLevelAdjQ10);
    } else if (i == 0) {
      out1 = s16(out1 - _nlsfQuantLevelAdjQ10);
    } else if (i == -1) {
      out0 = s16(out0 + _nlsfQuantLevelAdjQ10);
    } else {
      out0 = s16(out0 + _nlsfQuantLevelAdjQ10);
      out1 = s16(out1 + _nlsfQuantLevelAdjQ10);
    }
    out0Table[i + ext] = silk_SMULBB(out0, quantStepSizeQ16) >> 16;
    out1Table[i + ext] = silk_SMULBB(out1, quantStepSizeQ16) >> 16;
  }

  var nStates = 1;
  rdQ25[0] = 0;
  prevOutQ10[0] = 0;
  for (var i = order - 1; i >= 0; i--) {
    final rates = ecIx[i];
    final inQ10 = xQ10[i];
    for (var j = 0; j < nStates; j++) {
      final predQ10 = silk_SMULBB(s16(predCoefQ8[i]), prevOutQ10[j]) >> 8;
      final resQ10 = inQ10 - predQ10;
      var indTmp = silk_SMULBB(invQuantStepSizeQ6, resQ10) >> 16;
      indTmp = silk_LIMIT(indTmp, -ext, ext - 1);
      ind[j * maxLpcOrder + i] = indTmp;
      final out0 = s16(out0Table[indTmp + ext] + predQ10);
      final out1 = s16(out1Table[indTmp + ext] + predQ10);
      prevOutQ10[j] = out0;
      prevOutQ10[j + nStates] = out1;
      int rate0Q5, rate1Q5;
      if (indTmp + 1 >= maxAmp) {
        if (indTmp + 1 == maxAmp) {
          rate0Q5 = ecRatesQ5[rates + indTmp + maxAmp];
          rate1Q5 = 280;
        } else {
          rate0Q5 = silk_SMLABB(280 - 43 * maxAmp, 43, indTmp);
          rate1Q5 = rate0Q5 + 43;
        }
      } else if (indTmp <= -maxAmp) {
        if (indTmp == -maxAmp) {
          rate0Q5 = 280;
          rate1Q5 = ecRatesQ5[rates + indTmp + 1 + maxAmp];
        } else {
          rate0Q5 = silk_SMLABB(280 - 43 * maxAmp, -43, indTmp);
          rate1Q5 = rate0Q5 - 43;
        }
      } else {
        rate0Q5 = ecRatesQ5[rates + indTmp + maxAmp];
        rate1Q5 = ecRatesQ5[rates + indTmp + 1 + maxAmp];
      }
      final rdTmpQ25 = rdQ25[j];
      var diffQ10 = inQ10 - out0;
      rdQ25[j] = silk_SMLABB(
        silk_MLA(rdTmpQ25, silk_SMULBB(diffQ10, diffQ10), wQ5[i]),
        muQ20,
        rate0Q5,
      );
      diffQ10 = inQ10 - out1;
      rdQ25[j + nStates] = silk_SMLABB(
        silk_MLA(rdTmpQ25, silk_SMULBB(diffQ10, diffQ10), wQ5[i]),
        muQ20,
        rate1Q5,
      );
    }

    if (nStates <= _delDecStates ~/ 2) {
      for (var j = 0; j < nStates; j++) {
        ind[(j + nStates) * maxLpcOrder + i] = ind[j * maxLpcOrder + i] + 1;
      }
      nStates <<= 1;
      for (var j = nStates; j < _delDecStates; j++) {
        ind[j * maxLpcOrder + i] = ind[(j - nStates) * maxLpcOrder + i];
      }
    } else {
      for (var j = 0; j < _delDecStates; j++) {
        if (rdQ25[j] > rdQ25[j + _delDecStates]) {
          rdMaxQ25[j] = rdQ25[j];
          rdMinQ25[j] = rdQ25[j + _delDecStates];
          rdQ25[j] = rdMinQ25[j];
          rdQ25[j + _delDecStates] = rdMaxQ25[j];
          final t = prevOutQ10[j];
          prevOutQ10[j] = prevOutQ10[j + _delDecStates];
          prevOutQ10[j + _delDecStates] = t;
          indSort[j] = j + _delDecStates;
        } else {
          rdMinQ25[j] = rdQ25[j];
          rdMaxQ25[j] = rdQ25[j + _delDecStates];
          indSort[j] = j;
        }
      }
      while (true) {
        var minMaxQ25 = silk_int32_MAX;
        var maxMinQ25 = 0;
        var indMinMax = 0;
        var indMaxMin = 0;
        for (var j = 0; j < _delDecStates; j++) {
          if (minMaxQ25 > rdMaxQ25[j]) {
            minMaxQ25 = rdMaxQ25[j];
            indMinMax = j;
          }
          if (maxMinQ25 < rdMinQ25[j]) {
            maxMinQ25 = rdMinQ25[j];
            indMaxMin = j;
          }
        }
        if (minMaxQ25 >= maxMinQ25) break;
        indSort[indMaxMin] = indSort[indMinMax] ^ _delDecStates;
        rdQ25[indMaxMin] = rdQ25[indMinMax + _delDecStates];
        prevOutQ10[indMaxMin] = prevOutQ10[indMinMax + _delDecStates];
        rdMinQ25[indMaxMin] = 0;
        rdMaxQ25[indMinMax] = silk_int32_MAX;
        ind.setRange(
          indMaxMin * maxLpcOrder,
          (indMaxMin + 1) * maxLpcOrder,
          ind,
          indMinMax * maxLpcOrder,
        );
      }
      for (var j = 0; j < _delDecStates; j++) {
        ind[j * maxLpcOrder + i] += indSort[j] >> _delDecStatesLog2;
      }
    }
  }

  var indTmp = 0;
  var minQ25 = silk_int32_MAX;
  for (var j = 0; j < 2 * _delDecStates; j++) {
    if (minQ25 > rdQ25[j]) {
      minQ25 = rdQ25[j];
      indTmp = j;
    }
  }
  final best = (indTmp & (_delDecStates - 1)) * maxLpcOrder;
  for (var j = 0; j < order; j++) {
    indices[indOff + j] = ind[best + j];
  }
  indices[indOff] += indTmp >> _delDecStatesLog2;
  return minQ25;
}

/// C `silk_NLSF_encode`: quantises [nlsfQ15] (stabilised and replaced by the
/// decoded NLSFs) into [nlsfIndices] (order + 1 entries); returns RD in Q25.
int silkNlsfEncode(
  Int8List nlsfIndices,
  Int16List nlsfQ15,
  NlsfCodebook cb,
  Int16List wQ2,
  int nlsfMuQ20,
  int nSurvivors,
  int signalType,
) {
  final order = cb.order;
  silkNlsfStabilize(nlsfQ15, cb.deltaMinQ15, order);

  final errQ24 = Int32List(cb.nVectors);
  silkNlsfVq(errQ24, nlsfQ15, cb.cb1NlsfQ8, cb.cb1WghtQ9, cb.nVectors, order);
  final tempIndices1 = Int32List(nSurvivors);
  _insertionSortIncreasing(errQ24, tempIndices1, cb.nVectors, nSurvivors);

  final rdQ25 = Int32List(nSurvivors);
  final tempIndices2 = Int8List(nSurvivors * maxLpcOrder);
  final resQ10 = Int16List(maxLpcOrder);
  final wAdjQ5 = Int16List(maxLpcOrder);
  final predQ8 = Uint8List(maxLpcOrder);
  final ecIx = Int16List(maxLpcOrder);
  final icdfOff = (signalType >> 1) * cb.nVectors;
  for (var s = 0; s < nSurvivors; s++) {
    final ind1 = tempIndices1[s];
    final base = ind1 * order;
    for (var i = 0; i < order; i++) {
      final nlsfTmpQ15 = s16(cb.cb1NlsfQ8[base + i] << 7);
      final wTmpQ9 = cb.cb1WghtQ9[base + i];
      resQ10[i] = silk_SMULBB(nlsfQ15[i] - nlsfTmpQ15, wTmpQ9) >> 14;
      wAdjQ5[i] = silk_DIV32_varQ(wQ2[i], silk_SMULBB(wTmpQ9, wTmpQ9), 21);
    }
    silkNlsfUnpack(ecIx, predQ8, cb, ind1);
    rdQ25[s] = silkNlsfDelDecQuant(
      tempIndices2,
      s * maxLpcOrder,
      resQ10,
      wAdjQ5,
      predQ8,
      ecIx,
      cb.ecRatesQ5,
      cb.quantStepSizeQ16,
      cb.invQuantStepSizeQ6,
      nlsfMuQ20,
      order,
    );
    final int probQ8;
    if (ind1 == 0) {
      probQ8 = 256 - cb.cb1Icdf[icdfOff + ind1];
    } else {
      probQ8 = cb.cb1Icdf[icdfOff + ind1 - 1] - cb.cb1Icdf[icdfOff + ind1];
    }
    final bitsQ7 = (8 << 7) - silk_lin2log(probQ8);
    rdQ25[s] = silk_SMLABB(rdQ25[s], bitsQ7, nlsfMuQ20 >> 2);
  }

  final bestIndex = Int32List(1);
  _insertionSortIncreasing(rdQ25, bestIndex, nSurvivors, 1);
  nlsfIndices[0] = tempIndices1[bestIndex[0]];
  nlsfIndices.setRange(1, 1 + order, tempIndices2, bestIndex[0] * maxLpcOrder);
  silkNlsfDecode(nlsfQ15, nlsfIndices, cb);
  return rdQ25[0];
}

/// C `silk_gains_quant`: quantises [gainQ16] in place into [ind]; returns
/// the updated `prev_ind`.
int silkGainsQuant(
  Int8List ind,
  Int32List gainQ16,
  int prevInd,
  int conditional,
  int nbSubfr,
) {
  for (var k = 0; k < nbSubfr; k++) {
    ind[k] = silk_SMULWB(_gainScaleQ16, silk_lin2log(gainQ16[k]) - _gainOffset);
    if (ind[k] < prevInd) ind[k]++;
    ind[k] = silk_LIMIT(ind[k], 0, _nLevelsQGain - 1);
    if (k == 0 && conditional == 0) {
      ind[k] = silk_LIMIT(
        ind[k],
        prevInd + _minDeltaGainQuant,
        _nLevelsQGain - 1,
      );
      prevInd = ind[k];
    } else {
      ind[k] = ind[k] - prevInd;
      final thr = 2 * _maxDeltaGainQuant - _nLevelsQGain + prevInd;
      if (ind[k] > thr) ind[k] = thr + ((ind[k] - thr + 1) >> 1);
      ind[k] = silk_LIMIT(ind[k], _minDeltaGainQuant, _maxDeltaGainQuant);
      if (ind[k] > thr) {
        prevInd = _s8(prevInd + (ind[k] << 1) - thr);
        prevInd = silk_min(prevInd, _nLevelsQGain - 1);
      } else {
        prevInd = _s8(prevInd + ind[k]);
      }
      ind[k] -= _minDeltaGainQuant;
    }
    gainQ16[k] = silk_log2lin(
      silk_min(silk_SMULWB(_gainInvScaleQ16, prevInd) + _gainOffset, 3967),
    );
  }
  return prevInd;
}

/// C `silk_gains_ID`.
int silkGainsId(Int8List ind, int nbSubfr) {
  var gainsId = 0;
  for (var k = 0; k < nbSubfr; k++) {
    gainsId = silk_ADD_LSHIFT32(ind[k], gainsId, 8);
  }
  return gainsId;
}

/// C `silk_VQ_WMat_EC_c`. [xxQ17]/[xXQ17] are read from offsets
/// [xxOff]/[xXOff]; [cbQ7] holds [l] rows of [_ltpOrder] taps.
/// Returns (ind, res_nrg_Q15, rate_dist_Q8, gain_Q7); `gain_Q7` keeps
/// [gainQ7In] when no codebook entry is accepted (C leaves it untouched).
(int, int, int, int) silkVqWMatEc(
  Int32List xxQ17,
  int xxOff,
  Int32List xXQ17,
  int xXOff,
  List<int> cbQ7,
  List<int> cbGainQ7,
  List<int> clQ5,
  int subfrLen,
  int maxGainQ7,
  int l, [
  int gainQ7In = 0,
]) {
  final negXX = List<int>.generate(
    5,
    (i) => s32(-silk_LSHIFT(xXQ17[xXOff + i], 7)),
  );
  var rateDistQ8 = silk_int32_MAX;
  var resNrgQ15 = silk_int32_MAX;
  var ind = 0;
  var gainQ7 = gainQ7In;
  int xx(int i) => xxQ17[xxOff + i];
  for (var k = 0; k < l; k++) {
    final r = k * _ltpOrder;
    final gainTmpQ7 = cbGainQ7[k];
    var sum1Q15 = 32801; // SILK_FIX_CONST(1.001, 15)
    final penalty = silk_LSHIFT(silk_max(gainTmpQ7 - maxGainQ7, 0), 11);
    var sum2 = silk_MLA(negXX[0], xx(1), cbQ7[r + 1]);
    sum2 = silk_MLA(sum2, xx(2), cbQ7[r + 2]);
    sum2 = silk_MLA(sum2, xx(3), cbQ7[r + 3]);
    sum2 = silk_MLA(sum2, xx(4), cbQ7[r + 4]);
    sum2 = silk_LSHIFT(sum2, 1);
    sum2 = silk_MLA(sum2, xx(0), cbQ7[r]);
    sum1Q15 = silk_SMLAWB(sum1Q15, sum2, cbQ7[r]);
    sum2 = silk_MLA(negXX[1], xx(7), cbQ7[r + 2]);
    sum2 = silk_MLA(sum2, xx(8), cbQ7[r + 3]);
    sum2 = silk_MLA(sum2, xx(9), cbQ7[r + 4]);
    sum2 = silk_LSHIFT(sum2, 1);
    sum2 = silk_MLA(sum2, xx(6), cbQ7[r + 1]);
    sum1Q15 = silk_SMLAWB(sum1Q15, sum2, cbQ7[r + 1]);
    sum2 = silk_MLA(negXX[2], xx(13), cbQ7[r + 3]);
    sum2 = silk_MLA(sum2, xx(14), cbQ7[r + 4]);
    sum2 = silk_LSHIFT(sum2, 1);
    sum2 = silk_MLA(sum2, xx(12), cbQ7[r + 2]);
    sum1Q15 = silk_SMLAWB(sum1Q15, sum2, cbQ7[r + 2]);
    sum2 = silk_MLA(negXX[3], xx(19), cbQ7[r + 4]);
    sum2 = silk_LSHIFT(sum2, 1);
    sum2 = silk_MLA(sum2, xx(18), cbQ7[r + 3]);
    sum1Q15 = silk_SMLAWB(sum1Q15, sum2, cbQ7[r + 3]);
    sum2 = silk_LSHIFT(negXX[4], 1);
    sum2 = silk_MLA(sum2, xx(24), cbQ7[r + 4]);
    sum1Q15 = silk_SMLAWB(sum1Q15, sum2, cbQ7[r + 4]);
    if (sum1Q15 >= 0) {
      final bitsResQ8 = silk_SMULBB(
        subfrLen,
        silk_lin2log(s32(sum1Q15 + penalty)) - (15 << 7),
      );
      final bitsTotQ8 = silk_ADD_LSHIFT32(bitsResQ8, clQ5[k], 3 - 1);
      if (bitsTotQ8 <= rateDistQ8) {
        rateDistQ8 = bitsTotQ8;
        resNrgQ15 = s32(sum1Q15 + penalty);
        ind = k;
        gainQ7 = gainTmpQ7;
      }
    }
  }
  return (ind, resNrgQ15, rateDistQ8, gainQ7);
}

/// C `silk_quant_LTP_gains`. Writes [bQ14] and [cbkIndex]; returns
/// (periodicity_index, sum_log_gain_Q7, pred_gain_dB_Q7). [sumLogGainQ7]
/// is the input value of the in/out C argument.
(int, int, int) silkQuantLtpGains(
  Int16List bQ14,
  Int8List cbkIndex,
  int sumLogGainQ7,
  Int32List xxQ17,
  Int32List xXQ17,
  int subfrLen,
  int nbSubfr,
) {
  final tempIdx = Int8List(4);
  var minRateDistQ7 = silk_int32_MAX;
  var bestSumLogGainQ7 = 0;
  var periodicityIndex = 0;
  var resNrgQ15 = 0;
  var gainQ7 = 0;
  for (var k = 0; k < 3; k++) {
    const gainSafety = 51; // SILK_FIX_CONST(0.4, 7)
    final clQ5 = silkLtpGainBitsQ5Ptrs[k];
    final cbkQ7 = silkLtpVqPtrsQ7[k];
    final cbkGainQ7 = silkLtpVqGainPtrsQ7[k];
    final cbkSize = silk_LTP_vq_sizes[k];
    resNrgQ15 = 0;
    var rateDistQ7 = 0;
    var sumLogGainTmpQ7 = sumLogGainQ7;
    for (var j = 0; j < nbSubfr; j++) {
      // SILK_FIX_CONST(MAX_SUM_LOG_GAIN_DB / 6.0, 7) = 5333, (7, 7) = 896.
      final maxGainQ7 =
          silk_log2lin((5333 - sumLogGainTmpQ7) + 896) - gainSafety;
      final (ind, resNrgSubfr, rateDistSubfr, g) = silkVqWMatEc(
        xxQ17,
        j * _ltpOrder * _ltpOrder,
        xXQ17,
        j * _ltpOrder,
        cbkQ7,
        cbkGainQ7,
        clQ5,
        subfrLen,
        maxGainQ7,
        cbkSize,
        gainQ7,
      );
      tempIdx[j] = ind;
      gainQ7 = g;
      resNrgQ15 = silk_ADD_POS_SAT32(resNrgQ15, resNrgSubfr);
      rateDistQ7 = silk_ADD_POS_SAT32(rateDistQ7, rateDistSubfr);
      sumLogGainTmpQ7 = silk_max(
        0,
        sumLogGainTmpQ7 + silk_lin2log(gainSafety + gainQ7) - 896,
      );
    }
    if (rateDistQ7 <= minRateDistQ7) {
      minRateDistQ7 = rateDistQ7;
      periodicityIndex = k;
      cbkIndex.setRange(0, nbSubfr, tempIdx);
      bestSumLogGainQ7 = sumLogGainTmpQ7;
    }
  }
  final cbkQ7 = silkLtpVqPtrsQ7[periodicityIndex];
  for (var j = 0; j < nbSubfr; j++) {
    for (var k = 0; k < _ltpOrder; k++) {
      bQ14[j * _ltpOrder + k] = cbkQ7[cbkIndex[j] * _ltpOrder + k] << 7;
    }
  }
  resNrgQ15 = nbSubfr == 2 ? resNrgQ15 >> 1 : resNrgQ15 >> 2;
  final predGainDbQ7 = silk_SMULBB(-3, silk_lin2log(resNrgQ15) - (15 << 7));
  return (periodicityIndex, bestSumLogGainQ7, predGainDbQ7);
}

void _encodeSplit(EcEnc enc, int pChild1, int p, List<int> shellTable) {
  if (p > 0) enc.icdf(pChild1, shellTable, 8, silk_shell_code_table_offsets[p]);
}

/// C `silk_shell_encoder`: 16 pulse magnitudes from [p0] at offset [o].
void silkShellEncoder(EcEnc enc, List<int> p0, [int o = 0]) {
  final p1 = List<int>.generate(8, (k) => p0[o + 2 * k] + p0[o + 2 * k + 1]);
  final p2 = List<int>.generate(4, (k) => p1[2 * k] + p1[2 * k + 1]);
  final p3 = List<int>.generate(2, (k) => p2[2 * k] + p2[2 * k + 1]);
  final p4 = p3[0] + p3[1];
  const t0 = silk_shell_code_table0, t1 = silk_shell_code_table1;
  const t2 = silk_shell_code_table2, t3 = silk_shell_code_table3;
  _encodeSplit(enc, p3[0], p4, t3);
  _encodeSplit(enc, p2[0], p3[0], t2);
  _encodeSplit(enc, p1[0], p2[0], t1);
  _encodeSplit(enc, p0[o + 0], p1[0], t0);
  _encodeSplit(enc, p0[o + 2], p1[1], t0);
  _encodeSplit(enc, p1[2], p2[1], t1);
  _encodeSplit(enc, p0[o + 4], p1[2], t0);
  _encodeSplit(enc, p0[o + 6], p1[3], t0);
  _encodeSplit(enc, p2[2], p3[1], t2);
  _encodeSplit(enc, p1[4], p2[2], t1);
  _encodeSplit(enc, p0[o + 8], p1[4], t0);
  _encodeSplit(enc, p0[o + 10], p1[5], t0);
  _encodeSplit(enc, p1[6], p2[3], t1);
  _encodeSplit(enc, p0[o + 12], p1[6], t0);
  _encodeSplit(enc, p0[o + 14], p1[7], t0);
}

/// C `silk_encode_signs`.
void silkEncodeSigns(
  EcEnc enc,
  Int8List pulses,
  int length,
  int signalType,
  int quantOffsetType,
  List<int> sumPulses,
) {
  final icdf = Uint8List(2);
  final icdfOff = 7 * (quantOffsetType + (signalType << 1));
  length = (length + _shellFrameLength ~/ 2) >> _log2ShellFrameLength;
  var q = 0;
  for (var i = 0; i < length; i++) {
    final p = sumPulses[i];
    if (p > 0) {
      icdf[0] = silk_sign_iCDF[icdfOff + silk_min(p & 0x1F, 6)];
      for (var j = 0; j < _shellFrameLength; j++) {
        if (pulses[q + j] != 0) {
          enc.icdf((pulses[q + j] >> 15) + 1, icdf, 8);
        }
      }
    }
    q += _shellFrameLength;
  }
}

/// C `silk_encode_pulses`. Like C, when [frameLength] is not a multiple of
/// 16 (120) the 16 entries after it are zeroed, so [pulses] must hold them.
void silkEncodePulses(
  EcEnc enc,
  int signalType,
  int quantOffsetType,
  Int8List pulses,
  int frameLength,
) {
  final pulsesComb = Int32List(8);
  var iter = frameLength >> _log2ShellFrameLength;
  if (iter * _shellFrameLength < frameLength) {
    iter++;
    pulses.fillRange(frameLength, frameLength + _shellFrameLength, 0);
  }
  final absPulses = Int32List(iter * _shellFrameLength);
  for (var i = 0; i < iter * _shellFrameLength; i++) {
    absPulses[i] = silk_abs(pulses[i]);
  }
  final sumPulses = Int32List(iter);
  final nRshifts = Int32List(iter);

  int combineAndCheck(
    Int32List out,
    int outOff,
    Int32List inp,
    int inOff,
    int maxPulses,
    int len,
  ) {
    for (var k = 0; k < len; k++) {
      final sum = inp[inOff + 2 * k] + inp[inOff + 2 * k + 1];
      if (sum > maxPulses) return 1;
      out[outOff + k] = sum;
    }
    return 0;
  }

  for (var i = 0; i < iter; i++) {
    final a = i * _shellFrameLength;
    while (true) {
      var scaleDown = combineAndCheck(
        pulsesComb,
        0,
        absPulses,
        a,
        silk_max_pulses_table[0],
        8,
      );
      scaleDown += combineAndCheck(
        pulsesComb,
        0,
        pulsesComb,
        0,
        silk_max_pulses_table[1],
        4,
      );
      scaleDown += combineAndCheck(
        pulsesComb,
        0,
        pulsesComb,
        0,
        silk_max_pulses_table[2],
        2,
      );
      scaleDown += combineAndCheck(
        sumPulses,
        i,
        pulsesComb,
        0,
        silk_max_pulses_table[3],
        1,
      );
      if (scaleDown != 0) {
        nRshifts[i]++;
        for (var k = 0; k < _shellFrameLength; k++) {
          absPulses[a + k] >>= 1;
        }
      } else {
        break;
      }
    }
  }

  var minSumBitsQ5 = silk_int32_MAX;
  var rateLevelIndex = 0;
  for (var k = 0; k < _nRateLevels - 1; k++) {
    final nBits = k * (_silkMaxPulses + 2);
    var sumBitsQ5 = silk_rate_levels_BITS_Q5[(signalType >> 1) * 9 + k];
    for (var i = 0; i < iter; i++) {
      if (nRshifts[i] > 0) {
        sumBitsQ5 += silk_pulses_per_block_BITS_Q5[nBits + _silkMaxPulses + 1];
      } else {
        sumBitsQ5 += silk_pulses_per_block_BITS_Q5[nBits + sumPulses[i]];
      }
    }
    if (sumBitsQ5 < minSumBitsQ5) {
      minSumBitsQ5 = sumBitsQ5;
      rateLevelIndex = k;
    }
  }
  enc.icdf(rateLevelIndex, silk_rate_levels_iCDF, 8, (signalType >> 1) * 9);

  final cdf = rateLevelIndex * (_silkMaxPulses + 2);
  const cdfLast = (_nRateLevels - 1) * (_silkMaxPulses + 2);
  for (var i = 0; i < iter; i++) {
    if (nRshifts[i] == 0) {
      enc.icdf(sumPulses[i], silk_pulses_per_block_iCDF, 8, cdf);
    } else {
      enc.icdf(_silkMaxPulses + 1, silk_pulses_per_block_iCDF, 8, cdf);
      for (var k = 0; k < nRshifts[i] - 1; k++) {
        enc.icdf(_silkMaxPulses + 1, silk_pulses_per_block_iCDF, 8, cdfLast);
      }
      enc.icdf(sumPulses[i], silk_pulses_per_block_iCDF, 8, cdfLast);
    }
  }

  for (var i = 0; i < iter; i++) {
    if (sumPulses[i] > 0) {
      silkShellEncoder(enc, absPulses, i * _shellFrameLength);
    }
  }

  for (var i = 0; i < iter; i++) {
    if (nRshifts[i] > 0) {
      final pp = i * _shellFrameLength;
      final nLS = nRshifts[i] - 1;
      for (var k = 0; k < _shellFrameLength; k++) {
        final absQ = _s8(silk_abs(pulses[pp + k]));
        for (var j = nLS; j > 0; j--) {
          enc.icdf((absQ >> j) & 1, silk_lsb_iCDF, 8);
        }
        enc.icdf(absQ & 1, silk_lsb_iCDF, 8);
      }
    }
  }

  silkEncodeSigns(
    enc,
    pulses,
    frameLength,
    signalType,
    quantOffsetType,
    sumPulses,
  );
}

/// C `silk_stereo_find_predictor`: returns (pred_Q13, ratio_Q14);
/// [midResAmpQ0] (2 entries) is updated in place.
(int, int) silkStereoFindPredictor(
  Int16List x,
  int xOff,
  Int16List y,
  int yOff,
  Int32List midResAmpQ0,
  int length,
  int smoothCoefQ16,
) {
  var (nrgx, scale1) = silk_sum_sqr_shift(x, xOff, length);
  var (nrgy, scale2) = silk_sum_sqr_shift(y, yOff, length);
  var scale = silk_max(scale1, scale2);
  scale = scale + (scale & 1);
  nrgy = nrgy >> (scale - scale2);
  nrgx = nrgx >> (scale - scale1);
  nrgx = silk_max(nrgx, 1);
  final corr = silk_inner_prod_aligned_scale(x, xOff, y, yOff, scale, length);
  var predQ13 = silk_DIV32_varQ(corr, nrgx, 13);
  predQ13 = silk_LIMIT(predQ13, -(1 << 14), 1 << 14);
  final pred2Q10 = silk_SMULWB(predQ13, predQ13);
  smoothCoefQ16 = silk_max(smoothCoefQ16, silk_abs(pred2Q10));
  scale >>= 1;
  midResAmpQ0[0] = silk_SMLAWB(
    midResAmpQ0[0],
    s32(silk_LSHIFT(silk_SQRT_APPROX(nrgx), scale) - midResAmpQ0[0]),
    smoothCoefQ16,
  );
  nrgy = silk_SUB_LSHIFT32(nrgy, silk_SMULWB(corr, predQ13), 3 + 1);
  nrgy = silk_ADD_LSHIFT32(nrgy, silk_SMULWB(nrgx, pred2Q10), 6);
  midResAmpQ0[1] = silk_SMLAWB(
    midResAmpQ0[1],
    s32(silk_LSHIFT(silk_SQRT_APPROX(nrgy), scale) - midResAmpQ0[1]),
    smoothCoefQ16,
  );
  var ratioQ14 = silk_DIV32_varQ(
    midResAmpQ0[1],
    silk_max(midResAmpQ0[0], 1),
    14,
  );
  ratioQ14 = silk_LIMIT(ratioQ14, 0, 32767);
  return (predQ13, ratioQ14);
}

/// C `silk_stereo_quant_pred`. [ix] holds C `ix[2][3]` row-major from
/// [ixOff]; [predQ13] (2 entries) is quantised in place.
void silkStereoQuantPred(Int32List predQ13, Int8List ix, [int ixOff = 0]) {
  var quantPredQ13 = 0;
  for (var n = 0; n < 2; n++) {
    final row = ixOff + 3 * n;
    var errMinQ13 = silk_int32_MAX;
    search:
    for (var i = 0; i < _stereoQuantTabSize - 1; i++) {
      final lowQ13 = silk_stereo_pred_quant_Q13[i];
      final stepQ13 = silk_SMULWB(
        silk_stereo_pred_quant_Q13[i + 1] - lowQ13,
        6554, // SILK_FIX_CONST(0.5 / STEREO_QUANT_SUB_STEPS, 16)
      );
      for (var j = 0; j < _stereoQuantSubSteps; j++) {
        final lvlQ13 = silk_SMLABB(lowQ13, stepQ13, 2 * j + 1);
        final errQ13 = silk_abs(predQ13[n] - lvlQ13);
        if (errQ13 < errMinQ13) {
          errMinQ13 = errQ13;
          quantPredQ13 = lvlQ13;
          ix[row] = i;
          ix[row + 1] = j;
        } else {
          break search;
        }
      }
    }
    ix[row + 2] = ix[row] ~/ 3;
    ix[row] -= ix[row + 2] * 3;
    predQ13[n] = quantPredQ13;
  }
  predQ13[0] -= predQ13[1];
}

/// C `silk_stereo_encode_pred`. [ix] as in [silkStereoQuantPred].
void silkStereoEncodePred(EcEnc enc, Int8List ix, [int ixOff = 0]) {
  final n = 5 * ix[ixOff + 2] + ix[ixOff + 5];
  assert(n < 25);
  enc.icdf(n, silk_stereo_pred_joint_iCDF, 8);
  for (var k = 0; k < 2; k++) {
    enc.icdf(ix[ixOff + 3 * k], silk_uniform3_iCDF, 8);
    enc.icdf(ix[ixOff + 3 * k + 1], silk_uniform5_iCDF, 8);
  }
}

/// C `silk_stereo_encode_mid_only`.
void silkStereoEncodeMidOnly(EcEnc enc, int midOnlyFlag) {
  enc.icdf(midOnlyFlag, silk_stereo_only_code_mid_iCDF, 8);
}
