// Pure-Dart port of the libopus SILK NLSF/LPC helpers used by the decoder
// (v1.5.2, FIXED_POINT): NLSF_unpack.c, NLSF_decode.c, NLSF2A.c,
// NLSF_stabilize.c, LPC_inv_pred_gain.c, LPC_fit.c, sort.c,
// LPC_analysis_filter.c, plus the NLSF codebook structs.
//
// Copyright (c) 2006-2011 Skype Limited. BSD 3-clause licence:
// LICENSES/opus.txt.

import 'dart:typed_data';

import 'sigproc.dart';
import 'tables.dart';

const int maxLpcOrder = 16;
const int silkMaxOrderLpc = 24;
const int nlsfQuantMaxAmplitude = 4;
const int maxLpcStabilizeIterations = 16;

/// C `silk_NLSF_CB_struct`.
class NlsfCodebook {
  const NlsfCodebook({
    required this.nVectors,
    required this.order,
    required this.quantStepSizeQ16,
    required this.invQuantStepSizeQ6,
    required this.cb1NlsfQ8,
    required this.cb1WghtQ9,
    required this.cb1Icdf,
    required this.predQ8,
    required this.ecSel,
    required this.ecIcdf,
    required this.ecRatesQ5,
    required this.deltaMinQ15,
  });

  final int nVectors;
  final int order;
  final int quantStepSizeQ16;
  final int invQuantStepSizeQ6;
  final List<int> cb1NlsfQ8;
  final List<int> cb1WghtQ9;
  final List<int> cb1Icdf;
  final List<int> predQ8;
  final List<int> ecSel;
  final List<int> ecIcdf;
  final List<int> ecRatesQ5;
  final List<int> deltaMinQ15;
}

/// C `silk_NLSF_CB_NB_MB`.
const NlsfCodebook silkNlsfCbNbMb = NlsfCodebook(
  nVectors: 32,
  order: 10,
  quantStepSizeQ16: 11796, // SILK_FIX_CONST(0.18, 16)
  invQuantStepSizeQ6: 356, // SILK_FIX_CONST(1.0 / 0.18, 6)
  cb1NlsfQ8: silk_NLSF_CB1_NB_MB_Q8,
  cb1WghtQ9: silk_NLSF_CB1_Wght_Q9,
  cb1Icdf: silk_NLSF_CB1_iCDF_NB_MB,
  predQ8: silk_NLSF_PRED_NB_MB_Q8,
  ecSel: silk_NLSF_CB2_SELECT_NB_MB,
  ecIcdf: silk_NLSF_CB2_iCDF_NB_MB,
  ecRatesQ5: silk_NLSF_CB2_BITS_NB_MB_Q5,
  deltaMinQ15: silk_NLSF_DELTA_MIN_NB_MB_Q15,
);

/// C `silk_NLSF_CB_WB`.
const NlsfCodebook silkNlsfCbWb = NlsfCodebook(
  nVectors: 32,
  order: 16,
  quantStepSizeQ16: 9830, // SILK_FIX_CONST(0.15, 16)
  invQuantStepSizeQ6: 427, // SILK_FIX_CONST(1.0 / 0.15, 6)
  cb1NlsfQ8: silk_NLSF_CB1_WB_Q8,
  cb1WghtQ9: silk_NLSF_CB1_WB_Wght_Q9,
  cb1Icdf: silk_NLSF_CB1_iCDF_WB,
  predQ8: silk_NLSF_PRED_WB_Q8,
  ecSel: silk_NLSF_CB2_SELECT_WB,
  ecIcdf: silk_NLSF_CB2_iCDF_WB,
  ecRatesQ5: silk_NLSF_CB2_BITS_WB_Q5,
  deltaMinQ15: silk_NLSF_DELTA_MIN_WB_Q15,
);

/// C `silk_LTP_gain_iCDF_ptrs`, `silk_LTP_vq_ptrs_Q7` etc.
const List<List<int>> silkLtpGainIcdfPtrs = [
  silk_LTP_gain_iCDF_0, silk_LTP_gain_iCDF_1, silk_LTP_gain_iCDF_2, //
];
const List<List<int>> silkLtpGainBitsQ5Ptrs = [
  silk_LTP_gain_BITS_Q5_0,
  silk_LTP_gain_BITS_Q5_1,
  silk_LTP_gain_BITS_Q5_2,
];
const List<List<int>> silkLtpVqPtrsQ7 = [
  silk_LTP_gain_vq_0, silk_LTP_gain_vq_1, silk_LTP_gain_vq_2, //
];
const List<List<int>> silkLtpVqGainPtrsQ7 = [
  silk_LTP_gain_vq_0_gain,
  silk_LTP_gain_vq_1_gain,
  silk_LTP_gain_vq_2_gain,
];
const List<List<int>> silkLbrrFlagsIcdfPtr = [
  silk_LBRR_flags_2_iCDF, silk_LBRR_flags_3_iCDF, //
];

