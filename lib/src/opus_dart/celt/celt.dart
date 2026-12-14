// Pure-Dart port of libopus celt/celt.c and the shared bits of celt.h
// (v1.5.2, FIXED_POINT, generic C paths).
//
// Copyright (c) 2007-2008 CSIRO, 2007-2010 Xiph.Org Foundation,
// 2008 Gregory Maxwell. Written by Jean-Marc Valin and Gregory Maxwell.
// BSD 3-clause licence: LICENSES/opus.txt.

import 'dart:typed_data';

import 'fixed.dart';
import 'modes.dart';

const int combFilterMaxPeriod = 1024;
const int combFilterMinPeriod = 15;
const int leakBands = 19;

const List<int> trimIcdf = [126, 124, 119, 109, 87, 41, 19, 9, 4, 2, 0];
const List<int> spreadIcdf = [25, 23, 2, 0];
const List<int> tapsetIcdf = [2, 1, 0];

/// C `tf_select_table[4][8]`, flattened.
const List<int> tfSelectTable = [
  0, -1, 0, -1, 0, -1, 0, -1, //
  0, -1, 0, -2, 1, 0, 1, -1,
  0, -2, 0, -3, 2, 0, 1, -1,
  0, -2, 0, -3, 3, 0, 1, -1,
];

/// C `resampling_factor`.
int resamplingFactor(int rate) => switch (rate) {
  48000 => 1,
  24000 => 2,
  16000 => 3,
  12000 => 4,
  8000 => 6,
  _ => 0,
};

/// C `init_caps`.
void initCaps(CeltMode m, Int32List cap, int lm, int c) {
  for (var i = 0; i < m.nbEBands; i++) {
    final n = (m.eBands[i + 1] - m.eBands[i]) << lm;
    cap[i] =
        ((m.cache.caps[m.nbEBands * (2 * lm + c - 1) + i] + 64) * c * n) >> 2;
  }
}

const List<int> _combGains = [
  10048, 7112, 4248, // QCONST16(0.3066406250, 15) ...
  15200, 8784, 0,
  26208, 3280, 0,
];

void _combFilterConst(
  Int32List y,
  int yOff,
  Int32List x,
  int xOff,
  int t,
  int n,
  int g10,
  int g11,
  int g12,
) {
  var x4 = x[xOff - t - 2];
  var x3 = x[xOff - t - 1];
  var x2 = x[xOff - t];
  var x1 = x[xOff - t + 1];
  for (var i = 0; i < n; i++) {
    final x0 = x[xOff + i - t + 2];
    final v =
        x[xOff + i] +
        MULT16_32_Q15(g10, x2) +
        MULT16_32_Q15(g11, x1 + x3) +
        MULT16_32_Q15(g12, x0 + x4);
    y[yOff + i] = SATURATE(v, sigSat);
    x4 = x3;
    x3 = x2;
    x2 = x1;
    x1 = x0;
  }
}

/// C `comb_filter`. [x]/[y] may be the same list; [xOff]/[yOff] are the C
/// pointer positions (history is read at negative offsets from [xOff]).
void combFilter(
  Int32List y,
  int yOff,
  Int32List x,
  int xOff,
  int t0,
  int t1,
  int n,
  int g0,
  int g1,
  int tapset0,
  int tapset1,
  List<int> window,
  int overlap,
) {
  if (g0 == 0 && g1 == 0) {
    if (!identical(x, y) || xOff != yOff) {
      y.setRange(yOff, yOff + n, x, xOff);
    }
    return;
  }
  t0 = imax(t0, combFilterMinPeriod);
  t1 = imax(t1, combFilterMinPeriod);
  final g00 = MULT16_16_P15(g0, _combGains[tapset0 * 3]);
  final g01 = MULT16_16_P15(g0, _combGains[tapset0 * 3 + 1]);
  final g02 = MULT16_16_P15(g0, _combGains[tapset0 * 3 + 2]);
  final g10 = MULT16_16_P15(g1, _combGains[tapset1 * 3]);
  final g11 = MULT16_16_P15(g1, _combGains[tapset1 * 3 + 1]);
  final g12 = MULT16_16_P15(g1, _combGains[tapset1 * 3 + 2]);
  var x1 = x[xOff - t1 + 1];
  var x2 = x[xOff - t1];
  var x3 = x[xOff - t1 - 1];
  var x4 = x[xOff - t1 - 2];
  if (g0 == g1 && t0 == t1 && tapset0 == tapset1) overlap = 0;
  var i = 0;
  for (; i < overlap; i++) {
    final x0 = x[xOff + i - t1 + 2];
    final f = MULT16_16_Q15(window[i], window[i]);
    final p = xOff + i - t0;
    final v =
        x[xOff + i] +
        MULT16_32_Q15(MULT16_16_Q15(q15One - f, g00), x[p]) +
        MULT16_32_Q15(MULT16_16_Q15(q15One - f, g01), x[p + 1] + x[p - 1]) +
        MULT16_32_Q15(MULT16_16_Q15(q15One - f, g02), x[p + 2] + x[p - 2]) +
        MULT16_32_Q15(MULT16_16_Q15(f, g10), x2) +
        MULT16_32_Q15(MULT16_16_Q15(f, g11), x1 + x3) +
        MULT16_32_Q15(MULT16_16_Q15(f, g12), x0 + x4);
    y[yOff + i] = SATURATE(v, sigSat);
    x4 = x3;
    x3 = x2;
    x2 = x1;
    x1 = x0;
  }
  if (g1 == 0) {
    if (!identical(x, y) || xOff != yOff) {
      y.setRange(yOff + overlap, yOff + n, x, xOff + overlap);
    }
    return;
  }
  _combFilterConst(y, yOff + i, x, xOff + i, t1, n - i, g10, g11, g12);
}
