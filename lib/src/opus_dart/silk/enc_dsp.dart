// Pure-Dart port of the libopus SILK encoder DSP helpers (v1.5.2,
// FIXED_POINT, generic C): A2NLSF.c, ana_filt_bank_1.c, biquad_alt.c,
// sigm_Q15.c, sort.c, interpolate.c, LP_variable_cutoff.c, resampler_down2.c,
// resampler_down2_3.c and fixed/{schur,schur64,k2a,k2a_Q16,autocorr,
// apply_sine_window,warped_autocorrelation,burg_modified,corrMatrix,
// residual_energy16,residual_energy,regularize_correlations,vector_ops,
// LTP_analysis_filter,find_LTP,find_LPC}_FIX.c.
//
// Copyright (c) 2006-2011 Skype Limited. BSD 3-clause licence:
// LICENSES/opus.txt.

import 'dart:typed_data';

import '../celt/celt_lpc.dart' show celtAutocorr;
import '../celt/pitch.dart' show celtInnerProd, celtPitchXcorr;
import 'nlsf.dart';
import 'sigproc.dart';
import 'tables.dart';

const int _maxNbSubfr = 4;
const int _ltpOrder = 5;
const int _maxShapeLpcOrder = 24;

// ---------------------------------------------------------------------------
// A2NLSF.c

const int _binDivStepsA2nlsf = 3;
const int _maxIterationsA2nlsf = 16;
const int _lsfCosTabSzFix = 128;

void _a2nlsfTransPoly(Int32List p, int dd) {
  for (var k = 2; k <= dd; k++) {
    for (var n = dd; n > k; n--) {
      p[n - 2] -= p[n];
    }
    p[k - 2] -= silk_LSHIFT(p[k], 1);
  }
}

int _a2nlsfEvalPoly(Int32List p, int x, int dd) {
  var y32 = p[dd];
  final xQ16 = silk_LSHIFT(x, 4);
  for (var n = dd - 1; n >= 0; n--) {
    y32 = silk_SMLAWW(p[n], y32, xQ16);
  }
  return y32;
}

void _a2nlsfInit(Int32List aQ16, Int32List p, Int32List q, int dd) {
  p[dd] = 1 << 16;
  q[dd] = 1 << 16;
  for (var k = 0; k < dd; k++) {
    p[k] = -aQ16[dd - k - 1] - aQ16[dd + k];
    q[k] = -aQ16[dd - k - 1] + aQ16[dd + k];
  }
  for (var k = dd; k > 0; k--) {
    p[k - 1] -= p[k];
    q[k - 1] += q[k];
  }
  _a2nlsfTransPoly(p, dd);
  _a2nlsfTransPoly(q, dd);
}

/// C `silk_A2NLSF`. [aQ16] is modified (bandwidth expansion) when no
/// stable root set is found at first.
void silkA2nlsf(Int16List nlsf, Int32List aQ16, int d) {
  final p = Int32List(silkMaxOrderLpc ~/ 2 + 1);
  final q = Int32List(silkMaxOrderLpc ~/ 2 + 1);
  final pq = [p, q];
  final dd = d >> 1;
  _a2nlsfInit(aQ16, p, q, dd);
  var poly = p;
  var xlo = silk_LSFCosTab_FIX_Q12[0];
  var ylo = _a2nlsfEvalPoly(poly, xlo, dd);
  int rootIx;
  if (ylo < 0) {
    nlsf[0] = 0;
    poly = q;
    ylo = _a2nlsfEvalPoly(poly, xlo, dd);
    rootIx = 1;
  } else {
    rootIx = 0;
  }
  var k = 1;
  var i = 0;
  var thr = 0;
  while (true) {
    var xhi = silk_LSFCosTab_FIX_Q12[k];
    var yhi = _a2nlsfEvalPoly(poly, xhi, dd);
    if ((ylo <= 0 && yhi >= thr) || (ylo >= 0 && yhi <= -thr)) {
      thr = yhi == 0 ? 1 : 0;
      var ffrac = -256;
      for (var m = 0; m < _binDivStepsA2nlsf; m++) {
        final xmid = silk_RSHIFT_ROUND(xlo + xhi, 1);
        final ymid = _a2nlsfEvalPoly(poly, xmid, dd);
        if ((ylo <= 0 && ymid >= 0) || (ylo >= 0 && ymid <= 0)) {
          xhi = xmid;
          yhi = ymid;
        } else {
          xlo = xmid;
          ylo = ymid;
          ffrac += 128 >> m;
        }
      }
      if (silk_abs(ylo) < 65536) {
        final den = s32(ylo - yhi);
        final nom = s32(silk_LSHIFT(ylo, 8 - _binDivStepsA2nlsf) + (den >> 1));
        if (den != 0) ffrac += silk_DIV32(nom, den);
      } else {
        ffrac += silk_DIV32(ylo, s32(ylo - yhi) >> (8 - _binDivStepsA2nlsf));
      }
      nlsf[rootIx] = silk_min((k << 8) + ffrac, silk_int16_MAX);
      rootIx++;
      if (rootIx >= d) break;
      poly = pq[rootIx & 1];
      xlo = silk_LSFCosTab_FIX_Q12[k - 1];
      ylo = silk_LSHIFT(1 - (rootIx & 2), 12);
    } else {
      k++;
      xlo = xhi;
      ylo = yhi;
      thr = 0;
      if (k > _lsfCosTabSzFix) {
        i++;
        if (i > _maxIterationsA2nlsf) {
          nlsf[0] = (1 << 15) ~/ (d + 1);
          for (k = 1; k < d; k++) {
            nlsf[k] = nlsf[k - 1] + nlsf[0];
          }
          return;
        }
        silk_bwexpander_32(aQ16, d, 65536 - (1 << i));
        _a2nlsfInit(aQ16, p, q, dd);
        poly = p;
        xlo = silk_LSFCosTab_FIX_Q12[0];
        ylo = _a2nlsfEvalPoly(poly, xlo, dd);
        if (ylo < 0) {
          nlsf[0] = 0;
          poly = q;
          ylo = _a2nlsfEvalPoly(poly, xlo, dd);
          rootIx = 1;
        } else {
          rootIx = 0;
        }
        k = 1;
      }
    }
  }
}

// ---------------------------------------------------------------------------
// ana_filt_bank_1.c, biquad_alt.c, sigm_Q15.c, sort.c

const int _aFb1_20 = 5394 << 1;
const int _aFb1_21 = -24290;

/// C `silk_ana_filt_bank_1`: splits [n] samples into low/high bands of
/// `n / 2` samples each. [s] is the 2-element filter state.
void silkAnaFiltBank1(
  Int16List inp,
  int inOff,
  Int32List s,
  Int16List outL,
  int outLOff,
  Int16List outH,
  int outHOff,
  int n,
) {
  final n2 = n >> 1;
  for (var k = 0; k < n2; k++) {
    var in32 = inp[inOff + 2 * k] << 10;
    var y = s32(in32 - s[0]);
    var x = silk_SMLAWB(y, y, _aFb1_21);
    final out1 = s32(s[0] + x);
    s[0] = in32 + x;
    in32 = inp[inOff + 2 * k + 1] << 10;
    y = s32(in32 - s[1]);
    x = silk_SMULWB(y, _aFb1_20);
    final out2 = s32(s[1] + x);
    s[1] = in32 + x;
    outL[outLOff + k] = silk_SAT16(silk_RSHIFT_ROUND(s32(out2 + out1), 11));
    outH[outHOff + k] = silk_SAT16(silk_RSHIFT_ROUND(s32(out2 - out1), 11));
  }
}