/// C `silk_NLSF_unpack`.
void silkNlsfUnpack(
  Int16List ecIx,
  Uint8List predQ8,
  NlsfCodebook cb,
  int cb1Index,
) {
  var sel = cb1Index * cb.order ~/ 2;
  for (var i = 0; i < cb.order; i += 2) {
    final entry = cb.ecSel[sel++];
    ecIx[i] = ((entry >> 1) & 7) * (2 * nlsfQuantMaxAmplitude + 1);
    predQ8[i] = cb.predQ8[i + (entry & 1) * (cb.order - 1)];
    ecIx[i + 1] = ((entry >> 5) & 7) * (2 * nlsfQuantMaxAmplitude + 1);
    predQ8[i + 1] = cb.predQ8[i + ((entry >> 4) & 1) * (cb.order - 1) + 1];
  }
}

void _nlsfResidualDequant(
  Int16List xQ10,
  Int8List indices,
  int indOff,
  Uint8List predCoefQ8,
  int quantStepSizeQ16,
  int order,
) {
  var outQ10 = 0;
  for (var i = order - 1; i >= 0; i--) {
    final predQ10 = silk_SMULBB(outQ10, predCoefQ8[i]) >> 8;
    outQ10 = indices[indOff + i] << 10;
    if (outQ10 > 0) {
      outQ10 -= 102; // SILK_FIX_CONST(NLSF_QUANT_LEVEL_ADJ, 10)
    } else if (outQ10 < 0) {
      outQ10 += 102;
    }
    outQ10 = silk_SMLAWB(predQ10, outQ10, quantStepSizeQ16);
    xQ10[i] = outQ10;
  }
}

/// C `silk_NLSF_decode`.
void silkNlsfDecode(Int16List nlsfQ15, Int8List nlsfIndices, NlsfCodebook cb) {
  final predQ8 = Uint8List(maxLpcOrder);
  final ecIx = Int16List(maxLpcOrder);
  final resQ10 = Int16List(maxLpcOrder);
  silkNlsfUnpack(ecIx, predQ8, cb, nlsfIndices[0]);
  _nlsfResidualDequant(
    resQ10,
    nlsfIndices,
    1,
    predQ8,
    cb.quantStepSizeQ16,
    cb.order,
  );
  final base = nlsfIndices[0] * cb.order;
  for (var i = 0; i < cb.order; i++) {
    final tmp = silk_ADD_LSHIFT32(
      silk_DIV32(resQ10[i] << 14, cb.cb1WghtQ9[base + i]),
      cb.cb1NlsfQ8[base + i],
      7,
    );
    nlsfQ15[i] = silk_LIMIT(tmp, 0, 32767);
  }
  silkNlsfStabilize(nlsfQ15, cb.deltaMinQ15, cb.order);
}

/// C `silk_insertion_sort_increasing_all_values_int16`.
void silkInsertionSortIncreasingAllValuesInt16(Int16List a, int l) {
  for (var i = 1; i < l; i++) {
    final value = a[i];
    var j = i - 1;
    for (; j >= 0 && value < a[j]; j--) {
      a[j + 1] = a[j];
    }
    a[j + 1] = value;
  }
}

/// C `silk_NLSF_stabilize`.
void silkNlsfStabilize(Int16List nlsfQ15, List<int> nDeltaMinQ15, int l) {
  var loops = 0;
  for (; loops < 20; loops++) {
    var minDiffQ15 = nlsfQ15[0] - nDeltaMinQ15[0];
    var ii = 0;
    for (var i = 1; i <= l - 1; i++) {
      final diff = nlsfQ15[i] - (nlsfQ15[i - 1] + nDeltaMinQ15[i]);
      if (diff < minDiffQ15) {
        minDiffQ15 = diff;
        ii = i;
      }
    }
    final diff = (1 << 15) - (nlsfQ15[l - 1] + nDeltaMinQ15[l]);
    if (diff < minDiffQ15) {
      minDiffQ15 = diff;
      ii = l;
    }
    if (minDiffQ15 >= 0) return;
    if (ii == 0) {
      nlsfQ15[0] = nDeltaMinQ15[0];
    } else if (ii == l) {
      nlsfQ15[l - 1] = (1 << 15) - nDeltaMinQ15[l];
    } else {
      var minCenter = 0;
      for (var k = 0; k < ii; k++) {
        minCenter += nDeltaMinQ15[k];
      }
      minCenter += nDeltaMinQ15[ii] >> 1;
      var maxCenter = 1 << 15;
      for (var k = l; k > ii; k--) {
        maxCenter -= nDeltaMinQ15[k];
      }
      maxCenter -= nDeltaMinQ15[ii] >> 1;
      final center = s16(
        silk_LIMIT(
          silk_RSHIFT_ROUND(nlsfQ15[ii - 1] + nlsfQ15[ii], 1),
          minCenter,
          maxCenter,
        ),
      );
      nlsfQ15[ii - 1] = center - (nDeltaMinQ15[ii] >> 1);
      nlsfQ15[ii] = nlsfQ15[ii - 1] + nDeltaMinQ15[ii];
    }
  }
  if (loops == 20) {
    silkInsertionSortIncreasingAllValuesInt16(nlsfQ15, l);
    nlsfQ15[0] = silk_max(nlsfQ15[0], nDeltaMinQ15[0]);
    for (var i = 1; i < l; i++) {
      nlsfQ15[i] = silk_max(
        nlsfQ15[i],
        silk_SAT16(nlsfQ15[i - 1] + nDeltaMinQ15[i]),
      );
    }
    nlsfQ15[l - 1] = silk_min(nlsfQ15[l - 1], (1 << 15) - nDeltaMinQ15[l]);
    for (var i = l - 2; i >= 0; i--) {
      nlsfQ15[i] = silk_min(nlsfQ15[i], nlsfQ15[i + 1] - nDeltaMinQ15[i + 1]);
    }
  }
}

const int _qaInv = 24;
const int _aLimit = 16773022; // SILK_FIX_CONST(0.99975, 24)
const int _minInvGainQ30 = 107374; // SILK_FIX_CONST(1/1e4, 30)

int _mul32FracQ(int a, int b, int q) => s32(silk_RSHIFT_ROUND(a * b, q));

int _lpcInversePredGainQa(Int32List aQa, int order) {
  var invGainQ30 = 1 << 30;
  var k = order - 1;
  for (; k > 0; k--) {
    if (aQa[k] > _aLimit || aQa[k] < -_aLimit) return 0;
    final rcQ31 = s32(-silk_LSHIFT(aQa[k], 31 - _qaInv));
    final rcMult1Q30 = s32((1 << 30) - silk_SMMUL(rcQ31, rcQ31));
    invGainQ30 = silk_LSHIFT(silk_SMMUL(invGainQ30, rcMult1Q30), 2);
    if (invGainQ30 < _minInvGainQ30) return 0;
    final mult2Q = 32 - silk_CLZ32(silk_abs(rcMult1Q30));
    final rcMult2 = silk_INVERSE32_varQ(rcMult1Q30, mult2Q + 30);
    for (var n = 0; n < (k + 1) >> 1; n++) {
      final tmp1 = aQa[n];
      final tmp2 = aQa[k - n - 1];
      var tmp64 = silk_RSHIFT_ROUND(
        silk_SUB_SAT32(tmp1, _mul32FracQ(tmp2, rcQ31, 31)) * rcMult2,
        mult2Q,
      );
      if (tmp64 > silk_int32_MAX || tmp64 < silk_int32_MIN) return 0;
      aQa[n] = tmp64;
      tmp64 = silk_RSHIFT_ROUND(
        silk_SUB_SAT32(tmp2, _mul32FracQ(tmp1, rcQ31, 31)) * rcMult2,
        mult2Q,
      );
      if (tmp64 > silk_int32_MAX || tmp64 < silk_int32_MIN) return 0;
      aQa[k - n - 1] = tmp64;
    }
  }
  if (aQa[k] > _aLimit || aQa[k] < -_aLimit) return 0;
  final rcQ31 = s32(-silk_LSHIFT(aQa[0], 31 - _qaInv));
  final rcMult1Q30 = s32((1 << 30) - silk_SMMUL(rcQ31, rcQ31));
  invGainQ30 = silk_LSHIFT(silk_SMMUL(invGainQ30, rcMult1Q30), 2);
  if (invGainQ30 < _minInvGainQ30) return 0;
  return invGainQ30;
}

/// C `silk_LPC_inverse_pred_gain_c`.
int silkLpcInversePredGain(Int16List aQ12, int order, [int off = 0]) {
  final aQa = Int32List(silkMaxOrderLpc);
  var dcResp = 0;
  for (var k = 0; k < order; k++) {
    dcResp += aQ12[off + k];
    aQa[k] = aQ12[off + k] << (_qaInv - 12);
  }
  if (dcResp >= 4096) return 0;
  return _lpcInversePredGainQa(aQa, order);
}