/// C `silk_biquad_alt_stride1`. [inp] and [out] may be the same buffer.
void silkBiquadAltStride1(
  Int16List inp,
  int inOff,
  List<int> bQ28,
  List<int> aQ28,
  Int32List s,
  Int16List out,
  int outOff,
  int len,
) {
  final a0L = s32(-aQ28[0]) & 0x3FFF;
  final a0U = s32(-aQ28[0]) >> 14;
  final a1L = s32(-aQ28[1]) & 0x3FFF;
  final a1U = s32(-aQ28[1]) >> 14;
  for (var k = 0; k < len; k++) {
    final inval = inp[inOff + k];
    final out32Q14 = silk_LSHIFT(silk_SMLAWB(s[0], bQ28[0], inval), 2);
    s[0] = s[1] + silk_RSHIFT_ROUND(silk_SMULWB(out32Q14, a0L), 14);
    s[0] = silk_SMLAWB(s[0], out32Q14, a0U);
    s[0] = silk_SMLAWB(s[0], bQ28[1], inval);
    s[1] = silk_RSHIFT_ROUND(silk_SMULWB(out32Q14, a1L), 14);
    s[1] = silk_SMLAWB(s[1], out32Q14, a1U);
    s[1] = silk_SMLAWB(s[1], bQ28[2], inval);
    out[outOff + k] = silk_SAT16(s32(out32Q14 + (1 << 14) - 1) >> 14);
  }
}

/// C `silk_biquad_alt_stride2_c`: interleaved stereo; [s] has 4 elements,
/// [len] is the number of sample pairs.
void silkBiquadAltStride2(
  Int16List inp,
  int inOff,
  List<int> bQ28,
  List<int> aQ28,
  Int32List s,
  Int16List out,
  int outOff,
  int len,
) {
  final a0L = s32(-aQ28[0]) & 0x3FFF;
  final a0U = s32(-aQ28[0]) >> 14;
  final a1L = s32(-aQ28[1]) & 0x3FFF;
  final a1U = s32(-aQ28[1]) >> 14;
  for (var k = 0; k < len; k++) {
    final in0 = inp[inOff + 2 * k];
    final in1 = inp[inOff + 2 * k + 1];
    final o0 = silk_LSHIFT(silk_SMLAWB(s[0], bQ28[0], in0), 2);
    final o1 = silk_LSHIFT(silk_SMLAWB(s[2], bQ28[0], in1), 2);
    s[0] = s[1] + silk_RSHIFT_ROUND(silk_SMULWB(o0, a0L), 14);
    s[2] = s[3] + silk_RSHIFT_ROUND(silk_SMULWB(o1, a0L), 14);
    s[0] = silk_SMLAWB(s[0], o0, a0U);
    s[2] = silk_SMLAWB(s[2], o1, a0U);
    s[0] = silk_SMLAWB(s[0], bQ28[1], in0);
    s[2] = silk_SMLAWB(s[2], bQ28[1], in1);
    s[1] = silk_RSHIFT_ROUND(silk_SMULWB(o0, a1L), 14);
    s[3] = silk_RSHIFT_ROUND(silk_SMULWB(o1, a1L), 14);
    s[1] = silk_SMLAWB(s[1], o0, a1U);
    s[3] = silk_SMLAWB(s[3], o1, a1U);
    s[1] = silk_SMLAWB(s[1], bQ28[2], in0);
    s[3] = silk_SMLAWB(s[3], bQ28[2], in1);
    out[outOff + 2 * k] = silk_SAT16(s32(o0 + (1 << 14) - 1) >> 14);
    out[outOff + 2 * k + 1] = silk_SAT16(s32(o1 + (1 << 14) - 1) >> 14);
  }
}

const List<int> _sigmLutSlopeQ10 = [237, 153, 73, 30, 12, 7];
const List<int> _sigmLutPosQ15 = [16384, 23955, 28861, 31213, 32178, 32548];
const List<int> _sigmLutNegQ15 = [16384, 8812, 3906, 1554, 589, 219];

/// C `silk_sigm_Q15`.
int silkSigmQ15(int inQ5) {
  if (inQ5 < 0) {
    inQ5 = -inQ5;
    if (inQ5 >= 6 * 32) return 0;
    final ind = inQ5 >> 5;
    return _sigmLutNegQ15[ind] -
        silk_SMULBB(_sigmLutSlopeQ10[ind], inQ5 & 0x1F);
  }
  if (inQ5 >= 6 * 32) return 32767;
  final ind = inQ5 >> 5;
  return _sigmLutPosQ15[ind] + silk_SMULBB(_sigmLutSlopeQ10[ind], inQ5 & 0x1F);
}