/// C `silk_LPC_fit`.
void silkLpcFit(Int16List aQout, Int32List aQin, int qout, int qin, int d) {
  var i = 0;
  var idx = 0;
  for (; i < 10; i++) {
    var maxabs = 0;
    for (var k = 0; k < d; k++) {
      final absval = silk_abs(aQin[k]);
      if (absval > maxabs) {
        maxabs = absval;
        idx = k;
      }
    }
    maxabs = silk_RSHIFT_ROUND(maxabs, qin - qout);
    if (maxabs > silk_int16_MAX) {
      maxabs = silk_min(maxabs, 163838);
      final chirpQ16 =
          65470 -
          silk_DIV32(
            silk_LSHIFT(maxabs - silk_int16_MAX, 14),
            silk_MUL(maxabs, idx + 1) >> 2,
          );
      silk_bwexpander_32(aQin, d, chirpQ16);
    } else {
      break;
    }
  }
  if (i == 10) {
    for (var k = 0; k < d; k++) {
      aQout[k] = silk_SAT16(silk_RSHIFT_ROUND(aQin[k], qin - qout));
      aQin[k] = silk_LSHIFT(aQout[k], qin - qout);
    }
  } else {
    for (var k = 0; k < d; k++) {
      aQout[k] = silk_RSHIFT_ROUND(aQin[k], qin - qout);
    }
  }
}

const int _qa = 16;
const List<int> _ordering16 = [
  0,
  15,
  8,
  7,
  4,
  11,
  12,
  3,
  2,
  13,
  10,
  5,
  6,
  9,
  14,
  1,
];
const List<int> _ordering10 = [0, 9, 6, 3, 4, 5, 8, 1, 2, 7];

void _nlsf2aFindPoly(Int32List out, Int32List cLsf, int cOff, int dd) {
  out[0] = 1 << _qa;
  out[1] = -cLsf[cOff];
  for (var k = 1; k < dd; k++) {
    final ftmp = cLsf[cOff + 2 * k];
    out[k + 1] = (out[k - 1] << 1) - silk_RSHIFT_ROUND(ftmp * out[k], _qa);
    for (var n = k; n > 1; n--) {
      out[n] += out[n - 2] - silk_RSHIFT_ROUND(ftmp * out[n - 1], _qa);
    }
    out[1] -= ftmp;
  }
}

/// C `silk_NLSF2A`.
void silkNlsf2a(Int16List aQ12, Int16List nlsf, int d, [int aOff = 0]) {
  final ordering = d == 16 ? _ordering16 : _ordering10;
  final cosLsfQa = Int32List(silkMaxOrderLpc);
  final p = Int32List(silkMaxOrderLpc ~/ 2 + 1);
  final q = Int32List(silkMaxOrderLpc ~/ 2 + 1);
  final a32Qa1 = Int32List(silkMaxOrderLpc);
  for (var k = 0; k < d; k++) {
    final fInt = nlsf[k] >> (15 - 7);
    final fFrac = nlsf[k] - (fInt << (15 - 7));
    final cosVal = silk_LSFCosTab_FIX_Q12[fInt];
    final delta = silk_LSFCosTab_FIX_Q12[fInt + 1] - cosVal;
    cosLsfQa[ordering[k]] = silk_RSHIFT_ROUND(
      (cosVal << 8) + delta * fFrac,
      20 - _qa,
    );
  }
  final dd = d >> 1;
  _nlsf2aFindPoly(p, cosLsfQa, 0, dd);
  _nlsf2aFindPoly(q, cosLsfQa, 1, dd);
  for (var k = 0; k < dd; k++) {
    final ptmp = p[k + 1] + p[k];
    final qtmp = q[k + 1] - q[k];
    a32Qa1[k] = -qtmp - ptmp;
    a32Qa1[d - k - 1] = qtmp - ptmp;
  }
  final a = aOff == 0 ? aQ12 : Int16List(d);
  silkLpcFit(a, a32Qa1, 12, _qa + 1, d);
  for (
    var i = 0;
    silkLpcInversePredGain(a, d) == 0 && i < maxLpcStabilizeIterations;
    i++
  ) {
    silk_bwexpander_32(a32Qa1, d, 65536 - (2 << i));
    for (var k = 0; k < d; k++) {
      a[k] = silk_RSHIFT_ROUND(a32Qa1[k], _qa + 1 - 12);
    }
  }
  if (aOff != 0) aQ12.setRange(aOff, aOff + d, a);
}

/// C `silk_LPC_analysis_filter`.
void silkLpcAnalysisFilter(
  Int16List out,
  int outOff,
  Int16List inp,
  int inOff,
  Int16List b,
  int bOff,
  int len,
  int d,
) {
  for (var ix = d; ix < len; ix++) {
    final p = inOff + ix - 1;
    var acc = inp[p] * b[bOff];
    for (var j = 1; j < d; j++) {
      acc += inp[p - j] * b[bOff + j];
    }
    final out32Q12 = s32((inp[p + 1] << 12) - s32(acc));
    out[outOff + ix] = silk_SAT16(silk_RSHIFT_ROUND(out32Q12, 12));
  }
  out.fillRange(outOff, outOff + d, 0);
}