/// C `silk_insertion_sort_increasing`: the [k] smallest of the [l] values
/// in [a] end up sorted in `a[0..k)`, with their original indices in [idx].
void silkInsertionSortIncreasing(Int32List a, Int32List idx, int l, int k) {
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

/// C `silk_insertion_sort_decreasing_int16`.
void silkInsertionSortDecreasingInt16(
  Int16List a,
  Int32List idx,
  int l,
  int k,
) {
  for (var i = 0; i < k; i++) {
    idx[i] = i;
  }
  for (var i = 1; i < k; i++) {
    final value = a[i];
    var j = i - 1;
    for (; j >= 0 && value > a[j]; j--) {
      a[j + 1] = a[j];
      idx[j + 1] = idx[j];
    }
    a[j + 1] = value;
    idx[j + 1] = i;
  }
  for (var i = k; i < l; i++) {
    final value = a[i];
    if (value > a[k - 1]) {
      var j = k - 2;
      for (; j >= 0 && value > a[j]; j--) {
        a[j + 1] = a[j];
        idx[j + 1] = idx[j];
      }
      a[j + 1] = value;
      idx[j + 1] = i;
    }
  }
}

// ---------------------------------------------------------------------------
// schur_FIX.c, schur64_FIX.c, k2a_FIX.c, k2a_Q16_FIX.c

/// C `silk_schur`: returns the residual energy.
int silkSchur(Int16List rcQ15, Int32List c, int order) {
  final c0 = Int32List(silkMaxOrderLpc + 1);
  final c1 = Int32List(silkMaxOrderLpc + 1);
  var lz = silk_CLZ32(c[0]);
  var k = 0;
  if (lz < 2) {
    do {
      c0[k] = c1[k] = c[k] >> 1;
    } while (++k <= order);
  } else if (lz > 2) {
    lz -= 2;
    do {
      c0[k] = c1[k] = silk_LSHIFT(c[k], lz);
    } while (++k <= order);
  } else {
    do {
      c0[k] = c1[k] = c[k];
    } while (++k <= order);
  }
  for (k = 0; k < order; k++) {
    if (s32(silk_abs(c0[k + 1])) >= c1[0]) {
      rcQ15[k] = c0[k + 1] > 0 ? -32440 : 32440; // SILK_FIX_CONST(.99f, 15)
      k++;
      break;
    }
    var rcTmpQ15 = -silk_DIV32(c0[k + 1], silk_max(c1[0] >> 15, 1));
    rcTmpQ15 = silk_SAT16(rcTmpQ15);
    rcQ15[k] = rcTmpQ15;
    for (var n = 0; n < order - k; n++) {
      final ctmp1 = c0[n + k + 1];
      final ctmp2 = c1[n];
      c0[n + k + 1] = silk_SMLAWB(ctmp1, silk_LSHIFT(ctmp2, 1), rcTmpQ15);
      c1[n] = silk_SMLAWB(ctmp2, silk_LSHIFT(ctmp1, 1), rcTmpQ15);
    }
  }
  for (; k < order; k++) {
    rcQ15[k] = 0;
  }
  return silk_max(1, c1[0]);
}

/// C `silk_schur64`: returns the residual energy.
int silkSchur64(Int32List rcQ16, Int32List c, int order) {
  if (c[0] <= 0) {
    rcQ16.fillRange(0, order, 0);
    return 0;
  }
  final c0 = Int32List(silkMaxOrderLpc + 1);
  final c1 = Int32List(silkMaxOrderLpc + 1);
  var k = 0;
  do {
    c0[k] = c1[k] = c[k];
  } while (++k <= order);
  for (k = 0; k < order; k++) {
    if (s32(silk_abs(c0[k + 1])) >= c1[0]) {
      rcQ16[k] = c0[k + 1] > 0 ? -64881 : 64881; // SILK_FIX_CONST(.99f, 16)
      k++;
      break;
    }
    final rcTmpQ31 = silk_DIV32_varQ(s32(-c0[k + 1]), c1[0], 31);
    rcQ16[k] = silk_RSHIFT_ROUND(rcTmpQ31, 15);
    for (var n = 0; n < order - k; n++) {
      final ctmp1 = c0[n + k + 1];
      final ctmp2 = c1[n];
      c0[n + k + 1] = ctmp1 + silk_SMMUL(silk_LSHIFT(ctmp2, 1), rcTmpQ31);
      c1[n] = ctmp2 + silk_SMMUL(silk_LSHIFT(ctmp1, 1), rcTmpQ31);
    }
  }
  for (; k < order; k++) {
    rcQ16[k] = 0;
  }
  return silk_max(1, c1[0]);
}

/// C `silk_k2a`.
void silkK2a(Int32List aQ24, Int16List rcQ15, int order) {
  for (var k = 0; k < order; k++) {
    final rc = rcQ15[k];
    for (var n = 0; n < (k + 1) >> 1; n++) {
      final tmp1 = aQ24[n];
      final tmp2 = aQ24[k - n - 1];
      aQ24[n] = silk_SMLAWB(tmp1, silk_LSHIFT(tmp2, 1), rc);
      aQ24[k - n - 1] = silk_SMLAWB(tmp2, silk_LSHIFT(tmp1, 1), rc);
    }
    aQ24[k] = -silk_LSHIFT(rcQ15[k], 9);
  }
}

/// C `silk_k2a_Q16`.
void silkK2aQ16(Int32List aQ24, Int32List rcQ16, int order) {
  for (var k = 0; k < order; k++) {
    final rc = rcQ16[k];
    for (var n = 0; n < (k + 1) >> 1; n++) {
      final tmp1 = aQ24[n];
      final tmp2 = aQ24[k - n - 1];
      aQ24[n] = silk_SMLAWW(tmp1, tmp2, rc);
      aQ24[k - n - 1] = silk_SMLAWW(tmp2, tmp1, rc);
    }
    aQ24[k] = -silk_LSHIFT(rc, 8);
  }
}

// ---------------------------------------------------------------------------
// autocorr_FIX.c, apply_sine_window_FIX.c, warped_autocorrelation_FIX.c

/// C `silk_autocorr`: returns the scale.
int silkAutocorr(
  Int32List results,
  Int16List inputData,
  int inOff,
  int inputDataSize,
  int correlationCount,
) {
  final corrCount = silk_min(inputDataSize, correlationCount);
  return celtAutocorr(
    inputData,
    inOff,
    results,
    null,
    0,
    corrCount - 1,
    inputDataSize,
  );
}

const List<int> _freqTableQ16 = [
  12111, 9804, 8235, 7100, 6239, 5565, 5022, 4575, 4202, //
  3885, 3612, 3375, 3167, 2984, 2820, 2674, 2542, 2422,
  2313, 2214, 2123, 2038, 1961, 1889, 1822, 1760, 1702,
];

/// C `silk_apply_sine_window`. [winType] is 1 (rising) or 2 (falling);
/// [length] is a multiple of 4 in [16, 120].
void silkApplySineWindow(
  Int16List pxWin,
  int winOff,
  Int16List px,
  int pxOff,
  int winType,
  int length,
) {
  final fQ16 = _freqTableQ16[(length >> 2) - 4];
  final cQ16 = silk_SMULWB(fQ16, -fQ16);
  int s0Q16, s1Q16;
  if (winType == 1) {
    s0Q16 = 0;
    s1Q16 = fQ16 + (length >> 3);
  } else {
    s0Q16 = 1 << 16;
    s1Q16 = (1 << 16) + (cQ16 >> 1) + (length >> 4);
  }
  for (var k = 0; k < length; k += 4) {
    pxWin[winOff + k] = silk_SMULWB((s0Q16 + s1Q16) >> 1, px[pxOff + k]);
    pxWin[winOff + k + 1] = silk_SMULWB(s1Q16, px[pxOff + k + 1]);
    s0Q16 = silk_SMULWB(s1Q16, cQ16) + (s1Q16 << 1) - s0Q16 + 1;
    s0Q16 = silk_min(s0Q16, 1 << 16);
    pxWin[winOff + k + 2] = silk_SMULWB(
      (s0Q16 + s1Q16) >> 1,
      px[pxOff + k + 2],
    );
    pxWin[winOff + k + 3] = silk_SMULWB(s0Q16, px[pxOff + k + 3]);
    s1Q16 = silk_SMULWB(s0Q16, cQ16) + (s0Q16 << 1) - s1Q16;
    s1Q16 = silk_min(s1Q16, 1 << 16);
  }
}

const int _qs = 13;
const int _qc = 10;

/// C `silk_warped_autocorrelation_FIX_c`: fills `corr[0..order]`; returns
/// the scale. [order] must be even.
int silkWarpedAutocorrelation(
  Int32List corr,
  Int16List input,
  int inOff,
  int warpingQ16,
  int length,
  int order,
) {
  final state = Int32List(_maxShapeLpcOrder + 1);
  final corrQC = List<int>.filled(_maxShapeLpcOrder + 1, 0);
  for (var n = 0; n < length; n++) {
    var tmp1 = input[inOff + n] << _qs;
    for (var i = 0; i < order; i += 2) {
      final tmp2 = silk_SMLAWB(state[i], s32(state[i + 1] - tmp1), warpingQ16);
      state[i] = tmp1;
      corrQC[i] += (tmp1 * state[0]) >> (2 * _qs - _qc);
      tmp1 = silk_SMLAWB(state[i + 1], s32(state[i + 2] - tmp2), warpingQ16);
      state[i + 1] = tmp2;
      corrQC[i + 1] += (tmp2 * state[0]) >> (2 * _qs - _qc);
    }
    state[order] = tmp1;
    corrQC[order] += (tmp1 * state[0]) >> (2 * _qs - _qc);
  }
  var lsh = silk_CLZ64(corrQC[0]) - 35;
  lsh = silk_LIMIT(lsh, -12 - _qc, 30 - _qc);
  if (lsh >= 0) {
    for (var i = 0; i < order + 1; i++) {
      corr[i] = corrQC[i] << lsh;
    }
  } else {
    for (var i = 0; i < order + 1; i++) {
      corr[i] = corrQC[i] >> -lsh;
    }
  }
  return -(_qc + lsh);
}

// ---------------------------------------------------------------------------
// vector_ops_FIX.c, inner_prod_aligned.c

/// C `silk_inner_prod_aligned` (= `celt_inner_prod`).
int silkInnerProdAligned(Int16List a, int ao, Int16List b, int bo, int len) =>
    celtInnerProd(a, ao, b, bo, len);

/// C `silk_inner_prod16_c`: 64-bit inner product.
int silkInnerProd16(Int16List a, int ao, Int16List b, int bo, int len) {
  var sum = 0;
  for (var i = 0; i < len; i++) {
    sum += a[ao + i] * b[bo + i];
  }
  return sum;
}

/// C `silk_scale_copy_vector16`.
void silkScaleCopyVector16(
  Int16List dataOut,
  int outOff,
  Int16List dataIn,
  int inOff,
  int gainQ16,
  int dataSize,
) {
  for (var i = 0; i < dataSize; i++) {
    dataOut[outOff + i] = silk_SMULWB(gainQ16, dataIn[inOff + i]);
  }
}

/// C `silk_scale_vector32_Q26_lshift_18`.
void silkScaleVector32Q26Lshift18(
  Int32List data1,
  int off,
  int gainQ26,
  int dataSize,
) {
  for (var i = 0; i < dataSize; i++) {
    data1[off + i] = (data1[off + i] * gainQ26) >> 8;
  }
}

// ---------------------------------------------------------------------------
// burg_modified_FIX.c

const int _qa = 25;
const int _nBitsHeadRoom = 3;
const int _minRshifts = -16;
const int _maxRshifts = 32 - _qa;
const int _findLpcCondFacQ32 = 42950; // SILK_FIX_CONST(FIND_LPC_COND_FAC, 32)

/// C `silk_burg_modified_c`: computes [d] Q16 prediction coefficients into
/// [aQ16] from `nbSubfr * subfrLength` samples of [x] (at [xOff]). Returns
/// (residual energy, its Q-domain).
(int, int) silkBurgModified(
  Int32List aQ16,
  Int16List x,
  int xOff,
  int minInvGainQ30,
  int subfrLength,
  int nbSubfr,
  int d,
) {
  final cFirstRow = Int32List(silkMaxOrderLpc);
  final cLastRow = Int32List(silkMaxOrderLpc);
  final afQA = Int32List(silkMaxOrderLpc);
  final cAf = Int32List(silkMaxOrderLpc + 1);
  final cAb = Int32List(silkMaxOrderLpc + 1);
  final xcorr = Int32List(silkMaxOrderLpc);

  final c064 = silkInnerProd16(x, xOff, x, xOff, subfrLength * nbSubfr);
  var lz = silk_CLZ64(c064);
  var rshifts = 32 + 1 + _nBitsHeadRoom - lz;
  if (rshifts > _maxRshifts) rshifts = _maxRshifts;
  if (rshifts < _minRshifts) rshifts = _minRshifts;
  int c0;
  if (rshifts > 0) {
    c0 = s32(c064 >> rshifts);
  } else {
    c0 = silk_LSHIFT(s32(c064), -rshifts);
  }
  if (rshifts > 0) {
    for (var s = 0; s < nbSubfr; s++) {
      final xp = xOff + s * subfrLength;
      for (var n = 1; n < d + 1; n++) {
        cFirstRow[n - 1] += s32(
          silkInnerProd16(x, xp, x, xp + n, subfrLength - n) >> rshifts,
        );
      }
    }
  } else {
    for (var s = 0; s < nbSubfr; s++) {
      final xp = xOff + s * subfrLength;
      celtPitchXcorr(x, xp, x, xp + 1, xcorr, subfrLength - d, d);
      for (var n = 1; n < d + 1; n++) {
        var dd = 0;
        for (var i = n + subfrLength - d; i < subfrLength; i++) {
          dd += x[xp + i] * x[xp + i - n];
        }
        xcorr[n - 1] += dd;
      }
      for (var n = 1; n < d + 1; n++) {
        cFirstRow[n - 1] += silk_LSHIFT(xcorr[n - 1], -rshifts);
      }
    }
  }
  cLastRow.setAll(0, cFirstRow);
  cAb[0] = cAf[0] = c0 + silk_SMMUL(_findLpcCondFacQ32, c0) + 1;

  var invGainQ30 = 1 << 30;
  var reachedMaxGain = false;
  for (var n = 0; n < d; n++) {
    if (rshifts > -2) {
      for (var s = 0; s < nbSubfr; s++) {
        final xp = xOff + s * subfrLength;
        final x1 = s32(-silk_LSHIFT(x[xp + n], 16 - rshifts));
        final x2 = s32(-silk_LSHIFT(x[xp + subfrLength - n - 1], 16 - rshifts));
        var tmp1 = x[xp + n] << (_qa - 16);
        var tmp2 = x[xp + subfrLength - n - 1] << (_qa - 16);
        for (var k = 0; k < n; k++) {
          cFirstRow[k] = silk_SMLAWB(cFirstRow[k], x1, x[xp + n - k - 1]);
          cLastRow[k] = silk_SMLAWB(
            cLastRow[k],
            x2,
            x[xp + subfrLength - n + k],
          );
          final atmpQA = afQA[k];
          tmp1 = silk_SMLAWB(tmp1, atmpQA, x[xp + n - k - 1]);
          tmp2 = silk_SMLAWB(tmp2, atmpQA, x[xp + subfrLength - n + k]);
        }
        tmp1 = silk_LSHIFT(s32(-tmp1), 32 - _qa - rshifts);
        tmp2 = silk_LSHIFT(s32(-tmp2), 32 - _qa - rshifts);
        for (var k = 0; k <= n; k++) {
          cAf[k] = silk_SMLAWB(cAf[k], tmp1, x[xp + n - k]);
          cAb[k] = silk_SMLAWB(cAb[k], tmp2, x[xp + subfrLength - n + k - 1]);
        }
      }
    } else {
      for (var s = 0; s < nbSubfr; s++) {
        final xp = xOff + s * subfrLength;
        final x1 = s32(-silk_LSHIFT(x[xp + n], -rshifts));
        final x2 = s32(-silk_LSHIFT(x[xp + subfrLength - n - 1], -rshifts));
        var tmp1 = x[xp + n] << 17;
        var tmp2 = x[xp + subfrLength - n - 1] << 17;
        for (var k = 0; k < n; k++) {
          cFirstRow[k] = silk_MLA(cFirstRow[k], x1, x[xp + n - k - 1]);
          cLastRow[k] = silk_MLA(cLastRow[k], x2, x[xp + subfrLength - n + k]);
          final atmp1 = silk_RSHIFT_ROUND(afQA[k], _qa - 17);
          tmp1 = silk_MLA_ovflw(tmp1, x[xp + n - k - 1], atmp1);
          tmp2 = silk_MLA_ovflw(tmp2, x[xp + subfrLength - n + k], atmp1);
        }
        tmp1 = s32(-tmp1);
        tmp2 = s32(-tmp2);
        for (var k = 0; k <= n; k++) {
          cAf[k] = silk_SMLAWW(
            cAf[k],
            tmp1,
            silk_LSHIFT(x[xp + n - k], -rshifts - 1),
          );
          cAb[k] = silk_SMLAWW(
            cAb[k],
            tmp2,
            silk_LSHIFT(x[xp + subfrLength - n + k - 1], -rshifts - 1),
          );
        }
      }
    }

    var tmp1 = cFirstRow[n];
    var tmp2 = cLastRow[n];
    var num = 0;
    var nrg = s32(cAb[0] + cAf[0]);
    for (var k = 0; k < n; k++) {
      final atmpQA = afQA[k];
      lz = silk_CLZ32(silk_abs(atmpQA)) - 1;
      lz = silk_min(32 - _qa, lz);
      final atmp1 = silk_LSHIFT(atmpQA, lz);
      final sh = 32 - _qa - lz;
      tmp1 = silk_ADD_LSHIFT32(
        tmp1,
        silk_SMMUL(cLastRow[n - k - 1], atmp1),
        sh,
      );
      tmp2 = silk_ADD_LSHIFT32(
        tmp2,
        silk_SMMUL(cFirstRow[n - k - 1], atmp1),
        sh,
      );
      num = silk_ADD_LSHIFT32(num, silk_SMMUL(cAb[n - k], atmp1), sh);
      nrg = silk_ADD_LSHIFT32(
        nrg,
        silk_SMMUL(s32(cAb[k + 1] + cAf[k + 1]), atmp1),
        sh,
      );
    }
    cAf[n + 1] = tmp1;
    cAb[n + 1] = tmp2;
    num = s32(num + tmp2);
    num = silk_LSHIFT(s32(-num), 1);

    int rcQ31;
    if (s32(silk_abs(num)) < nrg) {
      rcQ31 = silk_DIV32_varQ(num, nrg, 31);
    } else {
      rcQ31 = num > 0 ? silk_int32_MAX : silk_int32_MIN;
    }

    tmp1 = (1 << 30) - silk_SMMUL(rcQ31, rcQ31);
    tmp1 = silk_LSHIFT(silk_SMMUL(invGainQ30, tmp1), 2);
    if (tmp1 <= minInvGainQ30) {
      tmp2 = (1 << 30) - silk_DIV32_varQ(minInvGainQ30, invGainQ30, 30);
      rcQ31 = silk_SQRT_APPROX(tmp2);
      if (rcQ31 > 0) {
        rcQ31 = s32(rcQ31 + silk_DIV32(tmp2, rcQ31)) >> 1;
        rcQ31 = silk_LSHIFT(rcQ31, 16);
        if (num < 0) rcQ31 = s32(-rcQ31);
      }
      invGainQ30 = minInvGainQ30;
      reachedMaxGain = true;
    } else {
      invGainQ30 = tmp1;
    }

    for (var k = 0; k < (n + 1) >> 1; k++) {
      tmp1 = afQA[k];
      tmp2 = afQA[n - k - 1];
      afQA[k] = silk_ADD_LSHIFT32(tmp1, silk_SMMUL(tmp2, rcQ31), 1);
      afQA[n - k - 1] = silk_ADD_LSHIFT32(tmp2, silk_SMMUL(tmp1, rcQ31), 1);
    }
    afQA[n] = rcQ31 >> (31 - _qa);

    if (reachedMaxGain) {
      for (var k = n + 1; k < d; k++) {
        afQA[k] = 0;
      }
      break;
    }

    for (var k = 0; k <= n + 1; k++) {
      tmp1 = cAf[k];
      tmp2 = cAb[n - k + 1];
      cAf[k] = silk_ADD_LSHIFT32(tmp1, silk_SMMUL(tmp2, rcQ31), 1);
      cAb[n - k + 1] = silk_ADD_LSHIFT32(tmp2, silk_SMMUL(tmp1, rcQ31), 1);
    }
  }

  if (reachedMaxGain) {
    for (var k = 0; k < d; k++) {
      aQ16[k] = -silk_RSHIFT_ROUND(afQA[k], _qa - 16);
    }
    if (rshifts > 0) {
      for (var s = 0; s < nbSubfr; s++) {
        final xp = xOff + s * subfrLength;
        c0 = s32(c0 - s32(silkInnerProd16(x, xp, x, xp, d) >> rshifts));
      }
    } else {
      for (var s = 0; s < nbSubfr; s++) {
        final xp = xOff + s * subfrLength;
        c0 = s32(
          c0 - silk_LSHIFT(silkInnerProdAligned(x, xp, x, xp, d), -rshifts),
        );
      }
    }
    return (silk_LSHIFT(silk_SMMUL(invGainQ30, c0), 2), -rshifts);
  }
  var nrg = cAf[0];
  var tmp1 = 1 << 16;
  for (var k = 0; k < d; k++) {
    final atmp1 = silk_RSHIFT_ROUND(afQA[k], _qa - 16);
    nrg = silk_SMLAWW(nrg, cAf[k + 1], atmp1);
    tmp1 = silk_SMLAWW(tmp1, atmp1, atmp1);
    aQ16[k] = -atmp1;
  }
  return (
    silk_SMLAWW(nrg, silk_SMMUL(_findLpcCondFacQ32, c0), s32(-tmp1)),
    -rshifts,
  );
}

// ---------------------------------------------------------------------------
// corrMatrix_FIX.c

/// C `silk_corrVector_FIX`: correlations of [t] (length [l]) with
/// [order] lagged versions of [x] into `xt[xtOff..)`.
void silkCorrVector(
  Int16List x,
  int xOff,
  Int16List t,
  int tOff,
  int l,
  int order,
  Int32List xt,
  int xtOff,
  int rshifts,
) {
  var ptr1 = xOff + order - 1;
  if (rshifts > 0) {
    for (var lag = 0; lag < order; lag++) {
      var innerProd = 0;
      for (var i = 0; i < l; i++) {
        innerProd = silk_ADD_RSHIFT32(
          innerProd,
          silk_SMULBB(x[ptr1 + i], t[tOff + i]),
          rshifts,
        );
      }
      xt[xtOff + lag] = innerProd;
      ptr1--;
    }
  } else {
    for (var lag = 0; lag < order; lag++) {
      xt[xtOff + lag] = silkInnerProdAligned(x, ptr1, t, tOff, l);
      ptr1--;
    }
  }
}

/// C `silk_corrMatrix_FIX`: fills the `order x order` matrix at
/// `xx[xxOff..)`. Returns (energy of x, rshifts).
(int, int) silkCorrMatrix(
  Int16List x,
  int xOff,
  int l,
  int order,
  Int32List xx,
  int xxOff,
) {
  final (nrg, rshifts) = silk_sum_sqr_shift(x, xOff, l + order - 1);
  var energy = nrg;
  for (var i = 0; i < order - 1; i++) {
    energy = s32(energy - (silk_SMULBB(x[xOff + i], x[xOff + i]) >> rshifts));
  }
  xx[xxOff] = energy;
  final ptr1 = xOff + order - 1;
  for (var j = 1; j < order; j++) {
    energy = s32(
      energy - (silk_SMULBB(x[ptr1 + l - j], x[ptr1 + l - j]) >> rshifts),
    );
    energy = s32(energy + (silk_SMULBB(x[ptr1 - j], x[ptr1 - j]) >> rshifts));
    xx[xxOff + j * order + j] = energy;
  }
  var ptr2 = xOff + order - 2;
  if (rshifts > 0) {
    for (var lag = 1; lag < order; lag++) {
      energy = 0;
      for (var i = 0; i < l; i++) {
        energy += silk_SMULBB(x[ptr1 + i], x[ptr2 + i]) >> rshifts;
      }
      energy = s32(energy);
      xx[xxOff + lag * order] = energy;
      xx[xxOff + lag] = energy;
      for (var j = 1; j < order - lag; j++) {
        energy = s32(
          energy - (silk_SMULBB(x[ptr1 + l - j], x[ptr2 + l - j]) >> rshifts),
        );
        energy = s32(
          energy + (silk_SMULBB(x[ptr1 - j], x[ptr2 - j]) >> rshifts),
        );
        xx[xxOff + (lag + j) * order + j] = energy;
        xx[xxOff + j * order + lag + j] = energy;
      }
      ptr2--;
    }
  } else {
    for (var lag = 1; lag < order; lag++) {
      energy = silkInnerProdAligned(x, ptr1, x, ptr2, l);
      xx[xxOff + lag * order] = energy;
      xx[xxOff + lag] = energy;
      for (var j = 1; j < order - lag; j++) {
        energy = s32(energy - silk_SMULBB(x[ptr1 + l - j], x[ptr2 + l - j]));
        energy = silk_SMLABB(energy, x[ptr1 - j], x[ptr2 - j]);
        xx[xxOff + (lag + j) * order + j] = energy;
        xx[xxOff + j * order + lag + j] = energy;
      }
      ptr2--;
    }
  }
  return (nrg, rshifts);
}

// ---------------------------------------------------------------------------
// residual_energy16_FIX.c, residual_energy_FIX.c,
// regularize_correlations_FIX.c

/// C `silk_residual_energy16_covar_FIX`.
int silkResidualEnergy16Covar(
  Int16List c,
  int cOff,
  Int32List wXX,
  int wXXOff,
  Int32List wXx,
  int wXxOff,
  int wxx,
  int d,
  int cQ,
) {
  var lshifts = 16 - cQ;
  var qxtra = lshifts;
  var cMax = 0;
  for (var i = 0; i < d; i++) {
    cMax = silk_max(cMax, silk_abs(c[cOff + i]));
  }
  qxtra = silk_min(qxtra, silk_CLZ32(cMax) - 17);
  final wMax = silk_max(wXX[wXXOff], wXX[wXXOff + d * d - 1]);
  qxtra = silk_min(
    qxtra,
    silk_CLZ32(silk_MUL(d, silk_SMULWB(wMax, cMax) >> 4)) - 5,
  );
  qxtra = silk_max(qxtra, 0);
  final cn = Int32List(d);
  for (var i = 0; i < d; i++) {
    cn[i] = silk_LSHIFT(c[cOff + i], qxtra);
  }
  lshifts -= qxtra;
  var tmp = 0;
  for (var i = 0; i < d; i++) {
    tmp = silk_SMLAWB(tmp, wXx[wXxOff + i], cn[i]);
  }
  var nrg = s32((wxx >> (1 + lshifts)) - tmp);
  var tmp2 = 0;
  for (var i = 0; i < d; i++) {
    tmp = 0;
    final row = wXXOff + i * d;
    for (var j = i + 1; j < d; j++) {
      tmp = silk_SMLAWB(tmp, wXX[row + j], cn[j]);
    }
    tmp = silk_SMLAWB(tmp, wXX[row + i] >> 1, cn[i]);
    tmp2 = silk_SMLAWB(tmp2, tmp, cn[i]);
  }
  nrg = silk_ADD_LSHIFT32(nrg, tmp2, lshifts);
  if (nrg < 1) {
    nrg = 1;
  } else if (nrg > (silk_int32_MAX >> (lshifts + 2))) {
    nrg = silk_int32_MAX >> 1;
  } else {
    nrg = silk_LSHIFT(nrg, lshifts + 1);
  }
  return nrg;
}

/// C `silk_residual_energy_FIX`. [aQ12] holds two `MAX_LPC_ORDER` (16)
/// coefficient sets (C `a_Q12[2][MAX_LPC_ORDER]`); [x] needs
/// `nbSubfr * (lpcOrder + subfrLength)` samples from [xOff].
void silkResidualEnergy(
  Int32List nrgs,
  Int32List nrgsQ,
  Int16List x,
  int xOff,
  Int16List aQ12,
  Int32List gains,
  int subfrLength,
  int nbSubfr,
  int lpcOrder,
) {
  const half = _maxNbSubfr >> 1;
  final offset = lpcOrder + subfrLength;
  final lpcRes = Int16List(half * offset);
  var xp = xOff;
  for (var i = 0; i < nbSubfr >> 1; i++) {
    silkLpcAnalysisFilter(
      lpcRes,
      0,
      x,
      xp,
      aQ12,
      i * maxLpcOrder,
      half * offset,
      lpcOrder,
    );
    var resPtr = lpcOrder;
    for (var j = 0; j < half; j++) {
      final (nrg, rshift) = silk_sum_sqr_shift(lpcRes, resPtr, subfrLength);
      nrgs[i * half + j] = nrg;
      nrgsQ[i * half + j] = -rshift;
      resPtr += offset;
    }
    xp += half * offset;
  }
  for (var i = 0; i < nbSubfr; i++) {
    final lz1 = silk_CLZ32(nrgs[i]) - 1;
    final lz2 = silk_CLZ32(gains[i]) - 1;
    var tmp32 = silk_LSHIFT(gains[i], lz2);
    tmp32 = silk_SMMUL(tmp32, tmp32);
    nrgs[i] = silk_SMMUL(tmp32, silk_LSHIFT(nrgs[i], lz1));
    nrgsQ[i] += lz1 + 2 * lz2 - 32 - 32;
  }
}

/// C `silk_regularize_correlations_FIX`: adds [noise] to the diagonal of
/// the `d x d` matrix [xx] and to `xx0[0]`.
void silkRegularizeCorrelations(Int32List xx, Int32List xx0, int noise, int d) {
  for (var i = 0; i < d; i++) {
    xx[i * d + i] += noise;
  }
  xx0[0] += noise;
}

// ---------------------------------------------------------------------------
// interpolate.c, LTP_analysis_filter_FIX.c, find_LTP_FIX.c, find_LPC_FIX.c

/// C `silk_interpolate`.
void silkInterpolate(
  Int16List xi,
  Int16List x0,
  Int16List x1,
  int ifactQ2,
  int d,
) {
  for (var i = 0; i < d; i++) {
    xi[i] = x0[i] + (silk_SMULBB(x1[i] - x0[i], ifactQ2) >> 2);
  }
}

/// C `silk_LTP_analysis_filter_FIX`. [x] (from [xOff]) must be preceded by
/// at least `max(pitchL) + 2` history samples.
void silkLtpAnalysisFilter(
  Int16List ltpRes,
  Int16List x,
  int xOff,
  Int16List ltpCoefQ14,
  List<int> pitchL,
  Int32List invGainsQ16,
  int subfrLength,
  int nbSubfr,
  int preLength,
) {
  var xp = xOff;
  var resp = 0;
  for (var k = 0; k < nbSubfr; k++) {
    var xLag = xp - pitchL[k];
    final b0 = ltpCoefQ14[k * _ltpOrder];
    final b1 = ltpCoefQ14[k * _ltpOrder + 1];
    final b2 = ltpCoefQ14[k * _ltpOrder + 2];
    final b3 = ltpCoefQ14[k * _ltpOrder + 3];
    final b4 = ltpCoefQ14[k * _ltpOrder + 4];
    for (var i = 0; i < subfrLength + preLength; i++) {
      var ltpEst = silk_SMULBB(x[xLag + 2], b0);
      ltpEst = silk_SMLABB_ovflw(ltpEst, x[xLag + 1], b1);
      ltpEst = silk_SMLABB_ovflw(ltpEst, x[xLag], b2);
      ltpEst = silk_SMLABB_ovflw(ltpEst, x[xLag - 1], b3);
      ltpEst = silk_SMLABB_ovflw(ltpEst, x[xLag - 2], b4);
      ltpEst = silk_RSHIFT_ROUND(ltpEst, 14);
      final r = silk_SAT16(x[xp + i] - ltpEst);
      ltpRes[resp + i] = silk_SMULWB(invGainsQ16[k], r);
      xLag++;
    }
    resp += subfrLength + preLength;
    xp += subfrLength;
  }
}

/// C `silk_find_LTP_FIX`. [r] (from [rOff]) must be preceded by at least
/// `max(lag) + 2` history samples.
void silkFindLtp(
  Int32List xxLtpQ17,
  Int32List xXLtpQ17,
  Int16List r,
  int rOff,
  List<int> lag,
  int subfrLength,
  int nbSubfr,
) {
  var rp = rOff;
  var xxp = 0;
  var xXp = 0;
  for (var k = 0; k < nbSubfr; k++) {
    final lagPtr = rp - (lag[k] + _ltpOrder ~/ 2);
    var (xx, xxShifts) = silk_sum_sqr_shift(r, rp, subfrLength + _ltpOrder);
    var (nrg, bigXXShifts) = silkCorrMatrix(
      r,
      lagPtr,
      subfrLength,
      _ltpOrder,
      xxLtpQ17,
      xxp,
    );
    final extraShifts = xxShifts - bigXXShifts;
    int xXShifts;
    if (extraShifts > 0) {
      xXShifts = xxShifts;
      for (var i = 0; i < _ltpOrder * _ltpOrder; i++) {
        xxLtpQ17[xxp + i] = xxLtpQ17[xxp + i] >> extraShifts;
      }
      nrg = nrg >> extraShifts;
    } else if (extraShifts < 0) {
      xXShifts = bigXXShifts;
      xx = xx >> -extraShifts;
    } else {
      xXShifts = xxShifts;
    }
    silkCorrVector(
      r,
      lagPtr,
      r,
      rp,
      subfrLength,
      _ltpOrder,
      xXLtpQ17,
      xXp,
      xXShifts,
    );
    // SILK_FIX_CONST(LTP_CORR_INV_MAX, 16) = 1966
    var temp = silk_SMLAWB(1, nrg, 1966);
    temp = silk_max(temp, xx);
    for (var i = 0; i < _ltpOrder * _ltpOrder; i++) {
      xxLtpQ17[xxp + i] = (xxLtpQ17[xxp + i] << 17) ~/ temp;
    }
    for (var i = 0; i < _ltpOrder; i++) {
      xXLtpQ17[xXp + i] = (xXLtpQ17[xXp + i] << 17) ~/ temp;
    }
    rp += subfrLength;
    xxp += _ltpOrder * _ltpOrder;
    xXp += _ltpOrder;
  }
}

/// C `silk_find_LPC_FIX` with the used `silk_encoder_state` fields passed
/// explicitly ([subfrLength] is `psEncC->subfr_length`). Writes [nlsfQ15]
/// and returns `indices.NLSFInterpCoef_Q2`.
int silkFindLpc(
  Int16List nlsfQ15,
  Int16List x,
  int xOff,
  int minInvGainQ30, {
  required bool useInterpolatedNLSFs,
  required bool firstFrameAfterReset,
  required int predictLPCOrder,
  required int subfrLength,
  required int nbSubfr,
  required Int16List prevNLSFqQ15,
}) {
  final order = predictLPCOrder;
  final sfLen = subfrLength + order;
  var nlsfInterpCoefQ2 = 4;
  final aQ16 = Int32List(maxLpcOrder);
  var (resNrg, resNrgQ) = silkBurgModified(
    aQ16,
    x,
    xOff,
    minInvGainQ30,
    sfLen,
    nbSubfr,
    order,
  );
  if (useInterpolatedNLSFs && !firstFrameAfterReset && nbSubfr == 4) {
    final aTmpQ16 = Int32List(maxLpcOrder);
    final (resTmpNrg, resTmpNrgQ) = silkBurgModified(
      aTmpQ16,
      x,
      xOff + 2 * sfLen,
      minInvGainQ30,
      sfLen,
      2,
      order,
    );
    var shift = resTmpNrgQ - resNrgQ;
    if (shift >= 0) {
      if (shift < 32) resNrg = s32(resNrg - (resTmpNrg >> shift));
    } else {
      resNrg = s32((resNrg >> -shift) - resTmpNrg);
      resNrgQ = resTmpNrgQ;
    }
    silkA2nlsf(nlsfQ15, aTmpQ16, order);
    final lpcRes = Int16List(2 * sfLen);
    final nlsf0Q15 = Int16List(maxLpcOrder);
    final aTmpQ12 = Int16List(maxLpcOrder);
    for (var k = 3; k >= 0; k--) {
      silkInterpolate(nlsf0Q15, prevNLSFqQ15, nlsfQ15, k, order);
      silkNlsf2a(aTmpQ12, nlsf0Q15, order);
      silkLpcAnalysisFilter(lpcRes, 0, x, xOff, aTmpQ12, 0, 2 * sfLen, order);
      var (resNrg0, rshift0) = silk_sum_sqr_shift(lpcRes, order, sfLen - order);
      var (resNrg1, rshift1) = silk_sum_sqr_shift(
        lpcRes,
        order + sfLen,
        sfLen - order,
      );
      shift = rshift0 - rshift1;
      int resNrgInterpQ;
      if (shift >= 0) {
        resNrg1 = resNrg1 >> shift;
        resNrgInterpQ = -rshift0;
      } else {
        resNrg0 = resNrg0 >> -shift;
        resNrgInterpQ = -rshift1;
      }
      final resNrgInterp = s32(resNrg0 + resNrg1);
      shift = resNrgInterpQ - resNrgQ;
      bool isInterpLower;
      if (shift >= 0) {
        isInterpLower = (resNrgInterp >> shift) < resNrg;
      } else if (-shift < 32) {
        isInterpLower = resNrgInterp < (resNrg >> -shift);
      } else {
        isInterpLower = false;
      }
      if (isInterpLower) {
        resNrg = resNrgInterp;
        resNrgQ = resNrgInterpQ;
        nlsfInterpCoefQ2 = k;
      }
    }
  }
  if (nlsfInterpCoefQ2 == 4) silkA2nlsf(nlsfQ15, aQ16, order);
  return nlsfInterpCoefQ2;
}

// ---------------------------------------------------------------------------
// LP_variable_cutoff.c

const int _transitionNb = 3;
const int _transitionNa = 2;
const int _transitionIntNum = 5;

/// C `TRANSITION_FRAMES`.
const int silkTransitionFrames = 256;

/// C `silk_LP_state`.
class SilkLpState {
  final Int32List inLpState = Int32List(2);
  int transitionFrameNo = 0;
  int mode = 0;
  int savedFsKHz = 0;
}

void _lpInterpolateFilterTaps(
  Int32List bQ28,
  Int32List aQ28,
  int ind,
  int facQ16,
) {
  const b = silk_Transition_LP_B_Q28;
  const a = silk_Transition_LP_A_Q28;
  if (ind < _transitionIntNum - 1) {
    if (facQ16 > 0) {
      if (facQ16 < 32768) {
        for (var nb = 0; nb < _transitionNb; nb++) {
          final lo = b[ind * _transitionNb + nb];
          final hi = b[(ind + 1) * _transitionNb + nb];
          bQ28[nb] = silk_SMLAWB(lo, hi - lo, facQ16);
        }
        for (var na = 0; na < _transitionNa; na++) {
          final lo = a[ind * _transitionNa + na];
          final hi = a[(ind + 1) * _transitionNa + na];
          aQ28[na] = silk_SMLAWB(lo, hi - lo, facQ16);
        }
      } else {
        for (var nb = 0; nb < _transitionNb; nb++) {
          final lo = b[ind * _transitionNb + nb];
          final hi = b[(ind + 1) * _transitionNb + nb];
          bQ28[nb] = silk_SMLAWB(hi, hi - lo, facQ16 - (1 << 16));
        }
        for (var na = 0; na < _transitionNa; na++) {
          final lo = a[ind * _transitionNa + na];
          final hi = a[(ind + 1) * _transitionNa + na];
          aQ28[na] = silk_SMLAWB(hi, hi - lo, facQ16 - (1 << 16));
        }
      }
    } else {
      for (var nb = 0; nb < _transitionNb; nb++) {
        bQ28[nb] = b[ind * _transitionNb + nb];
      }
      for (var na = 0; na < _transitionNa; na++) {
        aQ28[na] = a[ind * _transitionNa + na];
      }
    }
  } else {
    const last = _transitionIntNum - 1;
    for (var nb = 0; nb < _transitionNb; nb++) {
      bQ28[nb] = b[last * _transitionNb + nb];
    }
    for (var na = 0; na < _transitionNa; na++) {
      aQ28[na] = a[last * _transitionNa + na];
    }
  }
}

/// C `silk_LP_variable_cutoff`: filters `frame[off..off+frameLength)` in
/// place.
void silkLpVariableCutoff(
  SilkLpState psLP,
  Int16List frame,
  int off,
  int frameLength,
) {
  if (psLP.mode != 0) {
    var facQ16 = (silkTransitionFrames - psLP.transitionFrameNo) << (16 - 6);
    final ind = facQ16 >> 16;
    facQ16 -= ind << 16;
    final bQ28 = Int32List(_transitionNb);
    final aQ28 = Int32List(_transitionNa);
    _lpInterpolateFilterTaps(bQ28, aQ28, ind, facQ16);
    psLP.transitionFrameNo = silk_LIMIT(
      psLP.transitionFrameNo + psLP.mode,
      0,
      silkTransitionFrames,
    );
    silkBiquadAltStride1(
      frame,
      off,
      bQ28,
      aQ28,
      psLP.inLpState,
      frame,
      off,
      frameLength,
    );
  }
}

// ---------------------------------------------------------------------------
// resampler_down2.c, resampler_down2_3.c

const int _resamplerDown2_0 = 9872;
const int _resamplerDown2_1 = 39809 - 65536;
const int _resamplerMaxBatchSizeIn = 480;
const int _orderFir = 4;

/// C `silk_resampler_down2`: [s] is the 2-element state.
void silkResamplerDown2(
  Int32List s,
  Int16List out,
  int outOff,
  Int16List inp,
  int inOff,
  int inLen,
) {
  final len2 = inLen >> 1;
  for (var k = 0; k < len2; k++) {
    var in32 = inp[inOff + 2 * k] << 10;
    var y = s32(in32 - s[0]);
    var x = silk_SMLAWB(y, y, _resamplerDown2_1);
    var out32 = s32(s[0] + x);
    s[0] = in32 + x;
    in32 = inp[inOff + 2 * k + 1] << 10;
    y = s32(in32 - s[1]);
    x = silk_SMULWB(y, _resamplerDown2_0);
    out32 = s32(out32 + s[1]);
    out32 = s32(out32 + x);
    s[1] = in32 + x;
    out[outOff + k] = silk_SAT16(silk_RSHIFT_ROUND(out32, 11));
  }
}

/// C `silk_resampler_down2_3`: [s] is the 6-element state.
void silkResamplerDown2_3(
  Int32List s,
  Int16List out,
  int outOff,
  Int16List inp,
  int inOff,
  int inLen,
) {
  const c = silk_Resampler_2_3_COEFS_LQ;
  final buf = Int32List(_resamplerMaxBatchSizeIn + _orderFir);
  buf.setRange(0, _orderFir, s);
  var o = outOff;
  int nSamplesIn;
  while (true) {
    nSamplesIn = silk_min(inLen, _resamplerMaxBatchSizeIn);
    // silk_resampler_private_AR2 on &S[ORDER_FIR]
    for (var k = 0; k < nSamplesIn; k++) {
      var out32 = silk_ADD_LSHIFT32(s[_orderFir], inp[inOff + k], 8);
      buf[_orderFir + k] = out32;
      out32 = silk_LSHIFT(out32, 2);
      s[_orderFir] = silk_SMLAWB(s[_orderFir + 1], out32, c[0]);
      s[_orderFir + 1] = silk_SMULWB(out32, c[1]);
    }
    var bp = 0;
    var counter = nSamplesIn;
    while (counter > 2) {
      var resQ6 = silk_SMULWB(buf[bp], c[2]);
      resQ6 = silk_SMLAWB(resQ6, buf[bp + 1], c[3]);
      resQ6 = silk_SMLAWB(resQ6, buf[bp + 2], c[5]);
      resQ6 = silk_SMLAWB(resQ6, buf[bp + 3], c[4]);
      out[o++] = silk_SAT16(silk_RSHIFT_ROUND(resQ6, 6));
      resQ6 = silk_SMULWB(buf[bp + 1], c[4]);
      resQ6 = silk_SMLAWB(resQ6, buf[bp + 2], c[5]);
      resQ6 = silk_SMLAWB(resQ6, buf[bp + 3], c[3]);
      resQ6 = silk_SMLAWB(resQ6, buf[bp + 4], c[2]);
      out[o++] = silk_SAT16(silk_RSHIFT_ROUND(resQ6, 6));
      bp += 3;
      counter -= 3;
    }
    inOff += nSamplesIn;
    inLen -= nSamplesIn;
    if (inLen > 0) {
      buf.setRange(0, _orderFir, buf, nSamplesIn);
    } else {
      break;
    }
  }
  s.setRange(0, _orderFir, buf, nSamplesIn);
}
